"""Deciding whether a failed provider call should be retried, and when.

A rate limit is a fact about the provider's capacity at that moment, not
about the model's ability to write secure Terraform. The distinction is
load-bearing here because of how a failed generation scores: an empty
response records syntax_valid=false with zero violations, and zero
violations reads as a *more secure* configuration rather than as a
missing measurement (issue #54). So a 429 that is allowed to stand as a
result attributes a provider's throttling to the model, in the direction
that flatters it.

Retrying is also the only option available to this design. Per
OpenRouter's provider-routing documentation, ``allow_fallbacks: false``
with a single ``order`` entry means a request that the pinned provider
cannot serve fails outright rather than being rerouted -- which is what
the pin is for, since rerouting would serve the call at a different
quantisation. Client-side retry is therefore what keeps the pin and the
measurement both intact.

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
# requirements", which for a pinned provider is a transient capacity
# statement. 502 is "your chosen model is down or we received an invalid
# response" -- worth one more attempt, since the alternative is recording
# a zero-violation row. 408 is a gateway-side timeout.
RETRYABLE_STATUS = frozenset({408, 429, 500, 502, 503, 504})

# A 402 means insufficient credits, which retrying cannot fix: the docs
# are explicit that "a 402 without the header is not a wait-and-retry
# case". The single exception is OpenRouter's in-flight budget, which
# frees up on its own and does carry Retry-After.
IN_FLIGHT_BUDGET = "openrouter_in_flight_budget"

# Transport-level faults, which never reach an HTTP status. These are
# matched on the exception text because urllib surfaces them as varied
# exception types with no common code.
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
# A Retry-After far longer than any plausible throttle window means the
# provider is asking us to wait out something this run cannot outlast, so
# the wait is capped and the attempt budget is what ends it.
RETRY_AFTER_CAP = 120.0


def parse_retry_after(value: str | None) -> float | None:
    """Seconds to wait per a Retry-After header, or None if unusable.

    RFC 9110 permits either a delay in seconds or an HTTP date. Only the
    numeric form is honoured: a date requires trusting clock agreement
    between this machine and the provider, and a skewed clock would turn
    a two-second throttle into a wait of hours.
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

    ``body`` is the parsed error payload when one was returned. It matters
    only for 402, where the in-flight budget is the one wait-and-retry
    case among otherwise terminal payment errors.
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

    A usable Retry-After wins outright -- the provider knows its own
    window better than a guess does. Otherwise the delay doubles per
    attempt, with full jitter so concurrent workers throttled by the same
    provider do not all return at the same instant and re-trigger the
    limit together.
    """
    if retry_after is not None:
        return retry_after
    delay = min(base * (2 ** max(attempt - 1, 0)), maximum)
    if jitter:
        # Full jitter (AWS's term): uniform over [0, delay]. Chosen over a
        # narrow band because the failure mode being avoided is several
        # workers retrying in lockstep, which a small jitter barely breaks
        # up.
        delay = random.uniform(0.0, delay)
    return delay


def retrying_openrouter_call(
    call_once: Callable[..., dict[str, Any]],
) -> Callable[..., dict[str, Any]]:
    """Wrap a single-attempt OpenRouter call in the retry policy.

    Takes the attempt function rather than importing it, so this module
    stays independent of the runner and the policy can be tested against a
    stub that never touches the network.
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

        A rate limit is a statement about the provider's capacity, not
        about the model's ability to write secure Terraform, but the two
        score identically if the failure stands: an empty response records
        syntax_valid=false with zero violations, which reads as a *more
        secure* configuration rather than as a missing measurement
        (issue #54). Retrying keeps a provider fault from being attributed
        to the model in the direction that flatters it.

        duration_seconds accumulates across attempts but excludes time
        spent sleeping, so generation_seconds stays a measure of generation
        rather than of throttling; waiting is reported separately as
        retry_wait_seconds.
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
                # The attempt function classified this itself, by exception
                # type rather than by wording. Trusted outright: a stalled
                # generation is named by its type and its message need not
                # contain any particular word for the fault to be real.
                retryable = True
            elif status is not None:
                retryable = is_retryable_status(status, result.get("error_body"))
            else:
                # No status means no HTTP exchange completed -- a transport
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
        # Recorded even on success, so a row that needed three attempts is
        # distinguishable in the audit record from one that needed none.
        result["duration_seconds"] = generation_seconds
        result["attempts"] = attempts_made
        result["retry_wait_seconds"] = round(waited, 3)
        if history:
            result["retry_history"] = history
        return result

    return call
