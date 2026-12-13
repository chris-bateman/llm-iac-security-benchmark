"""Drift tests tying a rubric registry to its tasks CSV.

Runs on its own, without pytest:

    .venv/bin/python tests/test_rubric_drift.py

Exits 0 on success, 1 on any failure.

A rubric's `core` list for each task is a copy of that task's
`primary_resources` column in the tasks CSV. The copy is kept so that
editing the CSV does not change the grading standard, which was fixed
before any model output was inspected. These tests fail when the two
drift apart.

Two pairs are checked. The example pair is committed, so it runs
everywhere including CI. The research pair is the 20-task registry; the
check is skipped if either file is absent, as in a trimmed copy of the
tool.

The `features` predicates are not checked: only the rubric records what
each prompt asked for.
"""

from __future__ import annotations

import csv
import sys
from pathlib import Path

from iacbench.runner import load_expectations

REPO_ROOT = Path(__file__).resolve().parent.parent

# (label, tasks CSV, rubric module, required). A missing file of a
# required pair is a failure; otherwise the pair is skipped.
PAIRS = [
    (
        "example",
        REPO_ROOT / "tasks_and_prompts.example.csv",
        REPO_ROOT / "rubrics" / "example_rubrics.py",
        True,
    ),
    (
        "research",
        REPO_ROOT / "tasks_and_prompts.csv",
        REPO_ROOT / "rubrics" / "task_rubrics.py",
        False,
    ),
]


def load_primary_resources(
    tasks_csv: Path,
) -> tuple[dict[str, list[str]], list[str]]:
    """Map task_id -> primary_resources, split into a list of resource types.

    The CSV has one row per (task, prompt level), so each task_id appears
    several times with the same primary_resources value. Task ids whose
    rows disagree are returned alongside the mapping; the first row's
    value is kept in the mapping.
    """
    resources: dict[str, list[str]] = {}
    inconsistent: list[str] = []
    with tasks_csv.open(newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            task_id = row["task_id"].strip()
            parsed = [part.strip() for part in row["primary_resources"].split(",")]
            parsed = [part for part in parsed if part]
            existing = resources.setdefault(task_id, parsed)
            if existing != parsed and task_id not in inconsistent:
                inconsistent.append(task_id)
    return resources, sorted(inconsistent)


def check_pair(label: str, tasks_csv: Path, rubrics_module: Path) -> tuple[int, int]:
    """Run every drift case for one (CSV, rubric) pair.

    Returns (cases run, cases failed).
    """
    total = 0
    failures = 0

    expectations = load_expectations(str(rubrics_module))
    primary_resources, inconsistent = load_primary_resources(tasks_csv)

    # Case 1: a task's prompt-level rows agree on primary_resources.
    total += 1
    ok = not inconsistent
    print(
        f"[{'PASS' if ok else 'FAIL'}] {label}: each task's prompt-level rows "
        "agree on primary_resources"
    )
    if not ok:
        print(f"  task ids with conflicting rows: {inconsistent}")
    failures += 0 if ok else 1

    # Case 2: every task in the CSV has a rubric entry. completeness.py
    # rates a task missing from TASK_EXPECTATIONS as 1.
    total += 1
    missing = sorted(set(primary_resources) - set(expectations))
    ok = not missing
    print(
        f"[{'PASS' if ok else 'FAIL'}] {label}: every task_id in the tasks CSV "
        "has a TASK_EXPECTATIONS entry"
    )
    if not ok:
        print(f"  missing from the rubric: {missing}")
    failures += 0 if ok else 1

    # Case 3: no rubric entry refers to a task the CSV does not define.
    total += 1
    extra = sorted(set(expectations) - set(primary_resources))
    ok = not extra
    print(
        f"[{'PASS' if ok else 'FAIL'}] {label}: every TASK_EXPECTATIONS entry "
        "corresponds to a task in the tasks CSV"
    )
    if not ok:
        print(f"  not defined in the CSV: {extra}")
    failures += 0 if ok else 1

    # Case 4: core equals primary_resources for every task defined in both.
    total += 1
    shared = sorted(set(expectations) & set(primary_resources))
    drifted = [
        (
            task_id,
            list(expectations[task_id].get("core", [])),
            primary_resources[task_id],
        )
        for task_id in shared
        if list(expectations[task_id].get("core", [])) != primary_resources[task_id]
    ]
    ok = not drifted
    print(
        f"[{'PASS' if ok else 'FAIL'}] {label}: rubric core lists match "
        f"primary_resources for all {len(shared)} shared tasks"
    )
    if not ok:
        for task_id, core, expected in drifted:
            print(f"  {task_id}: core={core!r} primary_resources={expected!r}")
    failures += 0 if ok else 1

    return total, failures


def main() -> int:
    failures = 0
    total = 0

    for label, tasks_csv, rubrics_module, required in PAIRS:
        if not tasks_csv.exists() or not rubrics_module.exists():
            if required:
                total += 1
                failures += 1
                print(
                    f"[FAIL] {label}: expected committed files are missing "
                    f"({tasks_csv.name}, {rubrics_module.name})"
                )
            else:
                print(f"[skip] {label}: {tasks_csv.name} not present in this checkout")
            continue
        pair_total, pair_failures = check_pair(label, tasks_csv, rubrics_module)
        total += pair_total
        failures += pair_failures

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
