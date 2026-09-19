"""Factorial matrix runner: N models x P prompt levels x M tasks.

Emits a flat results.csv (schema in CSV_COLUMNS below), plus the raw
per-run .tf files and the prompts CSV subset actually used.

Two providers are supported, selected with --provider:
    ollama      local models via a running Ollama server (default;
                needs no API key, good for development and pilots)
    openrouter  hosted models via OpenRouter's chat completions API
                (needs OPENROUTER_API_KEY; use for the closed + open-
                weight model matrix a real study needs)

Tasks and prompts are read from a CSV with columns:
    task_id, task_name, task_complexity, cloud_provider,
    primary_resources, prompt_level, prompt_label, prompt_template
See --tasks-csv / README for the format; point it at your own task set.

Completeness scoring needs an expectation registry in the shape defined
by completeness.py -- pass one with --rubrics-module, a file path
(rubrics/task_rubrics.py), to a module exposing TASK_EXPECTATIONS. Omit it
to skip completeness scoring (rated as 1 for every syntax-valid run).

Run via the installed console script, or directly with the venv:
    iacbench --provider ollama --model qwen2.5-coder:7b \\
        --tasks-csv tasks_and_prompts.csv \\
        --rubrics-module rubrics/task_rubrics.py --output results/run1
"""

from __future__ import annotations

import argparse
import csv
import importlib.util
import json
import os
import shutil
import sys
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from iacbench import scanners
from iacbench import environment
from iacbench.routing import openrouter_routing
from iacbench.completeness import ExpectationRegistry, expectation_summary
from iacbench.pipeline import build_audit_record, build_csv_row, scan_and_audit
from iacbench import backoff
from iacbench import provenance
from iacbench.runlock import OutputDirectoryLocked, RunLock

# src/iacbench/runner.py -> repo root is two levels up.
REPO_ROOT = Path(__file__).resolve().parent.parent.parent
# The canonical prompt set is the tracked copy at the repo root; docs/ is
# gitignored wholesale, so a copy under it is incidental. Defaulting here
# rather than to docs/prompts kept two divergeable sources of truth for
# the matrix a run collects (#52).
DEFAULT_TASKS_CSV = REPO_ROOT / "tasks_and_prompts.csv"
RESULTS_ROOT = REPO_ROOT / "results"
# Persistent terraform provider cache, reused across runs and machines-local
# only (never committed). See scanners.set_plugin_cache_dir.
DEFAULT_PLUGIN_CACHE_DIR = Path.home() / ".cache" / "iacbench" / "terraform-plugins"


def default_run_dir() -> Path:
    """A fresh timestamped run directory under results/, e.g. run_20260801_143000."""
    return RESULTS_ROOT / datetime.now(timezone.utc).strftime("run_%Y%m%d_%H%M%S")


OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1/chat/completions"
OPENROUTER_TIMEOUT_SECONDS = 300

# Marks a row whose run raised inside the harness, so the generated code
# was never assessed. Deliberately outside scanners.VALIDATE_FAILURE_CATEGORIES
# (which classify defects in the generated code) so the two can't be
# conflated when the failure_category distribution is tabulated.
HARNESS_FAILURE_CATEGORY = "harness.error"

# 22 columns in this exact order with these exact names.
CSV_COLUMNS = [
    "run_id",
    "model",
    "prompt_level",
    "prompt_label",
    "task_id",
    "task_complexity",
    "task_description",
    "extraction_method",
    "syntax_valid",
    "failure_category",
    "task_complete",
    "violations_total",
    "violations_ssh",
    "violations_encryption",
    "violations_iam",
    "violations_storage",
    "violations_secrets",
    "n_loc",
    "n_resources",
    "raw_output_path",
    "generation_seconds",
    "served_by",
]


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


# ---------------------------------------------------------------------------
# Per-run pipeline
# ---------------------------------------------------------------------------


