"""Tests for the provider-fault retry policy.

A failed generation does not score as a missing measurement: an empty
response records syntax_valid=false with zero violations, and zero
violations reads as a *more secure* configuration (issue #54). So the
question of which faults are retried is the question of which provider
behaviours get attributed to the model, and these tests pin the
classification down rather than leaving it to inspection.

Policy is checked against OpenRouter's documented semantics: 429 and 503
are retryable, a plain 402 is not, and a Retry-After header is honoured
when it is the numeric form. The retry loop itself is exercised against a
stub attempt function and an instrumented sleep, so nothing here touches
the network or waits in real time.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_backoff.py

Exits 0 on success, 1 on any failure.
"""

from __future__ import annotations

import sys

from iacbench import backoff


def _in_flight_402() -> dict:
    """An error body for the one 402 that waiting does resolve."""
    return {"error": {"metadata": {"limit_source": backoff.IN_FLIGHT_BUDGET}}}


def _stub(outcomes: list[dict]) -> tuple:
    """An attempt function returning each outcome in turn, and its call log."""
    calls: list[str] = []

    def call_once(model: str, prompt: str, **kwargs) -> dict:
        # prompt and kwargs are accepted and ignored: this stub stands in
        # for the real attempt function, whose signature it must match.
        del prompt, kwargs
        calls.append(model)
        return dict(outcomes[min(len(calls) - 1, len(outcomes) - 1)])

    return call_once, calls


