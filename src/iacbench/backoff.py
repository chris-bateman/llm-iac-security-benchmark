"""Deciding whether a failed provider call should be retried, and when.

A rate limit says nothing about the model's ability to write secure
Terraform, but an empty response scores as syntax_valid=false with zero
violations, which reads as a more secure configuration (issue #54). Failed
calls are therefore retried.

Per OpenRouter's provider-routing documentation, ``allow_fallbacks: false``
with a single ``order`` entry makes a request the pinned provider cannot
serve fail instead of being rerouted to a different quantisation. Retry is
done client-side to keep the pin.

Policy follows OpenRouter's rate-limit documentation, which says to
"retry with exponential backoff" and to "honor the ``Retry-After``
header when present".
"""

from __future__ import annotations

import random
import re
import time
from typing import Any, Callable

# Retryable per OpenRouter's error documentation: 429 is rate limiting and
# 503 is "no available model provider that meets your routing
# requirements", which for a pinned provider is transient. 502 is "your
# chosen model is down or we received an invalid response". 408 is a
# gateway-side timeout.
RETRYABLE_STATUS = frozenset({408, 429, 500, 502, 503, 504})

# A 402 means insufficient credits, which retrying cannot fix ("a 402
# without the header is not a wait-and-retry case"). The exception is
# OpenRouter's in-flight budget, which frees up on its own and carries
# Retry-After.
IN_FLIGHT_BUDGET = "openrouter_in_flight_budget"

# Transport-level faults that never reach an HTTP status. Matched on the
# exception text because urllib raises them as various exception types.
RETRYABLE_TRANSPORT = (
    r"\btimed? ?out\b",
    r"\btimeout\b",
    r"connection reset",
    r"connection refused",
    r"connection aborted",
    r"temporarily unavailable",
    r"\bEOF occurred\b",
    r"remote end closed",
    r"\bBad Gateway\b",
    r"\bService Unavailable\b",
)

DEFAULT_MAX_ATTEMPTS = 4
DEFAULT_BASE_DELAY = 2.0
DEFAULT_MAX_DELAY = 60.0
# Cap on a Retry-After wait; the attempt budget ends the retries.
RETRY_AFTER_CAP = 120.0


def parse_retry_after(value: str | None) -> float | None:
    """Seconds to wait per a Retry-After header, or None if unusable.

    RFC 9110 permits a delay in seconds or an HTTP date. Only the numeric
    form is honoured, because a date depends on the local clock agreeing
    with the provider's.
    """
    if value is None:
        return None
    text = value.strip()
    if not re.fullmatch(r"\d+(\.\d+)?", text):
        return None
    try:
        seconds = float(text)
    except ValueError:
        return None
    if seconds < 0:
        return None
    return min(seconds, RETRY_AFTER_CAP)


def _error_metadata(body: dict[str, Any] | None) -> dict[str, Any]:
    """The ``error.metadata`` object from a parsed error body, if any."""
    if not isinstance(body, dict):
        return {}
    error = body.get("error")
    if not isinstance(error, dict):
        return {}
    metadata = error.get("metadata")
    return metadata if isinstance(metadata, dict) else {}


def is_retryable_status(status: int, body: dict[str, Any] | None = None) -> bool:
    """Whether an HTTP status from OpenRouter is worth another attempt.

    ``body`` is the parsed error payload when one was returned. It is only
    consulted for 402.
    """
    if status in RETRYABLE_STATUS:
        return True
    if status == 402:
        metadata = _error_metadata(body)
        return metadata.get("limit_source") == IN_FLIGHT_BUDGET
    return False


def is_retryable_transport(message: str) -> bool:
    """Whether a transport-level failure message is worth another attempt."""
    return any(
        re.search(pattern, message, re.IGNORECASE) for pattern in RETRYABLE_TRANSPORT
    )


def backoff_delay(
    attempt: int,
    *,
    retry_after: float | None = None,
    base: float = DEFAULT_BASE_DELAY,
    maximum: float = DEFAULT_MAX_DELAY,
    jitter: bool = True,
) -> float:
    """Seconds to wait before *attempt* (1-based: the wait after attempt 1).

    A usable Retry-After is returned as given. Otherwise the delay doubles
    per attempt, with full jitter so concurrent workers do not retry
    together.
    """
    if retry_after is not None:
        return retry_after
    delay = min(base * (2 ** max(attempt - 1, 0)), maximum)
    if jitter:
        # Full jitter (AWS's term): uniform over [0, delay].
        delay = random.uniform(0.0, delay)
    return delay


def retrying_openrouter_call(
    call_once: Callable[..., dict[str, Any]],
) -> Callable[..., dict[str, Any]]:
    """Wrap a single-attempt OpenRouter call in the retry policy.

    The attempt function is passed in, so this module does not import the
    runner and the policy can be tested against a stub.
    """

    def call(
        model: str,
        prompt: str,
        *,
        max_attempts: int = DEFAULT_MAX_ATTEMPTS,
        sleep: Callable[[float], None] = time.sleep,
        **kwargs: Any,
    ) -> dict[str, Any]:
        """Call OpenRouter, retrying a provider-side failure with backoff.

        An empty response scores as syntax_valid=false with zero violations,
        which reads as a more secure configuration (issue #54).

        duration_seconds accumulates across attempts and excludes time spent
        sleeping; the waiting is reported as retry_wait_seconds.
        """
        attempts_made = 0
        generation_seconds = 0.0
        waited = 0.0
        history: list[str] = []
        result: dict[str, Any] = {}

        for attempt in range(1, max_attempts + 1):
            attempts_made = attempt
            result = call_once(model, prompt, **kwargs)
            generation_seconds += float(result.get("duration_seconds") or 0.0)

            error = result.get("error")
            if not error:
                break

            status = result.get("http_status")
            if result.get("retryable"):
                # The attempt function classified this itself by exception
                # type, so the message text is not checked.
                retryable = True
            elif status is not None:
                retryable = is_retryable_status(status, result.get("error_body"))
            else:
                # No status means no HTTP exchange completed: a transport
                # fault, classified on the message text.
                retryable = is_retryable_transport(str(error))

            history.append(f"attempt {attempt}: {error}")
            if not retryable or attempt == max_attempts:
                break

            delay = backoff_delay(attempt, retry_after=result.get("retry_after"))
            print(
                f"    provider fault (attempt {attempt}/{max_attempts}), "
                f"retrying in {delay:.1f}s: {str(error)[:120]}",
                flush=True,
            )
            sleep(delay)
            waited += delay

        result = dict(result)
        # Recorded even on success, so rows that needed retries can be found.
        result["duration_seconds"] = generation_seconds
        result["attempts"] = attempts_made
        result["retry_wait_seconds"] = round(waited, 3)
        if history:
            result["retry_history"] = history
        return result

    return call
