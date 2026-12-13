"""Model provider calls: local Ollama and hosted OpenRouter.

Each provider function takes (model, prompt) and returns a dict with at
least ``raw_response``, ``duration_seconds`` and ``error``; PROVIDERS maps
the --provider name to its function. Split out of runner.py, which keeps
matrix orchestration.
"""

from __future__ import annotations

import json
import os
import threading
import time
import urllib.error
import urllib.request
from typing import Any

from iacbench import backoff
from iacbench.routing import openrouter_routing

OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1/chat/completions"
OPENROUTER_TIMEOUT_SECONDS = 300


# ---------------------------------------------------------------------------
# Provider calls with determinism options
# ---------------------------------------------------------------------------


def call_ollama_deterministic(
    model: str,
    prompt: str,
    *,
    temperature: float = 0.0,
    seed: int = 42,
    top_p: float = 1.0,
    timeout_s: int = 300,
) -> dict[str, Any]:
    """Call ollama.chat with deterministic options, return raw_response + duration."""
    import ollama  # pylint: disable=import-outside-toplevel  # optional "ollama" extra

    start = time.monotonic()
    try:
        # The ollama python client takes options as a dict. temperature/seed/top_p
        # are honoured by Ollama's runtime; at temperature=0 with a fixed seed,
        # output is near-deterministic but not strictly guaranteed (floating-point
        # accumulation and thread scheduling on GPU paths can still diverge).
        client = ollama.Client(timeout=timeout_s)
        resp = client.chat(
            model=model,
            messages=[{"role": "user", "content": prompt}],
            options={
                "temperature": temperature,
                "top_p": top_p,
                "seed": seed,
            },
        )
        duration = time.monotonic() - start
        content = resp.get("message", {}).get("content", "")
        return {
            "raw_response": content,
            "duration_seconds": duration,
            "error": None,
            "done_reason": resp.get("done_reason"),
        }
    except Exception as exc:  # pylint: disable=broad-exception-caught
        # One model's connection error must not abort the whole matrix run.
        duration = time.monotonic() - start
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"ollama error: {exc}",
        }


class DeadlineExceeded(Exception):
    """A provider call exceeded its total wall-clock budget."""


def _urlopen_with_deadline(
    req: urllib.request.Request, timeout_s: int
) -> dict[str, Any]:
    """POST *req* under a true wall-clock deadline, returning parsed JSON.

    urlopen's own ``timeout`` bounds each individual socket operation, not
    the request as a whole: every byte received resets it, so a response
    that trickles indefinitely never trips it. OpenRouter makes that the
    normal case -- it emits SSE comments such as ``: OPENROUTER PROCESSING``
    specifically to keep connections alive during slow generation
    (https://openrouter.ai/docs/api-reference/streaming) -- which is
    exactly the hang this timeout is meant to catch. Run the call on a
    worker thread and abandon it once the budget is spent.
    """
    result: dict[str, Any] = {}
    failure: list[BaseException] = []

    def _fetch() -> None:
        try:
            with urllib.request.urlopen(req, timeout=timeout_s) as resp:
                result["payload"] = json.loads(resp.read().decode("utf-8"))
        except BaseException as exc:  # pylint: disable=broad-exception-caught
            failure.append(exc)

    # daemon=True: if the deadline fires we return without joining, and a
    # lingering socket read must never keep the interpreter alive.
    worker = threading.Thread(target=_fetch, daemon=True)
    worker.start()
    worker.join(timeout_s)
    if worker.is_alive():
        raise DeadlineExceeded(
            f"no response after {timeout_s}s (wall-clock deadline; the "
            "connection may still have been trickling data)"
        )
    if failure:
        raise failure[0]
    return result["payload"]


