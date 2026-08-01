"""Regression tests for load_expectations.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python test_load_expectations.py

Exits 0 on success, 1 on any failure.

Covers the fix for the dotted-path bug: --rubrics-module only ever
accepts a filesystem path now, loaded via importlib.util regardless of
sys.path or cwd (issue: dotted-path form silently failed when iacbench
was invoked as the installed console script from an arbitrary
directory).
"""

from __future__ import annotations

import sys
import tempfile
from pathlib import Path

from iacbench.runner import load_expectations


def main() -> int:
    failures = 0

    # Case 1: no module given -> {}
    result = load_expectations(None)
    ok = result == {}
    print(f"[{'PASS' if ok else 'FAIL'}] no module given returns {{}}")
    failures += 0 if ok else 1

    # Case 2: a real file path, resolved relative to an unrelated cwd,
    # loads correctly regardless of sys.path.
    with tempfile.TemporaryDirectory() as tmpdir:
        rubrics_path = Path(tmpdir) / "task_rubrics.py"
        rubrics_path.write_text(
            'TASK_EXPECTATIONS = {"T01": {"summary": "x", "core": [], "features": []}}\n'
        )
        result = load_expectations(str(rubrics_path))
        ok = result == {"T01": {"summary": "x", "core": [], "features": []}}
        print(f"[{'PASS' if ok else 'FAIL'}] file path loads TASK_EXPECTATIONS")
        if not ok:
            print(f"  got: {result!r}")
        failures += 0 if ok else 1

    # Case 3: a relative file path is resolved against the cwd, not
    # against some importable package on sys.path.
    with tempfile.TemporaryDirectory() as tmpdir:
        rubrics_path = Path(tmpdir) / "rubrics.py"
        rubrics_path.write_text('TASK_EXPECTATIONS = {"T02": {}}\n')
        cwd = Path.cwd()
        try:
            import os

            os.chdir(tmpdir)
            result = load_expectations("rubrics.py")
            ok = result == {"T02": {}}
        finally:
            os.chdir(cwd)
        print(f"[{'PASS' if ok else 'FAIL'}] relative file path resolves against cwd")
        if not ok:
            print(f"  got: {result!r}")
        failures += 0 if ok else 1

    print()
    print(f"{3 - failures}/3 passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
