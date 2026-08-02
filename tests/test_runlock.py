"""Regression tests for the output-directory run lock.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_runlock.py

Exits 0 on success, 1 on any failure.

Covers the guard from issue #34: two iacbench processes pointed at one
--output directory used to interleave silently, each writing the full
results.csv on completion so the last writer won and any overlapping run
was lost without a trace.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from iacbench.runlock import (
    LOCK_FILENAME,
    OutputDirectoryLocked,
    RunLock,
    _process_alive,
)


def _unused_pid() -> int:
    """Return a pid that is not running.

    Spawns a trivial child and reaps it: the pid is guaranteed to have
    existed and to be gone, which is exactly the stale-lock shape.
    """
    proc = subprocess.Popen([sys.executable, "-c", ""])
    proc.wait()
    return proc.pid


def main() -> int:  # pylint: disable=too-many-statements
    failures = 0
    total = 0

    # Case 1: acquiring writes a lock file recording this pid.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        with RunLock(out):
            lock_path = out / LOCK_FILENAME
            exists = lock_path.exists()
            holder = json.loads(lock_path.read_text(encoding="utf-8"))
        ok = exists and holder.get("pid") == os.getpid()
        print(f"[{'PASS' if ok else 'FAIL'}] acquiring writes a lock file with our pid")
        if not ok:
            print(f"  exists={exists} holder={holder!r}")
        failures += 0 if ok else 1

    # Case 2: the lock is released on normal exit from the context manager.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        with RunLock(out):
            pass
        ok = not (out / LOCK_FILENAME).exists()
        print(f"[{'PASS' if ok else 'FAIL'}] lock file is removed on normal exit")
        failures += 0 if ok else 1

    # Case 3: the lock is released even when the run raises, so a crashed
    # sweep doesn't leave a lock a later run has to diagnose.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        try:
            with RunLock(out):
                raise ValueError("boom")
        except ValueError:
            pass
        ok = not (out / LOCK_FILENAME).exists()
        print(f"[{'PASS' if ok else 'FAIL'}] lock file is removed when the run raises")
        failures += 0 if ok else 1

    # Case 4: a second acquire against a live holder is refused, and the
    # message names the holding pid so the user can find it.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        with RunLock(out):
            try:
                RunLock(out).acquire()
                ok = False
                message = "no exception raised"
            except OutputDirectoryLocked as exc:
                message = str(exc)
                ok = str(os.getpid()) in message
        print(
            f"[{'PASS' if ok else 'FAIL'}] a live lock refuses a second run "
            "and names the holding pid"
        )
        if not ok:
            print(f"  got: {message}")
        failures += 0 if ok else 1

    # Case 5: the refusal does not disturb the existing lock -- the first
    # run must keep running and keep owning the directory.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        with RunLock(out):
            try:
                RunLock(out).acquire()
            except OutputDirectoryLocked:
                pass
            holder = json.loads((out / LOCK_FILENAME).read_text(encoding="utf-8"))
            ok = holder.get("pid") == os.getpid()
        print(
            f"[{'PASS' if ok else 'FAIL'}] a refused acquire leaves the "
            "original holder's lock intact"
        )
        if not ok:
            print(f"  holder={holder!r}")
        failures += 0 if ok else 1

    # Case 6: a stale lock (recorded pid is gone) is reclaimed, not fatal.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        out.mkdir(parents=True)
        dead = _unused_pid()
        (out / LOCK_FILENAME).write_text(
            json.dumps({"pid": dead, "started_at": "2026-01-01T00:00:00+00:00"}),
            encoding="utf-8",
        )
        try:
            with RunLock(out):
                holder = json.loads((out / LOCK_FILENAME).read_text(encoding="utf-8"))
                ok = holder.get("pid") == os.getpid()
        except OutputDirectoryLocked as exc:
            ok = False
            holder = str(exc)
        print(f"[{'PASS' if ok else 'FAIL'}] a stale lock is reclaimed, not fatal")
        if not ok:
            print(f"  got: {holder!r}")
        failures += 0 if ok else 1

    # Case 7: an unparseable lock file is NOT silently reclaimed while it
    # could still belong to a live run -- the file's existence is the
    # lock. With no readable pid it is treated as stale (nothing to check
    # liveness against), but it must not crash.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        out.mkdir(parents=True)
        (out / LOCK_FILENAME).write_text("{ truncated", encoding="utf-8")
        try:
            with RunLock(out):
                holder = json.loads((out / LOCK_FILENAME).read_text(encoding="utf-8"))
                ok = holder.get("pid") == os.getpid()
        except (OutputDirectoryLocked, ValueError) as exc:
            ok = False
            holder = str(exc)
        print(
            f"[{'PASS' if ok else 'FAIL'}] a corrupt lock file is handled "
            "without crashing"
        )
        if not ok:
            print(f"  got: {holder!r}")
        failures += 0 if ok else 1

    # Case 8: release only removes a lock this process owns, so a
    # stale-reclaim race can't make one run delete another's live lock.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "run1"
        lock = RunLock(out).acquire()
        (out / LOCK_FILENAME).write_text(
            json.dumps({"pid": os.getpid() + 1, "started_at": "x"}), encoding="utf-8"
        )
        lock.release()
        ok = (out / LOCK_FILENAME).exists()
        print(
            f"[{'PASS' if ok else 'FAIL'}] release leaves a lock owned by "
            "another pid alone"
        )
        failures += 0 if ok else 1

    # Case 9: liveness check agrees with reality for self and a reaped pid.
    total += 1
    ok = _process_alive(os.getpid()) and not _process_alive(_unused_pid())
    print(
        f"[{'PASS' if ok else 'FAIL'}] _process_alive is true for self, false for a reaped pid"
    )
    failures += 0 if ok else 1

    # Case 10: the lock is created even when the output directory does not
    # exist yet -- a fresh run names a directory that has never been used.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        out = Path(tmpdir) / "nested" / "run1"
        with RunLock(out):
            ok = (out / LOCK_FILENAME).exists()
        print(f"[{'PASS' if ok else 'FAIL'}] a missing output directory is created")
        failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
