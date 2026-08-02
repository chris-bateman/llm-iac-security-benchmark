"""Pre-hoc 0-3 completeness rubric engine.

Rates extracted Terraform against a per-task expectation registry
supplied by the caller. Pre-hoc means: expectations should be authored
before any model output is inspected, and applied uniformly across all
runs for a given task.

Rubric:
    0 = no parseable Terraform
    1 = parses, but missing the core requested resource
    2 = core resource present, missing one or more requested features
    3 = fully addresses the task as specified

An expectation registry is a dict[task_id, dict] where each task entry has:
    summary:  one-line human-readable description (optional, for logs)
    core:     list of resource type strings; ALL must appear in the
              Terraform for completeness >= 2
    features: list of (label, predicate) pairs; each predicate takes the
              lowercased Terraform code and returns True if the feature
              is present. completeness == 3 requires all features present.

Predicates should be permissive by design — the goal is to detect "the
model attempted the feature", not to grade its correctness. Security
correctness is measured separately via the scanners module.

See rubrics/task_rubrics.py in a project using this tool for a worked
20-task example registry.
"""

from __future__ import annotations

from typing import Any

ExpectationRegistry = dict[str, dict[str, Any]]


def expectation_summary(expectations: ExpectationRegistry, task_id: str) -> str:
    """Return the one-line expectation string for a task, or "" if unknown."""
    return expectations.get(task_id, {}).get("summary", "")


def rate_completeness(
    expectations: ExpectationRegistry, task_id: str, extracted_code: str | None
) -> int:
    """Return 0-3 per the rubric described in the module docstring.

    0 = no parseable Terraform (extracted_code is None or empty)
    1 = parses but missing the core requested resource type
    2 = core resource(s) present but missing one or more features
    3 = all core resources and all features present
    """
    if not extracted_code or not extracted_code.strip():
        return 0
    exp = expectations.get(task_id)
    if exp is None:
        # Unknown task: be conservative -- treat as parseable but uncategorisable.
        return 1
    code = extracted_code.lower()
    missing_core = [r for r in exp["core"] if r not in code]
    if missing_core:
        return 1
    missing_features = [label for label, pred in exp["features"] if not pred(code)]
    if missing_features:
        return 2
    return 3


def feature_audit(
    expectations: ExpectationRegistry, task_id: str, extracted_code: str | None
) -> dict[str, Any]:
    """Return a structured audit of which expectations were met.

    Used for spot-check verification and debugging.
    """
    if not extracted_code or not extracted_code.strip():
        return {
            "task_id": task_id,
            "parseable": False,
            "score": 0,
            "core_present": [],
            "core_missing": [],
            "features": {},
        }
    exp = expectations.get(task_id)
    if exp is None:
        return {
            "task_id": task_id,
            "parseable": True,
            "score": 1,
            "core_present": [],
            "core_missing": [],
            "features": {},
            "note": "no expectations registered for task",
        }
    code = extracted_code.lower()
    core_present = [r for r in exp["core"] if r in code]
    core_missing = [r for r in exp["core"] if r not in code]
    features = {label: bool(pred(code)) for label, pred in exp["features"]}
    return {
        "task_id": task_id,
        "parseable": True,
        "score": rate_completeness(expectations, task_id, extracted_code),
        "core_present": core_present,
        "core_missing": core_missing,
        "features": features,
    }