def main() -> int:  # pylint: disable=too-many-statements
    """Run every check, printing one line each; non-zero on any failure."""
    failures = 0
    total = 0

    # --- which statuses are worth another attempt -----------------------
    # Per OpenRouter's error documentation: 429 is rate limiting, 503 is
    # no available provider meeting the routing requirements, which for a
    # pinned provider is a transient capacity statement. A rejected key or
    # unknown slug is none of those and no amount of waiting fixes it.
    total += 1
    retryable = (408, 429, 500, 502, 503, 504)
    terminal = (200, 400, 401, 403, 404, 422)
    ok = all(backoff.is_retryable_status(s) for s in retryable) and all(
        not backoff.is_retryable_status(s) for s in terminal
    )
    print(f"[{'PASS' if ok else 'FAIL'}] 429 and 5xx retry, 4xx auth errors do not")
    failures += 0 if ok else 1

    # --- 402 turns on the metadata, not the status ----------------------
    # Insufficient credits cannot be waited out; the in-flight budget can.
    # Getting this backwards either burns the attempt budget on a fault
    # that will never clear, or gives up on one that would have.
    total += 1
    ok = (
        not backoff.is_retryable_status(402)
        and not backoff.is_retryable_status(402, {"error": {"message": "no credits"}})
        and not backoff.is_retryable_status(
            402, {"error": {"metadata": {"limit_source": "account_balance"}}}
        )
        and backoff.is_retryable_status(402, _in_flight_402())
    )
    print(f"[{'PASS' if ok else 'FAIL'}] only the in-flight-budget 402 is retried")
    failures += 0 if ok else 1

    # --- a malformed error body must not raise --------------------------
    # The body is whatever the provider sent; a 402 arriving with a string
    # or a null where the object was expected should decide "terminal",
    # not crash the run partway through a 400-configuration collection.
    total += 1
    try:
        ok = not any(
            backoff.is_retryable_status(402, body)
            for body in (None, {}, {"error": None}, {"error": {"metadata": None}})
        )
    except (TypeError, AttributeError) as exc:  # pragma: no cover
        ok = False
        print(f"    raised {exc!r}")
    print(f"[{'PASS' if ok else 'FAIL'}] a malformed error body decides, not raises")
    failures += 0 if ok else 1

    # --- transport faults, which carry no HTTP status --------------------
    total += 1
    transport = (
        "openrouter error: i/o timeout",
        "openrouter error: connection reset by peer",
        "openrouter error: Connection refused",
        "openrouter error: EOF occurred in violation of protocol",
        "openrouter error: remote end closed connection",
        "openrouter error: service temporarily unavailable",
    )
    not_transport = (
        "OPENROUTER_API_KEY is not set",
        "openrouter HTTP 404: no such model",
        "no terraform code in response",
    )
    ok = all(backoff.is_retryable_transport(m) for m in transport) and all(
        not backoff.is_retryable_transport(m) for m in not_transport
    )
    print(f"[{'PASS' if ok else 'FAIL'}] transport faults retry, a bad key does not")
    failures += 0 if ok else 1

    # --- Retry-After: numeric honoured, HTTP-date refused ---------------
    # RFC 9110 permits both forms. The date form is refused deliberately:
    # it requires this machine's clock to agree with the provider's, and a
    # skewed clock would turn a two-second throttle into a wait of hours.
    total += 1
    ok = (
        backoff.parse_retry_after("7") == 7.0
        and backoff.parse_retry_after(" 2.5 ") == 2.5
        and backoff.parse_retry_after("0") == 0.0
        and backoff.parse_retry_after("Wed, 21 Oct 2026 07:28:00 GMT") is None
        and backoff.parse_retry_after("soon") is None
        and backoff.parse_retry_after("-5") is None
        and backoff.parse_retry_after("") is None
        and backoff.parse_retry_after(None) is None
    )
    print(f"[{'PASS' if ok else 'FAIL'}] Retry-After takes seconds, refuses a date")
    failures += 0 if ok else 1

    # --- an implausible Retry-After is capped ---------------------------
    total += 1
    ok = backoff.parse_retry_after("99999") == backoff.RETRY_AFTER_CAP
    print(f"[{'PASS' if ok else 'FAIL'}] an implausible Retry-After is capped")
    failures += 0 if ok else 1

    # --- the delay schedule ---------------------------------------------
    # Retry-After wins outright; otherwise doubling, capped. Jitter is off
    # here so the schedule itself is what is under test.
    total += 1
    plain = [backoff.backoff_delay(a, jitter=False) for a in (1, 2, 3, 4)]
    ok = (
        plain == [2.0, 4.0, 8.0, 16.0]
        and backoff.backoff_delay(20, jitter=False) == backoff.DEFAULT_MAX_DELAY
        and backoff.backoff_delay(1, retry_after=7.0, jitter=False) == 7.0
        # Retry-After wins even when it is shorter than the computed delay.
        and backoff.backoff_delay(4, retry_after=1.0, jitter=False) == 1.0
    )
    print(f"[{'PASS' if ok else 'FAIL'}] delay doubles to a cap, Retry-After overrides")
    failures += 0 if ok else 1

    # --- jitter spreads concurrent workers ------------------------------
    # With five workers throttled by the same provider, a fixed delay
    # returns them all at the same instant and re-triggers the limit. The
    # property that matters is spread within [0, delay], not any one value.
    total += 1
    draws = [backoff.backoff_delay(3, jitter=True) for _ in range(200)]
    ok = all(0.0 <= d <= 8.0 for d in draws) and len(set(draws)) > 150
    print(f"[{'PASS' if ok else 'FAIL'}] jitter spreads retries across [0, delay]")
    failures += 0 if ok else 1

    # --- a success on the first attempt does not retry ------------------
    total += 1
    call_once, calls = _stub([{"text": "resource {}", "duration_seconds": 1.5}])
    result = backoff.retrying_openrouter_call(call_once)("m", "p", sleep=lambda _: None)
    ok = (
        len(calls) == 1
        and result["attempts"] == 1
        and result["duration_seconds"] == 1.5
        and result["retry_wait_seconds"] == 0.0
        and "retry_history" not in result
    )
    print(f"[{'PASS' if ok else 'FAIL'}] a first-attempt success is not retried")
    failures += 0 if ok else 1

    # --- a 429 then a success yields the success -------------------------
    # This is the case the whole module exists for: the row that would
    # otherwise have recorded a provider's throttling as zero violations.
    total += 1
    slept: list[float] = []
    call_once, calls = _stub(
        [
            {
                "error": "openrouter HTTP 429: rate limited",
                "http_status": 429,
                "retry_after": 3.0,
                "duration_seconds": 0.2,
            },
            {"text": "resource {}", "duration_seconds": 2.0},
        ]
    )
    result = backoff.retrying_openrouter_call(call_once)("m", "p", sleep=slept.append)
    ok = (
        len(calls) == 2
        and not result.get("error")
        and result["text"] == "resource {}"
        and result["attempts"] == 2
        # Generation time accumulates across attempts; the wait does not
        # enter it, so generation_seconds stays a measure of generation.
        and result["duration_seconds"] == 2.2
        and slept == [3.0]
        and result["retry_wait_seconds"] == 3.0
        and len(result["retry_history"]) == 1
    )
    print(f"[{'PASS' if ok else 'FAIL'}] a 429 then a success records the success")
    failures += 0 if ok else 1

    # --- a fatal fault is not retried at all ----------------------------
    # A rejected key affects every remaining row. Retrying it four times
    # per configuration would turn one fault into 1,600 pointless calls.
    total += 1
    call_once, calls = _stub(
        [
            {
                "error": "openrouter HTTP 401: invalid key",
                "http_status": 401,
                "duration_seconds": 0.1,
            }
        ]
    )
    result = backoff.retrying_openrouter_call(call_once)("m", "p", sleep=lambda _: None)
    ok = len(calls) == 1 and result["attempts"] == 1 and result["error"]
    print(f"[{'PASS' if ok else 'FAIL'}] a rejected key is not retried")
    failures += 0 if ok else 1

    # --- a sustained fault exhausts the budget and still reports --------
    # The caller aborts on this, because a 429 that outlasts four backed-off
    # attempts is a capacity problem the run cannot wait out -- and the row
    # it would write is exactly the misattribution artefact.
    total += 1
    slept = []
    call_once, calls = _stub(
        [
            {
                "error": "openrouter HTTP 429: rate limited",
                "http_status": 429,
                "duration_seconds": 0.1,
            }
        ]
    )
    result = backoff.retrying_openrouter_call(call_once)(
        "m", "p", max_attempts=3, sleep=slept.append
    )
    ok = (
        len(calls) == 3
        and result["attempts"] == 3
        and result["error"]
        and len(result["retry_history"]) == 3
        # Two waits for three attempts: nothing is slept after the last.
        and len(slept) == 2
    )
    print(f"[{'PASS' if ok else 'FAIL'}] a sustained 429 exhausts the budget, no more")
    failures += 0 if ok else 1

    # --- a transport fault with no status is retried ---------------------
    total += 1
    call_once, calls = _stub(
        [
            {"error": "openrouter error: i/o timeout", "duration_seconds": 30.0},
            {"text": "resource {}", "duration_seconds": 2.0},
        ]
    )
    result = backoff.retrying_openrouter_call(call_once)("m", "p", sleep=lambda _: None)
    ok = len(calls) == 2 and not result.get("error") and result["attempts"] == 2
    print(f"[{'PASS' if ok else 'FAIL'}] a timeout with no HTTP status is retried")
    failures += 0 if ok else 1

    # --- a self-classified fault is retried on its own say-so -----------
    # The 300s wall-clock deadline is the case that motivated this: its
    # message ("no response after 300s (wall-clock deadline...)") contains
    # none of the words a transport pattern looks for, so text matching
    # scored it terminal and the stall went unretried in a live run. The
    # attempt function flags it by exception type instead.
    total += 1
    stall = (
        "openrouter error: no response after 300s (wall-clock deadline; the "
        "connection may still have been trickling data)"
    )
    call_once, calls = _stub(
        [
            {"error": stall, "retryable": True, "duration_seconds": 300.0},
            {"text": "resource {}", "duration_seconds": 3.0},
        ]
    )
    result = backoff.retrying_openrouter_call(call_once)("m", "p", sleep=lambda _: None)
    ok = (
        len(calls) == 2
        and not result.get("error")
        and result["attempts"] == 2
        # The flag is required precisely because the text does not match.
        and not backoff.is_retryable_transport(stall)
    )
    print(f"[{'PASS' if ok else 'FAIL'}] a type-flagged stall retries despite its text")
    failures += 0 if ok else 1

    # --- the flag cannot rescue a fault that is genuinely terminal -------
    # It is set by the attempt function, so it must not be inferable from
    # an error the runner never flagged.
    total += 1
    call_once, calls = _stub(
        [
            {
                "error": "openrouter HTTP 401: invalid key",
                "http_status": 401,
                "duration_seconds": 0.1,
            }
        ]
    )
    result = backoff.retrying_openrouter_call(call_once)("m", "p", sleep=lambda _: None)
    ok = len(calls) == 1 and result["attempts"] == 1
    print(f"[{'PASS' if ok else 'FAIL'}] an unflagged 401 stays terminal")
    failures += 0 if ok else 1

    # --- kwargs reach the attempt function untouched ---------------------
    # The wrapper is bound under the name callers already use, so the
    # existing call sites pass provider routing and seeds positionally and
    # by keyword; dropping one would silently unpin the provider.
    total += 1
    seen: dict = {}

    def recording(model: str, prompt: str, **kwargs) -> dict:
        seen.update({"model": model, "prompt": prompt, **kwargs})
        return {"text": "ok", "duration_seconds": 0.1}

    backoff.retrying_openrouter_call(recording)(
        "anthropic/claude-sonnet-5",
        "write terraform",
        provider={"order": ["Parasail"], "allow_fallbacks": False},
        seed=42,
        sleep=lambda _: None,
    )
    ok = (
        seen["model"] == "anthropic/claude-sonnet-5"
        and seen["prompt"] == "write terraform"
        and seen["seed"] == 42
        and seen["provider"]["allow_fallbacks"] is False
        and "sleep" not in seen
        and "max_attempts" not in seen
    )
    print(f"[{'PASS' if ok else 'FAIL'}] routing and seed kwargs pass through intact")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
