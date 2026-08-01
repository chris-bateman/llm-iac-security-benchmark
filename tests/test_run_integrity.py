"""Regression tests for re-scan safety and the runner's tool preflight.

Both guard the same failure mode: a run that completes and writes a
plausible-looking results.csv whose numbers quietly mean something other
than what the methodology claims.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_run_integrity.py

Exits 0 on success, 1 on any failure. These cover the metadata
helpers and the preflight check only: the surrounding re-scan loop shells
out to terraform/tfsec/checkov, which test_pipeline.py exercises
end-to-end.
"""

from __future__ import annotations

import csv
import shutil
import sys
import tempfile
from pathlib import Path

from iacbench.rescan import load_existing_models, load_existing_timings
from iacbench.runner import check_required_tools, preflight

MULTI_MODEL_ROWS = [
    {"run_id": "r01", "model": "openai/gpt-5.3-codex", "generation_seconds": "8.17"},
    {"run_id": "r02", "model": "openai/gpt-5.3-codex", "generation_seconds": "18.5"},
    {"run_id": "r03", "model": "google/gemini-3.6-flash", "generation_seconds": "4.2"},
    {"run_id": "r04", "model": "qwen/qwen3-coder-next", "generation_seconds": "2.0"},
]


def _write(path: Path, rows: list[dict[str, str]]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)


def main() -> int:
    failures = 0
    total = 0

    with tempfile.TemporaryDirectory() as tmpdir:
        results_csv = Path(tmpdir) / "results.csv"
        _write(results_csv, MULTI_MODEL_ROWS)

        # A directory built with `iacbench --append` holds several models.
        # Re-scanning must keep each row's own model, not collapse them.
        total += 1
        models = load_existing_models(results_csv)
        ok = models == {
            "r01": "openai/gpt-5.3-codex",
            "r02": "openai/gpt-5.3-codex",
            "r03": "google/gemini-3.6-flash",
            "r04": "qwen/qwen3-coder-next",
        }
        print(
            f"[{'PASS' if ok else 'FAIL'}] per-row models are preserved across "
            "a multi-model run directory"
        )
        if not ok:
            print(f"  got: {models!r}")
        failures += 0 if ok else 1

        # Timings must survive the same round-trip, since re-scanning
        # never re-queries the model and can't recompute them.
        total += 1
        timings = load_existing_timings(results_csv)
        ok = timings == {"r01": 8.17, "r02": 18.5, "r03": 4.2, "r04": 2.0}
        print(f"[{'PASS' if ok else 'FAIL'}] generation timings survive a re-scan")
        if not ok:
            print(f"  got: {timings!r}")
        failures += 0 if ok else 1

    # A missing results.csv yields no models, which is what makes --model
    # a required fallback rather than dead weight.
    with tempfile.TemporaryDirectory() as tmpdir:
        total += 1
        models = load_existing_models(Path(tmpdir) / "nonexistent.csv")
        ok = models == {}
        print(f"[{'PASS' if ok else 'FAIL'}] absent results.csv yields no models")
        if not ok:
            print(f"  got: {models!r}")
        failures += 0 if ok else 1

    # Rows with an empty model column are skipped rather than mapped to "",
    # so the --model fallback applies to them.
    with tempfile.TemporaryDirectory() as tmpdir:
        total += 1
        results_csv = Path(tmpdir) / "results.csv"
        _write(
            results_csv,
            [
                {"run_id": "r01", "model": "", "generation_seconds": "1.0"},
                {"run_id": "r02", "model": "m2", "generation_seconds": "1.0"},
            ],
        )
        models = load_existing_models(results_csv)
        ok = models == {"r02": "m2"}
        print(
            f"[{'PASS' if ok else 'FAIL'}] blank model cells fall through to "
            "the --model fallback"
        )
        if not ok:
            print(f"  got: {models!r}")
        failures += 0 if ok else 1

    # A missing scanner is silent at run time (the scan records an error and
    # continues with the other tool), so a whole matrix can complete having
    # been scanned by only one of the two tools. Preflight must refuse.
    total += 1
    real_which = shutil.which
    try:
        shutil.which = lambda tool: None if tool == "tfsec" else f"/usr/bin/{tool}"
        missing = check_required_tools()
        aborted = False
        try:
            preflight(skip=False)
        except SystemExit:
            aborted = True
        # --skip-preflight must still let a deliberate run through.
        preflight(skip=True)
        ok = missing == ["tfsec"] and aborted
    finally:
        shutil.which = real_which
    print(f"[{'PASS' if ok else 'FAIL'}] preflight aborts on a missing scanner")
    if not ok:
        print(f"  missing={missing!r} aborted={aborted!r}")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