def _call_openrouter_once(
    model: str,
    prompt: str,
    *,
    temperature: float = 0.0,
    seed: int = 42,
    top_p: float = 1.0,
    timeout_s: int = OPENROUTER_TIMEOUT_SECONDS,
    routing: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """One attempt at the OpenRouter chat completions API.

    model is an OpenRouter model slug, e.g. "openai/gpt-4o" or
    "meta-llama/llama-3.3-70b-instruct". Requires OPENROUTER_API_KEY in
    the environment.

    Determinism note (per OpenRouter's API docs): seed makes inferencing
    sample deterministically where the underlying provider supports it,
    but "determinism is not guaranteed for some models" -- record model
    + collection date alongside results rather than relying on exact
    reproducibility.

    A failed attempt returns ``http_status``, ``retry_after`` and
    ``error_body`` alongside ``error`` so the caller can decide whether to
    retry without re-parsing the message text. Retry policy lives in
    backoff.py, which wraps this function under the public name
    call_openrouter_deterministic.
    """
    api_key = os.environ.get("OPENROUTER_API_KEY")
    if not api_key:
        return {
            "raw_response": "",
            "duration_seconds": 0.0,
            "error": "OPENROUTER_API_KEY is not set",
        }

    request_body: dict[str, Any] = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "temperature": temperature,
        "top_p": top_p,
        "seed": seed,
    }
    # No "tools" key and no "plugins" key, deliberately. Both server-side
    # tools (including web search) and client-executed function calling
    # are opt-in on OpenRouter: a request that omits them reaches the
    # model with no retrieval and no tool access, so every response is
    # parametric knowledge alone. That is the condition the design
    # assumes -- what the model knows about IaC security, not what it can
    # look up mid-task -- so the omission is load-bearing, not incidental.
    if routing:
        request_body["provider"] = routing
    body = json.dumps(request_body).encode("utf-8")

    req = urllib.request.Request(
        OPENROUTER_BASE_URL,
        data=body,
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )

    start = time.monotonic()
    try:
        payload = _urlopen_with_deadline(req, timeout_s)
        duration = time.monotonic() - start
        choices = payload.get("choices") or []
        content = ""
        if choices:
            content = (choices[0].get("message") or {}).get("content", "") or ""
        # One slug can be served by several upstream providers at
        # differing quantisation (llama-4-scout: fp8 on DeepInfra, bf16 on
        # Novita) and context length. Routing is therefore a confound that
        # moves with neither the model nor the prompt factor, so record
        # what actually served each call rather than inferring it.
        return {
            "raw_response": content,
            "duration_seconds": duration,
            "served_by": payload.get("provider") or "",
            "served_model": payload.get("model") or "",
            "system_fingerprint": payload.get("system_fingerprint") or "",
            "error": None,
            "done_reason": (choices[0].get("finish_reason") if choices else None),
            "usage": payload.get("usage"),
        }
    except urllib.error.HTTPError as exc:
        duration = time.monotonic() - start
        detail = exc.read().decode("utf-8", errors="replace")
        try:
            body = json.loads(detail)
        except (json.JSONDecodeError, ValueError):
            body = None
        # Retry-After is read here because the exception carries the
        # headers and nothing downstream sees them.
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"openrouter HTTP {exc.code}: {detail[:500]}",
            "http_status": exc.code,
            "retry_after": backoff.parse_retry_after(
                exc.headers.get("Retry-After") if exc.headers else None
            ),
            "error_body": body,
        }
    except DeadlineExceeded as exc:
        # Flagged retryable by type rather than by message text: a stalled
        # generation is the provider failing to deliver, and its wording
        # ("no response after 300s") contains none of the words a
        # transport-fault pattern would look for. Classifying it on the
        # exception type is what keeps the two from drifting apart.
        duration = time.monotonic() - start
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"openrouter error: {exc}",
            "retryable": True,
        }
    except Exception as exc:  # pylint: disable=broad-exception-caught
        # One model's connection error must not abort the whole matrix run.
        duration = time.monotonic() - start
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"openrouter error: {exc}",
        }


# Retry policy lives in backoff.py; bound here under the name callers use.
call_openrouter_deterministic = backoff.retrying_openrouter_call(_call_openrouter_once)


def _openrouter_with_routing(model: str, prompt: str) -> dict[str, Any]:
    """Dispatch wrapper carrying the run-wide routing policy."""
    return call_openrouter_deterministic(
        model, prompt, routing=openrouter_routing(model)
    )


PROVIDERS = {
    "ollama": call_ollama_deterministic,
    "openrouter": _openrouter_with_routing,
}
