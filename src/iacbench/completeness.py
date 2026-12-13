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
    core:     list of resource type strings; ALL must be declared (as
              `resource "<type>" "<name>"` outside comments) for
              completeness >= 2. An entry "a|b" is satisfied by
              declaring either type, and the AWS provider's documented
              aws_alb* aliases satisfy the matching aws_lb* entries.
    features: list of (label, predicate) pairs; each predicate takes the
              lowercased Terraform code and returns True if the feature
              is present. completeness == 3 requires all features present.

Predicates should be permissive by design: the goal is to detect "the
model attempted the feature", not to grade its correctness. Security
correctness is measured separately via the scanners module.

See rubrics/task_rubrics.py in a project using this tool for a worked
20-task example registry.
"""

from __future__ import annotations

import re
from typing import Any

ExpectationRegistry = dict[str, dict[str, Any]]

# The AWS provider documents these as identical resources under two
# names ("aws_alb is known as aws_lb. The functionality is identical."),
# so a declaration under either name satisfies a core entry naming the
# other. https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lb
_RESOURCE_ALIASES: dict[str, tuple[str, ...]] = {
    "aws_lb": ("aws_alb",),
    "aws_lb_listener": ("aws_alb_listener",),
    "aws_lb_listener_rule": ("aws_alb_listener_rule",),
    "aws_lb_listener_certificate": ("aws_alb_listener_certificate",),
    "aws_lb_target_group": ("aws_alb_target_group",),
    "aws_lb_target_group_attachment": ("aws_alb_target_group_attachment",),
}

# One alternation: a double-quoted string (kept, so a "#" or "//" inside
# a string is not mistaken for a comment), or a comment (dropped).
_COMMENT_OR_STRING = re.compile(
    r'"(?:\\.|[^"\\])*"|/\*.*?\*/|(?:#|//)[^\n]*', re.DOTALL
)


def strip_hcl_comments(code: str) -> str:
    """Return *code* with HCL comments (#, //, /* */) removed.

    Double-quoted strings are left intact. Heredoc bodies are not
    special-cased, so a shell comment inside a user_data heredoc is
    removed too -- harmless for rubric matching.
    """
    return _COMMENT_OR_STRING.sub(
        lambda m: m.group(0) if m.group(0).startswith('"') else "", code
    )


def _declared_types(code: str) -> set[str]:
    """Resource types declared in *code* (lowercased, comments stripped)."""
    return set(re.findall(r'\bresource\s+"([a-z0-9_]+)"\s+"', code))


def _core_satisfied(entry: str, declared: set[str]) -> bool:
    """True if any alternative of a core *entry* ("a|b") is declared."""
    for alt in entry.split("|"):
        alt = alt.strip()
        if alt in declared or any(
            a in declared for a in _RESOURCE_ALIASES.get(alt, ())
        ):
            return True
    return False


def _core_split(exp: dict[str, Any], lowered_code: str) -> tuple[list[str], list[str]]:
    """Return (present, missing) core entries for already-lowercased code."""
    declared = _declared_types(strip_hcl_comments(lowered_code))
    present = [r for r in exp["core"] if _core_satisfied(r, declared)]
    missing = [r for r in exp["core"] if r not in present]
    return present, missing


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
    _, missing_core = _core_split(exp, code)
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
    core_present, core_missing = _core_split(exp, code)
    features = {label: bool(pred(code)) for label, pred in exp["features"]}
    return {
        "task_id": task_id,
        "parseable": True,
        "score": rate_completeness(expectations, task_id, extracted_code),
        "core_present": core_present,
        "core_missing": core_missing,
        "features": features,
    }
