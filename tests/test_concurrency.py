"""Regression tests for concurrent generation preserving measurement order.

Concurrency is a speed optimisation that must not change what is
measured. These cover the two ways it could: rows landing in
completion order rather than input order, and an interrupted sweep
leaving holes in results.csv.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_concurrency.py

Exits 0 on success, 1 on any failure. Uses a stub executor rather than
real provider calls, so nothing here touches the network.
"""

from __future__ import annotations

import random
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from iacbench import scanners
from iacbench.runner import _run_concurrent


def _planned(n: int) -> list[tuple[str, dict[str, str]]]:
    return [(f"r{i:02d}", {"task_id": f"T{i:02d}"}) for i in range(1, n + 1)]


def main() -> int:  # pylint: disable=too-many-statements
    """Run every check, printing one line each; non-zero on any failure."""
    failures = 0
    total = 0

    # Deliberately jittered durations so completion order differs from
    # input order -- the whole point of the ordering guarantee.
    def jittery(run_id: str, row: dict[str, str]) -> dict[str, Any]:
        time.sleep(random.uniform(0.001, 0.05))
        return {"run_id": run_id, "task_id": row["task_id"]}

    planned = _planned(12)
    flushes: list[list[dict[str, Any]]] = []
    rows: list[dict[str, Any]] = []
    _run_concurrent(
        planned,
        jittery,
        rows,
        0,
        lambda written: flushes.append([dict(r) for r in written]),
        workers=6,
    )

    total += 1
    ok = [r["run_id"] for r in rows] == [rid for rid, _ in planned]
    print(f"[{'PASS' if ok else 'FAIL'}] concurrent rows land in input order")
    if not ok:
        print(f"  got: {[r.get('run_id') for r in rows]}")
    failures += 0 if ok else 1

    # Each row must keep its own task: a row landing under another row's
    # run_id would silently mislabel every downstream statistic.
    total += 1
    ok = all(r["task_id"] == f"T{i:02d}" for i, r in enumerate(rows, start=1))
    print(f"[{'PASS' if ok else 'FAIL'}] each run_id keeps its own task payload")
    failures += 0 if ok else 1

    # Every intermediate flush must be a prefix with no gaps, so killing a
    # run mid-sweep truncates results.csv rather than holing it.
    total += 1
    ok = True
    for written in flushes:
        if any(not r for r in written):
            ok = False
            break
        expected = [rid for rid, _ in planned][: len(written)]
        if [r["run_id"] for r in written] != expected:
            ok = False
            break
    print(f"[{'PASS' if ok else 'FAIL'}] every partial flush is a gapless prefix")
    failures += 0 if ok else 1

    # The final flush must hold every row exactly once.
    total += 1
    ok = len(flushes[-1]) == len(planned) and len(
        {r["run_id"] for r in flushes[-1]}
    ) == len(planned)
    print(f"[{'PASS' if ok else 'FAIL'}] final flush holds every row exactly once")
    failures += 0 if ok else 1

    # Appending to an existing directory must not disturb rows already
    # present, and must slot new rows after them.
    total += 1
    existing = [{"run_id": "old1"}, {"run_id": "old2"}]
    planned2 = _planned(4)
    _run_concurrent(
        planned2,
        jittery,
        existing,
        2,
        lambda written: None,
        workers=3,
    )
    ok = [r["run_id"] for r in existing] == ["old1", "old2", "r01", "r02", "r03", "r04"]
    print(
        f"[{'PASS' if ok else 'FAIL'}] --append keeps existing rows ahead of new ones"
    )
    if not ok:
        print(f"  got: {[r.get('run_id') for r in existing]}")
    failures += 0 if ok else 1

    # No two live threads may share a terraform plugin cache slot. The
    # cache is not concurrency safe, and sharing one produced "cached
    # package ... does not match any of the checksums recorded in the
    # dependency lock file" -- recorded as syntax_valid=false with zero
    # violations, i.e. a valid config silently scored as unscannable.
    #
    # The previous implementation derived the slot from the dispatch
    # index (idx % slots). With more rows than workers that is not
    # sufficient: indices mapping to the same slot run on different
    # threads at different times, and nothing stopped two overlapping.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        scanners.set_plugin_cache_slots(Path(tmpdir), 6)
        active: dict[int, set[int]] = {}
        collisions: list[tuple[int, int]] = []
        guard = threading.Lock()

        def scan_like(idx: int) -> None:
            scanners.claim_cache_slot(idx)
            slot = scanners._CACHE_SLOT.index  # pylint: disable=protected-access
            tid = threading.get_ident()
            with guard:
                holders = active.setdefault(slot, set())
                holders.add(tid)
                if len(holders) > 1:
                    collisions.append((slot, len(holders)))
            time.sleep(random.uniform(0.001, 0.02))
            with guard:
                active[slot].discard(tid)

        with ThreadPoolExecutor(max_workers=6) as pool:
            list(pool.map(scan_like, range(90)))

        ok = not collisions
    print(
        f"[{'PASS' if ok else 'FAIL'}] no two concurrent threads share a "
        "plugin cache slot"
    )
    if not ok:
        print(f"  {len(collisions)} collisions, e.g. {collisions[:3]}")
    failures += 0 if ok else 1

    # An abort must stop the sweep, not merely mark it. Every job is
    # submitted upfront, and the executor's shutdown drains what it has
    # already queued -- so without explicit cancellation an abort at job 3
    # of 40 still runs the remaining 37. Observed in a live run: a stalled
    # generation aborted at r63 and r64-r80 generated anyway, spending
    # tokens on a provider just found unable to serve the run and writing
    # more of the zero-violation rows the abort exists to prevent.
    total += 1
    planned3 = [(f"r{i:02d}", {"task_id": f"T{i:02d}"}) for i in range(1, 41)]
    ran: list[str] = []
    ran_guard = threading.Lock()

    def abort_on_third(run_id: str, _row: dict[str, str]) -> dict[str, Any]:
        with ran_guard:
            ran.append(run_id)
        if run_id == "r03":
            raise SystemExit(f"error: aborting at {run_id} -- generation failed")
        time.sleep(0.01)
        return {"run_id": run_id}

    rows3: list[dict[str, Any]] = []
    flushed: list[int] = []
    raised = False
    try:
        _run_concurrent(
            planned3,
            abort_on_third,
            rows3,
            0,
            lambda written: flushed.append(len(written)),
            workers=4,
        )
    except SystemExit:
        raised = True

    # Not an exact count: jobs already in flight when the abort fires do
    # finish. What matters is that dispatch stops well short of all 40.
    ok = raised and len(ran) < 15
    # r01 and r02 completed before the abort, so the flush must have kept
    # them -- an aborted sweep has to leave a resumable prefix, not nothing.
    ok = ok and flushed and max(flushed) >= 2
    print(
        f"[{'PASS' if ok else 'FAIL'}] an abort stops dispatch and keeps the "
        "finished prefix"
    )
    if not ok:
        print(f"  raised={raised} ran={len(ran)}/40 flushed={flushed[-3:]}")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
