"""Regression tests for load_rows prompt-level handling.

Levels are read from the tasks CSV rather than hardcoded, so a task set
carrying a fourth level (the L4 length-matched control) survives a
--tasks-filtered run instead of being silently dropped.
"""

import csv
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from iacbench.runner import load_rows  # noqa: E402

FIELDS = [
    "task_id",
    "task_name",
    "task_complexity",
    "cloud_provider",
    "primary_resources",
    "prompt_level",
    "prompt_label",
    "prompt_template",
]


def _write_csv(path: Path, levels: tuple[str, ...], tasks: tuple[str, ...]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        w.writeheader()
        for tid in tasks:
            for lvl in levels:
                w.writerow(
                    {
                        "task_id": tid,
                        "task_name": f"{tid} name",
                        "task_complexity": "simple",
                        "cloud_provider": "AWS",
                        "primary_resources": "aws_s3_bucket",
                        "prompt_level": lvl,
                        "prompt_label": f"{lvl} label",
                        "prompt_template": f"{tid} {lvl} prompt text",
                    }
                )


def test_filtered_run_keeps_four_levels() -> None:
    """A --tasks-filtered run must return every level present, not just L1-L3."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "tasks.csv"
        _write_csv(path, ("L1", "L2", "L3", "L4"), ("T01", "T02"))

        rows = load_rows(path, ("T01",))

        levels = [r["prompt_level"] for r in rows]
        assert levels == ["L1", "L2", "L3", "L4"], levels
        assert all(r["task_id"] == "T01" for r in rows)
    print("ok: filtered run keeps all four levels")


def test_levels_follow_csv_order() -> None:
    """Level order comes from the CSV, not an alphabetical or hardcoded list."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "tasks.csv"
        _write_csv(path, ("L3", "L1", "L4", "L2"), ("T01",))

        rows = load_rows(path, ("T01",))

        assert [r["prompt_level"] for r in rows] == ["L3", "L1", "L4", "L2"]
    print("ok: level order follows first appearance in the CSV")


def test_unfiltered_run_returns_csv_unchanged() -> None:
    """Without --tasks the CSV passes through untouched."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "tasks.csv"
        _write_csv(path, ("L1", "L2", "L3", "L4"), ("T01", "T02"))

        rows = load_rows(path, None)

        assert len(rows) == 8
    print("ok: unfiltered run returns every row")


def test_missing_level_for_selected_task_fails_loudly() -> None:
    """A task missing one level is an error, not a silently shorter run."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "tasks.csv"
        _write_csv(path, ("L1", "L2"), ("T01",))
        with path.open("a", newline="", encoding="utf-8") as f:
            csv.DictWriter(f, fieldnames=FIELDS).writerow(
                {
                    "task_id": "T02",
                    "task_name": "T02 name",
                    "task_complexity": "simple",
                    "cloud_provider": "AWS",
                    "primary_resources": "aws_s3_bucket",
                    "prompt_level": "L4",
                    "prompt_label": "L4 label",
                    "prompt_template": "T02 L4 prompt text",
                }
            )

        # T01 has no L4 row, but L4 is present in the CSV, so this must raise.
        try:
            load_rows(path, ("T01",))
        except SystemExit as exc:
            assert "T01/L4" in str(exc), exc
        else:
            raise AssertionError("expected SystemExit for the missing T01/L4 row")
    print("ok: a missing level for a selected task fails loudly")


if __name__ == "__main__":
    test_filtered_run_keeps_four_levels()
    test_levels_follow_csv_order()
    test_unfiltered_run_returns_csv_unchanged()
    test_missing_level_for_selected_task_fails_loudly()
    print("\nall load_rows tests passed")
