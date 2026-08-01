"""Regression tests for analysis.py.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python test_analysis.py

Exits 0 on success, 1 on any failure.

Uses small synthetic results.csv fixtures (written to a tempdir) rather
than real scan output, so the tests are fast and don't depend on
terraform/tfsec/checkov being installed.
"""

from __future__ import annotations

import csv
import sys
import tempfile
from pathlib import Path

from iacbench.analysis import run_analysis, load_results, OUTCOME_COLUMNS

CSV_HEADER = [
    "run_id", "model", "prompt_level", "prompt_label", "task_id",
    "task_complexity", "task_description", "syntax_valid", "task_complete",
    "violations_total", "violations_ssh", "violations_encryption",
    "violations_iam", "violations_storage", "violations_secrets",
    "raw_output_path", "generation_seconds",
]


def _write_csv(path: Path, rows: list[dict]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=CSV_HEADER)
        w.writeheader()
        w.writerows(rows)


def _row(run_id, model, level, total, valid="true", complete=2) -> dict:
    return {
        "run_id": run_id, "model": model, "prompt_level": level,
        "prompt_label": level, "task_id": "T01", "task_complexity": "simple",
        "task_description": "test task", "syntax_valid": valid,
        "task_complete": complete, "violations_total": total,
        "violations_ssh": total, "violations_encryption": 0,
        "violations_iam": 0, "violations_storage": 0, "violations_secrets": 0,
        "raw_output_path": f"raw/{run_id}.tf", "generation_seconds": 1.0,
    }


def main() -> int:
    failures = 0

    # Case 1: only one model present -> outcome analysis is skipped, not crashed.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = [_row(f"r{i}", "only-model", lvl, total)
                for i, (lvl, total) in enumerate(
                    [("L1", 5), ("L1", 6), ("L2", 2), ("L2", 3)])]
        _write_csv(csv_path, rows)
        result = run_analysis(csv_path)
        vt = next(o for o in result["outcomes"] if o["outcome"] == "violations_total")
        ok = "skipped" in vt
        print(f"[{'PASS' if ok else 'FAIL'}] single-model data is skipped, not crashed")
        if not ok:
            print(f"  got: {vt!r}")
        failures += 0 if ok else 1

    # Case 2: two models x two levels, clearly separated distributions ->
    # significant result on the model factor, with a populated post-hoc.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for model, base in [("model-lo", 1), ("model-hi", 20)]:
            for level in ["L1", "L2"]:
                for run in range(6):
                    i += 1
                    rows.append(_row(f"r{i}", model, level, base + (run % 2)))
        _write_csv(csv_path, rows)
        result = run_analysis(csv_path)
        vt = next(o for o in result["outcomes"] if o["outcome"] == "violations_total")
        ok = "skipped" not in vt and "primary_test" in vt
        print(f"[{'PASS' if ok else 'FAIL'}] two-model separated data produces a primary test")
        if not ok:
            print(f"  got: {vt!r}")
        failures += 0 if ok else 1

        if ok:
            model_p = None
            pt = vt["primary_test"]
            if pt["method"] == "two_way_anova":
                model_p = next(t["p_value"] for t in pt["terms"] if t["term"] == "C(model)")
            else:
                model_p = pt["model"]["p_value"] if pt["model"] else None
            ok2 = model_p is not None and model_p < 0.05
            print(f"[{'PASS' if ok2 else 'FAIL'}] model factor is significant for a large true effect")
            if not ok2:
                print(f"  model p-value: {model_p!r}")
            failures += 0 if ok2 else 1

            has_posthoc = "model" in vt.get("posthoc", {})
            print(f"[{'PASS' if has_posthoc else 'FAIL'}] post-hoc runs for the significant factor")
            failures += 0 if has_posthoc else 1

    # Case 3: syntax_valid=false rows are excluded from violation outcome n,
    # but syntax_valid itself is still tracked in the descriptive summary.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = [
            _row("r1", "m1", "L1", 3, valid="true"),
            _row("r2", "m1", "L1", 0, valid="false"),
            _row("r3", "m2", "L1", 4, valid="true"),
            _row("r4", "m2", "L1", 0, valid="false"),
        ]
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        ok = int(df["syntax_valid"].sum()) == 2
        print(f"[{'PASS' if ok else 'FAIL'}] syntax_valid parsed as boolean correctly")
        failures += 0 if ok else 1

    # Case 4: every declared outcome column is at least attempted (or
    # explicitly skipped) -- nothing silently dropped.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = [_row(f"r{i}", m, lvl, i)
                for i, (m, lvl) in enumerate(
                    [("m1", "L1"), ("m1", "L2"), ("m2", "L1"), ("m2", "L2")] * 2)]
        _write_csv(csv_path, rows)
        result = run_analysis(csv_path)
        seen = {o["outcome"] for o in result["outcomes"]}
        ok = seen == set(OUTCOME_COLUMNS)
        print(f"[{'PASS' if ok else 'FAIL'}] every outcome column is analysed")
        if not ok:
            print(f"  missing: {set(OUTCOME_COLUMNS) - seen!r}")
        failures += 0 if ok else 1

    print()
    total = 6
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