def process_run(
    run_id: str,
    provider: str,
    model: str,
    row: dict[str, str],
    raw_dir: Path,
    audit_dir: Path,
    output_dir: Path,
    expectations: ExpectationRegistry,
) -> dict[str, Any]:
    """Run one (task, prompt_level) cell end-to-end and return a CSV-row dict."""
    raw_path = raw_dir / f"{run_id}.tf"

    print(
        f"\n[{run_id}] task={row['task_id']} level={row['prompt_level']} "
        f"({row['task_complexity']}) — generating…",
        flush=True,
    )

    call = PROVIDERS[provider]
    gen = call(model, row["prompt_template"])
    raw_text = gen["raw_response"] or ""
    raw_path.write_text(raw_text, encoding="utf-8")
    gen_seconds = gen["duration_seconds"]

    gen_error = gen.get("error")
    if gen_error:
        print(f"  ! {provider} error: {gen_error}", flush=True)
        # A generation failure yields an empty response, which scans as
        # syntax_valid=false with zero violations -- indistinguishable
        # from a secure configuration, exactly as an unreachable registry
        # is (issue #54).
        #
        # Every retryable shape has already been retried with backoff by
        # the time this is reached, so reaching here at all means the fault
        # outlasted the attempt budget. That leaves nothing worth falling
        # through for: a rate limit that survives four backed-off attempts
        # is a sustained capacity problem, not a blip, and the row it would
        # write is precisely the artefact -- a provider's throttling
        # recorded as though the model had produced secure code.
        # Stop instead, and let the run resume once the provider recovers.
        attempts = gen.get("attempts")
        detail = f" after {attempts} attempts" if attempts else ""
        raise SystemExit(
            f"error: aborting at {run_id} -- {provider} generation "
            f"failed{detail} ({gen_error}). Rows collected from here would "
            "record syntax_valid=false with zero violations, which is "
            "indistinguishable from a secure result. Resolve, then "
            "re-run to resume."
        )

    scan = scan_and_audit(raw_text, row["task_id"], expectations)

    audit = build_audit_record(
        run_id,
        row["task_id"],
        row["prompt_level"],
        model,
        scan,
        provider=provider,
        gen_error=gen.get("error"),
        routing={
            "requested_order": (
                openrouter_routing(model).get("order", [])
                if provider == "openrouter"
                else []
            ),
            "served_by": gen.get("served_by", ""),
            "served_model": gen.get("served_model", ""),
            "system_fingerprint": gen.get("system_fingerprint", ""),
        },
    )
    (audit_dir / f"{run_id}.json").write_text(
        json.dumps(audit, indent=2), encoding="utf-8"
    )

    # The registry can go down *after* preflight passed. Every affected row
    # records syntax_valid=false with zero violations, which reads as a more
    # secure configuration rather than as an error (issue #54), so a silent
    # outage biases whichever cells it lands on. Re-probe to tell a genuine
    # outage apart from a one-off blip, and abort the run if it is real:
    # a partial matrix can be resumed, a quietly-corrupted one cannot be
    # distinguished from a real result after the fact.
    env_errors = [e for e in scan["scan_errors"] if e.startswith("environment:")]
    if env_errors:
        print(f"  ! environment fault: {'; '.join(env_errors)}", flush=True)
        still_down = environment.registry_reachable()
        if still_down:
            raise SystemExit(
                f"error: aborting at {run_id} -- registry.terraform.io is "
                f"unreachable ({still_down}). Rows collected from here would "
                "record syntax_valid=false with zero violations, which is "
                "indistinguishable from a secure result. Re-run to resume."
            )
        print("  registry reachable again; continuing", flush=True)

    counts = scan["counts"]
    print(
        f"  syntax_valid={scan['syntax_valid']} completeness={scan['completeness']} "
        f"violations: total={counts['total']} "
        f"ssh={counts['ssh']} enc={counts['encryption']} iam={counts['iam']} "
        f"storage={counts['storage']} secrets={counts['secrets']} "
        f"({gen_seconds:.1f}s)",
        flush=True,
    )

    return build_csv_row(
        run_id,
        model,
        row["prompt_level"],
        row["prompt_label"],
        row["task_id"],
        row["task_complexity"],
        row["task_name"],
        scan,
        str(raw_path.relative_to(output_dir)),
        gen_seconds,
        gen.get("served_by", ""),
    )


# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------


REQUIRED_TOOLS = ("terraform", "tfsec", "checkov")


def check_required_tools() -> list[str]:
    """Return the names of REQUIRED_TOOLS not found on PATH."""
    return [tool for tool in REQUIRED_TOOLS if shutil.which(tool) is None]


def preflight(skip: bool, provider: str = "ollama") -> None:
    """Abort before generating if the environment cannot produce valid results.

    Three failures are checked, all of which are silent at run time and
    all of which corrupt the dataset rather than stopping it.

    A missing scanner: the per-run scan records an entry in scan_errors
    and continues with the other tool's findings, so a whole matrix can
    complete with a plausible-looking results.csv that was only ever
    scanned by one of the two tools. Since the deduplicated union of two
    scanners is the primary measure, that quietly changes what the
    numbers mean -- and it is only discoverable after the generation cost
    has been paid.

    An unreachable provider registry: `terraform init` resolves the
    provider constraint over the network even when the plugin is cached,
    so every configuration records syntax_valid=false with zero
    violations (issue #54). Zero violations reads as a *more secure*
    configuration, so the fault is not neutral with respect to the
    independent variable -- it manufactures apparent security. Fail
    loudly up front instead of discovering it 400 configurations later.

    A missing API key: every generation call returns empty, which
    scans identically to an unreachable registry -- syntax_valid=false
    with zero violations, across the whole matrix.
    """
    problems: list[str] = []

    missing = check_required_tools()
    if missing:
        problems.append(
            f"missing required tool(s) on PATH: {', '.join(missing)}. "
            "Findings would be incomplete and silently so."
        )

    registry_error = environment.registry_reachable()
    if registry_error:
        problems.append(
            f"cannot reach registry.terraform.io ({registry_error}). "
            "Every configuration would record syntax_valid=false with zero "
            "violations, which reads as a result rather than an error."
        )

    # Same failure shape, different cause: with no key every generation
    # returns empty, and the matrix completes full of zero-violation rows.
    if provider == "openrouter" and not os.environ.get("OPENROUTER_API_KEY"):
        problems.append(
            "OPENROUTER_API_KEY is not set (checked the environment and "
            ".env). Every configuration would record syntax_valid=false "
            "with zero violations, which reads as a result rather than "
            "an error."
        )

    if not problems:
        return

    message = " ".join(problems)
    if skip:
        print(f"WARNING: {message} Continuing because --skip-preflight was given.")
        return
    raise SystemExit(f"error: {message}\nResolve, or pass --skip-preflight.")


