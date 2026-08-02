"""Drift tests tying the ASH510 rubric registry to the task definitions.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_rubric_drift.py

Exits 0 on success, 1 on any failure.

`rubrics/task_rubrics.py` duplicates data that already exists in
`docs/prompts/tasks_and_prompts.csv`: every task's `core` list is a copy
of that task's `primary_resources` column. The duplication is deliberate
-- deriving `core` at runtime would mean the grading standard silently
changes whenever the CSV is edited, losing the pre-hoc guarantee that
expectations were authored before any model output was inspected. These
tests keep the copy honest instead, failing loudly on drift.

The `features` half is not derivable from any other artefact and is
deliberately not checked here: those predicates encode what each prompt
asked for, which only the rubric records.
"""

from __future__ import annotations

import csv
import sys
from pathlib import Path

from iacbench.runner import load_expectations

REPO_ROOT = Path(__file__).resolve().parent.parent
TASKS_CSV = REPO_ROOT / "docs" / "prompts" / "tasks_and_prompts.csv"
RUBRICS_MODULE = REPO_ROOT / "rubrics" / "task_rubrics.py"


def load_primary_resources() -> tuple[dict[str, list[str]], list[str]]:
    """Map task_id -> primary_resources, split into a list of resource types.

    The CSV has one row per (task, prompt level), so each task_id appears
    several times with the same primary_resources value. A task whose rows
    disagree is itself drift, so those task ids are returned alongside the
    mapping rather than silently taking the last row.
    """
    resources: dict[str, list[str]] = {}
    inconsistent: list[str] = []
    with TASKS_CSV.open(newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            task_id = row["task_id"].strip()
            parsed = [part.strip() for part in row["primary_resources"].split(",")]
            parsed = [part for part in parsed if part]
            existing = resources.setdefault(task_id, parsed)
            if existing != parsed and task_id not in inconsistent:
                inconsistent.append(task_id)
    return resources, sorted(inconsistent)


def main() -> int:
    failures = 0
    total = 0

    expectations = load_expectations(str(RUBRICS_MODULE))
    primary_resources, inconsistent = load_primary_resources()

    # Case 0: a task's prompt-level rows must agree on primary_resources,
    # otherwise there is no single value for the rubric to match against.
    total += 1
    ok = not inconsistent
    print(
        f"[{'PASS' if ok else 'FAIL'}] each task's prompt-level rows agree "
        "on primary_resources"
    )
    if not ok:
        print(f"  task ids with conflicting rows: {inconsistent}")
    failures += 0 if ok else 1

    # Case 1: every task in the CSV has a rubric entry. A task present in
    # the CSV but missing from TASK_EXPECTATIONS is silently rated 1 by
    # completeness.py -- never 2 or 3 -- which reads as flat completeness
    # scores rather than as an error.
    total += 1
    missing = sorted(set(primary_resources) - set(expectations))
    ok = not missing
    print(
        f"[{'PASS' if ok else 'FAIL'}] every task_id in the tasks CSV has a "
        "TASK_EXPECTATIONS entry"
    )
    if not ok:
        print(f"  missing from the rubric: {missing}")
    failures += 0 if ok else 1

    # Case 2: no rubric entry refers to a task the CSV doesn't define.
    total += 1
    extra = sorted(set(expectations) - set(primary_resources))
    ok = not extra
    print(
        f"[{'PASS' if ok else 'FAIL'}] every TASK_EXPECTATIONS entry "
        "corresponds to a task in the tasks CSV"
    )
    if not ok:
        print(f"  not defined in the CSV: {extra}")
    failures += 0 if ok else 1

    # Case 3: the duplicated data itself -- core must equal
    # primary_resources for every task defined in both.
    total += 1
    drifted = []
    for task_id in sorted(set(expectations) & set(primary_resources)):
        core = list(expectations[task_id].get("core", []))
        expected = primary_resources[task_id]
        if core != expected:
            drifted.append((task_id, core, expected))
    ok = not drifted
    print(
        f"[{'PASS' if ok else 'FAIL'}] rubric core lists match "
        "primary_resources for all "
        f"{len(set(expectations) & set(primary_resources))} shared tasks"
    )
    if not ok:
        for task_id, core, expected in drifted:
            print(f"  {task_id}: core={core!r} primary_resources={expected!r}")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
