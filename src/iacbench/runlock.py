"""Exclusive advisory lock over a run's output directory.

Two processes pointed at the same ``--output`` directory interleave
silently: each writes the full ``results.csv`` on completion, so the last
writer wins and any partially-overlapping run is lost without a trace.
Runs also compete for CPU, making each look pathologically slow. That is
cheap to hit by accident on a long sweep -- a forgotten background job,
or a re-run after an apparent stall.

The lock is a ``.iacbench.lock`` file in the run directory holding the
holder's pid and start time, created with ``O_CREAT | O_EXCL`` so
creation is atomic. A live lock aborts the run naming the holding pid; a
stale one (holder gone) is reported and reclaimed.

``--append`` takes the same lock rather than bypassing it: appending to a
directory another process is actively writing is exactly the corruption
this prevents.

Scope is deliberately a local advisory lock. Cross-machine locking (NFS
and friends) is not attempted -- ``O_EXCL`` is not reliably atomic there,
and the realistic failure is two shells on one machine.
"""

from __future__ import annotations

import atexit
import json
import os
import signal
import sys
from datetime import datetime, timezone
from pathlib import Path
from types import FrameType
from typing import Any

LOCK_FILENAME = ".iacbench.lock"


class OutputDirectoryLocked(RuntimeError):
    """Raised when another live process already holds the run directory."""


def _process_alive(pid: int) -> bool:
    """Report whether `pid` is a live process.

    Signal 0 performs the existence and permission checks without
    delivering anything. EPERM means the process exists but is owned by
    another user, which still counts as alive.
    """
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def _read_holder(lock_path: Path) -> dict[str, Any]:
    """Read an existing lock file, tolerating truncation or corruption.

    A lock file that cannot be parsed is treated as having an unknown
    holder rather than as an error: the file's existence is the lock, and
    an unreadable one must not be silently reclaimed.
    """
    try:
        parsed = json.loads(lock_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return parsed if isinstance(parsed, dict) else {}


def _describe(holder: dict[str, Any]) -> str:
    pid = holder.get("pid", "unknown")
    started = holder.get("started_at", "unknown start time")
    argv = holder.get("argv")
    described = f"pid {pid}, started {started}"
    if argv:
        described += f", command: {argv}"
    return described


class RunLock:
    """Hold an exclusive lock on a run directory for the life of a run.

    Usable as a context manager. Release is also registered with
    ``atexit`` and on SIGINT/SIGTERM, so an interrupted sweep does not
    leave a lock behind that a later run has to diagnose as stale.
    """

    def __init__(self, output_dir: Path) -> None:
        self.output_dir = output_dir
        self.path = output_dir / LOCK_FILENAME
        self._acquired = False
        self._previous_handlers: dict[int, Any] = {}

    def acquire(self) -> RunLock:
        """Take the lock, reclaiming it if the recorded holder is gone.

        Raises:
            OutputDirectoryLocked: another live process holds the directory.
        """
        self.output_dir.mkdir(parents=True, exist_ok=True)
        try:
            self._create()
        except FileExistsError:
            holder = _read_holder(self.path)
            pid = holder.get("pid")
            if isinstance(pid, int) and _process_alive(pid):
                raise OutputDirectoryLocked(
                    f"{self.output_dir} is already in use by another iacbench "
                    f"run ({_describe(holder)}).\n"
                    "Two runs writing one output directory overwrite each "
                    "other's results.csv. Wait for it to finish, or use a "
                    "different --output.\n"
                    f"If that process is definitely gone, delete {self.path}."
                ) from None
            print(
                f"Reclaiming stale lock {self.path} ({_describe(holder)}); "
                "no such process is running.",
                file=sys.stderr,
            )
            self.path.unlink(missing_ok=True)
            self._create()

        self._acquired = True
        atexit.register(self.release)
        self._install_signal_handlers()
        return self

    def _create(self) -> None:
        """Create the lock file, failing if it already exists."""
        payload = {
            "pid": os.getpid(),
            "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "argv": " ".join(sys.argv),
        }
        fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2)

    def _install_signal_handlers(self) -> None:
        """Release on SIGINT/SIGTERM, then defer to the previous handler.

        Only installed on the main thread; ``signal.signal`` raises
        elsewhere, and a library call from a worker thread should not be
        rewriting process-wide handlers anyway.
        """
        for signum in (signal.SIGINT, signal.SIGTERM):
            try:
                self._previous_handlers[signum] = signal.getsignal(signum)
                signal.signal(signum, self._handle_signal)
            except (ValueError, OSError):
                self._previous_handlers.pop(signum, None)

    def _handle_signal(self, signum: int, frame: FrameType | None) -> None:
        self.release()
        previous = self._previous_handlers.get(signum, signal.SIG_DFL)
        if callable(previous):
            previous(signum, frame)
            return
        signal.signal(signum, previous)
        os.kill(os.getpid(), signum)

    def release(self) -> None:
        """Drop the lock if this process still owns it.

        Only removes a lock file recording this pid, so a stale-reclaim
        race cannot make one run delete another's live lock.
        """
        if not self._acquired:
            return
        self._acquired = False
        holder = _read_holder(self.path)
        if holder.get("pid") == os.getpid():
            self.path.unlink(missing_ok=True)

    def __enter__(self) -> RunLock:
        return self.acquire()

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.release()