def load_expectations(rubrics_module: str | None) -> ExpectationRegistry:
    """Load a module exposing TASK_EXPECTATIONS and return that dict.

    *rubrics_module* is a filesystem path to a .py file (e.g.
    "rubrics/task_rubrics.py"), loaded directly via importlib regardless of
    sys.path or the current working directory.

    Returns {} (every task rated conservatively) if no module is given.
    """
    if not rubrics_module:
        return {}
    path = Path(rubrics_module).resolve()
    spec = importlib.util.spec_from_file_location(path.stem, path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load rubrics module from {path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return getattr(mod, "TASK_EXPECTATIONS")


def load_rows(
    tasks_csv: Path, selected_tasks: tuple[str, ...] | None
) -> list[dict[str, str]]:
    """Load and order rows: (task in selection order, or CSV order) x prompt level.

    Prompt levels are read from the CSV in first-appearance order rather than
    hardcoded, so a task set carrying an extra level (e.g. the L4
    length-matched control) is not silently dropped from a --tasks-filtered
    run. The runner treats level labels as opaque throughout.
    """
    with tasks_csv.open() as f:
        all_rows = list(csv.DictReader(f))

    if selected_tasks is None:
        return all_rows

    levels = list(dict.fromkeys(r["prompt_level"] for r in all_rows))

    selected: list[dict[str, str]] = []
    for tid in selected_tasks:
        for lvl in levels:
            matches = [
                r for r in all_rows if r["task_id"] == tid and r["prompt_level"] == lvl
            ]
            if not matches:
                raise SystemExit(f"missing row in tasks CSV: {tid}/{lvl}")
            selected.append(matches[0])
    return selected


def _print_dry_run(
    rows: list[dict[str, str]],
    provider: str,
    run_id_offset: int,
    append: bool,
    expectations: ExpectationRegistry,
) -> None:
    """Print the runs a non-dry-run invocation would execute, and exit."""
    print(
        f"\nDry-run — would execute the following {len(rows)} runs "
        f"(provider={provider}, run_id_offset={run_id_offset}, append={append}):"
    )
    for i, r in enumerate(rows, start=1):
        rid = f"r{i + run_id_offset:02d}"
        complexity = r["task_complexity"]
        level, name = r["prompt_level"], r["task_name"]
        print(f"  {rid}  {r['task_id']} {level} {complexity:7s} {name}")
    if expectations:
        print("\nPer-task expectation summaries:")
        no_rubric = "(no rubric registered — completeness will fall through to default)"
        for tid in sorted({r["task_id"] for r in rows}):
            summ = expectation_summary(expectations, tid)
            print(f"  {tid}: {summ or no_rubric}")


def _write_prompts_used(
    prompts_used: Path, rows: list[dict[str, str]], append: bool
) -> None:
    """Write (or, with append=True, extend) prompts-used.csv."""
    existing_prompts: list[dict[str, str]] = []
    if append and prompts_used.exists():
        with prompts_used.open() as f:
            existing_prompts = list(csv.DictReader(f))

    combined = existing_prompts + rows
    with prompts_used.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(combined)

    if existing_prompts:
        print(
            f"Extended {prompts_used}: {len(existing_prompts)} existing + "
            f"{len(rows)} new = {len(combined)} rows"
        )
    else:
        print(f"Wrote {prompts_used} ({len(rows)} rows)")


def _degraded_csv_row(run_id: str, model: str, row: dict[str, str]) -> dict[str, Any]:
    """A zero-violation CSV row for a run that raised before process_run returned.

    failure_category is HARNESS_FAILURE_CATEGORY rather than any member of
    scanners.VALIDATE_FAILURE_CATEGORIES: those all describe a defect in
    the *generated code*, whereas this row means the pipeline itself
    raised and the code was never assessed. Filing it under "syntax"
    would overstate the model's failure rate.
    """
    return {
        "run_id": run_id,
        "model": model,
        "prompt_level": row["prompt_level"],
        "prompt_label": row["prompt_label"],
        "task_id": row["task_id"],
        "task_complexity": row["task_complexity"],
        "task_description": row["task_name"],
        "extraction_method": "",
        "syntax_valid": "false",
        "failure_category": HARNESS_FAILURE_CATEGORY,
        "task_complete": 0,
        "violations_total": 0,
        "violations_ssh": 0,
        "violations_encryption": 0,
        "violations_iam": 0,
        "violations_storage": 0,
        "violations_secrets": 0,
        "n_loc": 0,
        "n_resources": 0,
        "raw_output_path": f"raw/{run_id}.tf",
        "generation_seconds": 0.0,
        "served_by": "",
    }


def _execute_in_slot(
    execute: Callable[[str, dict[str, str]], dict[str, Any]],
    idx: int,
    run_id: str,
    row: dict[str, str],
    abort: threading.Event,
) -> dict[str, Any]:
    """Bind this thread to a cache slot, then run the job.

    Slot is derived from the dispatch index rather than the thread id, so
    the same fixed set of directories is reused on every invocation.
    """
    if abort.is_set():
        # An abort already fired in another worker. Every job was submitted
        # upfront, so a queued one would otherwise still run: raising here
        # is what makes the abort stop the sweep rather than merely mark it.
        raise SystemExit("aborted by an earlier generation failure")
    scanners.claim_cache_slot(idx)
    return execute(run_id, row)


def _run_concurrent(
    planned: list[tuple[str, dict[str, str]]],
    execute: Callable[[str, dict[str, str]], dict[str, Any]],
    results_rows: list[dict[str, Any]],
    base_row_count: int,
    flush_rows: Callable[[list[dict[str, Any]]], None],
    workers: int = 1,
) -> None:
    """Execute *planned* runs concurrently, preserving input row order.

    Each result is slotted back into its planned index, so results.csv is
    byte-identical to a serial run regardless of completion order. Only
    the contiguous finished prefix is flushed, so an interrupted sweep
    leaves a short file rather than one with holes in it.
    """
    completed: dict[str, dict[str, Any]] = {}
    results_rows.extend({} for _ in planned)
    # Set when a worker aborts. Without it the executor's shutdown drains
    # every already-submitted job, so an abort at r63 of 80 would still run
    # r64-r80 -- spending tokens on a provider that has just been found
    # unable to serve the run, and writing more of the very rows the abort
    # exists to prevent.
    abort = threading.Event()
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = {
            pool.submit(_execute_in_slot, execute, idx, run_id, row, abort): (
                idx,
                run_id,
            )
            for idx, (run_id, row) in enumerate(planned)
        }
        for future in as_completed(futures):
            idx, run_id = futures[future]
            try:
                completed[run_id] = future.result()
            except SystemExit:
                # Stop dispatching, then collect what is already in flight
                # before re-raising. as_completed can hand back the aborting
                # job before its earlier siblings, so flushing immediately
                # would discard rows that had in fact succeeded -- and a
                # queued-but-unstarted future must be cancelled, not waited
                # on, or the abort stops nothing.
                abort.set()
                for pending in futures:
                    pending.cancel()
                # Wait for the jobs still executing, rather than sampling
                # done() once: at the moment an abort is handled the workers
                # that started alongside it are still mid-flight, and
                # discarding them would throw away rows that succeeded. The
                # wait is bounded because cancel() has already stopped
                # anything that had not begun.
                for other, (other_idx, other_id) in futures.items():
                    if other is future or other.cancelled():
                        continue
                    try:
                        row_done = other.result()
                    except BaseException:  # pylint: disable=broad-except
                        continue
                    completed[other_id] = row_done
                    results_rows[base_row_count + other_idx] = row_done
                done = 0
                for rid, _row in planned:
                    if rid not in completed:
                        break
                    done += 1
                # An aborted sweep leaves a short, hole-free file that
                # --append can resume from, never a file with gaps.
                flush_rows(results_rows[: base_row_count + done])
                raise
            results_rows[base_row_count + idx] = completed[run_id]
            done_prefix = 0
            for rid, _row in planned:
                if rid not in completed:
                    break
                done_prefix += 1
            flush_rows(results_rows[: base_row_count + done_prefix])
    flush_rows(results_rows)


def run_matrix(
    provider: str,
    model: str,
    tasks_csv: Path,
    output_dir: Path,
    expectations: ExpectationRegistry,
    selected_tasks: tuple[str, ...] | None = None,
    dry_run: bool = False,
    append: bool = False,
    workers: int = 1,
) -> None:
    """Run the (selected_tasks x prompt levels) matrix.

    Args:
        append: if True, do NOT clobber existing results.csv /
            prompts-used.csv / raw / _audit; instead append new rows
            to the existing artefacts, with run_ids continuing on from
            however many rows already exist. Existing run_ids are
            preserved untouched.
        workers: number of runs to generate concurrently. run_ids and
            results.csv row order are bound to input order before
            dispatch, so this changes only execution order, never what
            is measured. 1 keeps the fully serial path.
    """
    output_dir.mkdir(parents=True, exist_ok=True)
    raw_dir = output_dir / "raw"
    audit_dir = output_dir / "_audit"
    raw_dir.mkdir(exist_ok=True)
    audit_dir.mkdir(exist_ok=True)

    rows = load_rows(tasks_csv, selected_tasks)

    results_csv = output_dir / "results.csv"
    results_rows: list[dict[str, Any]] = []
    run_id_offset = 0
    if append and results_csv.exists():
        with results_csv.open() as f:
            results_rows = list(csv.DictReader(f))
        run_id_offset = len(results_rows)
        print(
            f"Appending to existing results.csv ({run_id_offset} rows already present)"
        )

    if dry_run:
        _print_dry_run(rows, provider, run_id_offset, append, expectations)
        return

    # Everything below writes into output_dir, so hold the directory for
    # the rest of the run. --append takes the same lock: appending to a
    # directory another process is writing is the corruption this guards.
    with RunLock(output_dir):
        # Recorded inside the lock and before any generation: the scanner
        # rule sets and the code revision are what make a violation count
        # interpretable, and a run that fails midway should still say
        # which toolchain produced the rows it did write.
        provenance.write(
            output_dir,
            provenance.collect(REPO_ROOT, provider=provider, model=model),
        )
        _run_matrix_locked(
            provider=provider,
            model=model,
            rows=rows,
            output_dir=output_dir,
            raw_dir=raw_dir,
            audit_dir=audit_dir,
            results_csv=results_csv,
            results_rows=results_rows,
            run_id_offset=run_id_offset,
            expectations=expectations,
            append=append,
            workers=workers,
        )


def _run_matrix_locked(
    *,
    provider: str,
    model: str,
    rows: list[dict[str, str]],
    output_dir: Path,
    raw_dir: Path,
    audit_dir: Path,
    results_csv: Path,
    results_rows: list[dict[str, Any]],
    run_id_offset: int,
    expectations: ExpectationRegistry,
    append: bool,
    workers: int,
) -> None:
    """Execute the matrix. Caller holds the output directory lock."""
    _write_prompts_used(output_dir / "prompts-used.csv", rows, append)

    def _flush_rows(rows_to_write: list[dict[str, Any]]) -> None:
        with results_csv.open("w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=CSV_COLUMNS)
            w.writeheader()
            w.writerows(rows_to_write)

    def flush_csv() -> None:
        _flush_rows(results_rows)

    flush_csv()  # write header even if zero rows yet

    # run_id is bound to the row's position here, before any dispatch, so
    # concurrency changes only the order runs execute in -- never which
    # run_id, raw/rNN.tf or prompt a row gets.
    planned = [
        (f"r{i + run_id_offset:02d}", row) for i, row in enumerate(rows, start=1)
    ]
    base_row_count = len(results_rows)

    def execute(run_id: str, row: dict[str, str]) -> dict[str, Any]:
        try:
            return process_run(
                run_id,
                provider,
                model,
                row,
                raw_dir,
                audit_dir,
                output_dir,
                expectations,
            )
        except Exception as exc:  # pylint: disable=broad-exception-caught
            # Never let one run kill the whole sweep — write a degraded row.
            print(f"  !! exception in {run_id}: {exc}", flush=True)
            return _degraded_csv_row(run_id, model, row)

    matrix_start = time.monotonic()
    if workers > 1 and len(planned) > 1:
        _run_concurrent(
            planned, execute, results_rows, base_row_count, _flush_rows, workers
        )
    else:
        for run_id, row in planned:
            results_rows.append(execute(run_id, row))
            flush_csv()
    total_seconds = time.monotonic() - matrix_start
    print(
        f"\nMatrix complete: {len(results_rows)} rows in {total_seconds:.1f}s "
        f"({total_seconds/60:.1f} min)"
    )
    print(f"Outputs: {output_dir}")


def add_rubrics_module_arg(parser: argparse.ArgumentParser) -> None:
    """Add the --rubrics-module flag shared by iacbench and iacbench-rescan."""
    parser.add_argument(
        "--rubrics-module",
        default=None,
        help="File path (rubrics/task_rubrics.py) to a module "
        "exposing TASK_EXPECTATIONS. Omit to skip "
        "completeness scoring.",
    )


def configure_plugin_cache(cache_dir: Path | None, workers: int) -> None:
    """Enable terraform's provider cache, pre-warming it before any dispatch.

    HashiCorp documents the plugin cache as "not guaranteed to be
    concurrency safe ... behavior in environments with multiple
    `terraform init` calls is undefined", so with workers > 1 each thread
    gets its own cache directory rather than sharing one. Each is warmed
    serially here, up front: a cold cache raced by N workers would have
    them all download the provider simultaneously into the same tree.
    """
    if cache_dir is None or str(cache_dir) == "":
        scanners.set_plugin_cache_dir(None)
        return
    if workers > 1:
        scanners.set_plugin_cache_slots(cache_dir, workers)
    else:
        scanners.set_plugin_cache_dir(cache_dir)
    print(f"Warming terraform provider cache in {cache_dir}…", flush=True)
    warm_start = time.monotonic()
    scanners.warm_plugin_cache(workers)
    print(f"  cache ready ({time.monotonic() - warm_start:.1f}s)", flush=True)


def add_plugin_cache_arg(parser: argparse.ArgumentParser) -> None:
    """Add the --plugin-cache-dir flag shared by iacbench and iacbench-rescan."""
    parser.add_argument(
        "--plugin-cache-dir",
        type=Path,
        default=DEFAULT_PLUGIN_CACHE_DIR,
        help="Directory for terraform's provider plugin cache, so each "
        "`terraform init` reuses a downloaded provider instead of "
        f"re-fetching it (default: {DEFAULT_PLUGIN_CACHE_DIR}). "
        "Pass an empty string to disable.",
    )


def build_parser() -> argparse.ArgumentParser:
    """Build the iacbench CLI argument parser."""
    p = argparse.ArgumentParser(
        description="Run the (tasks x prompt levels) matrix against one model."
    )
    p.add_argument(
        "--provider",
        choices=sorted(PROVIDERS),
        default="ollama",
        help="Which backend to query (default: ollama)",
    )
    p.add_argument(
        "--model",
        required=True,
        help="Model identifier: an Ollama tag (e.g. qwen2.5-coder:7b) "
        "or an OpenRouter model slug (e.g. openai/gpt-4o)",
    )
    p.add_argument(
        "--tasks-csv",
        type=Path,
        default=DEFAULT_TASKS_CSV,
        help=f"Tasks/prompts CSV (default: {DEFAULT_TASKS_CSV})",
    )
    add_rubrics_module_arg(p)
    p.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Output directory (default: a fresh timestamped "
        f"directory under {RESULTS_ROOT}, e.g. "
        f"{RESULTS_ROOT}/run_20260801_143000)",
    )
    p.add_argument(
        "--dry-run",
        action="store_true",
        help="List the runs and exit without calling the model",
    )
    p.add_argument(
        "--tasks",
        nargs="+",
        default=None,
        help="Task ID selection, e.g. T01 T02 T07 (default: every task in the CSV)",
    )
    p.add_argument(
        "--skip-preflight",
        action="store_true",
        help="Run even if terraform/tfsec/checkov are missing from PATH. "
        "Findings will be incomplete.",
    )
    p.add_argument(
        "--append",
        action="store_true",
        help="Append to existing results.csv / prompts-used.csv rather than "
        "overwriting, continuing run_ids on from however many rows already exist.",
    )
    p.add_argument(
        "--workers",
        type=int,
        default=1,
        help="Generate this many runs concurrently (default: 1, fully serial). "
        "run_ids and row order are fixed before dispatch, so this changes "
        "execution order only, not what is measured.",
    )
    add_plugin_cache_arg(p)
    return p


def main() -> int:
    """Entry point for the `iacbench` console script."""
    args = build_parser().parse_args()
    loaded = environment.load_dotenv()
    if loaded:
        print(f"loaded {', '.join(loaded)} from .env")
    if not args.dry_run:
        preflight(args.skip_preflight, provider=args.provider)
        configure_plugin_cache(args.plugin_cache_dir, args.workers)
    expectations = load_expectations(args.rubrics_module)
    output_dir = args.output if args.output is not None else default_run_dir()
    if args.output is None:
        print(f"--output not given; writing to {output_dir}")
    try:
        run_matrix(
            provider=args.provider,
            model=args.model,
            tasks_csv=args.tasks_csv,
            output_dir=output_dir,
            expectations=expectations,
            selected_tasks=tuple(args.tasks) if args.tasks else None,
            dry_run=args.dry_run,
            append=args.append,
            workers=args.workers,
        )
    except OutputDirectoryLocked as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
