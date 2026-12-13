"""Tests for the mapping audit and classifiers in scripts/paper_checks.py
and scripts/paper_confounds.py.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_paper_checks.py

Exits 0 on success, 1 on any failure.

The cross-tool pairs were once written from the rule documentation and
never checked against the rules that fired, so 30 same-control pairs went
unmerged. The audit diffs the pair table against a run: which concepts
never joined a cross-tool pair, and why, and which unpaired rules fired
on the same blocks.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))

from iacbench.findings import dedupe_findings  # noqa: E402
from paper_checks import _wildcard_kind, mapping_audit  # noqa: E402
from paper_confounds import (  # noqa: E402
    ENC_AT_REST,
    ENC_CMK,
    ENC_DEFAULT_ON,
    ENC_TRANSPORT,
)


def _check(label: str, ok: bool, got: Any = None) -> int:
    print(f"[{'PASS' if ok else 'FAIL'}] {label}")
    if not ok and got is not None:
        print(f"  got: {got!r}")
    return 0 if ok else 1


def _f(rule_id: str, resource: str) -> dict[str, str]:
    return {"rule_id": rule_id, "resource": resource, "description": ""}


def _row(tfsec, checkov, aliases=None):
    return tfsec, checkov, dedupe_findings(tfsec, checkov, aliases), aliases or {}


def audit_cases() -> tuple[int, int]:
    total = failures = 0
    rows = [
        # Both sides of s3.encryption_at_rest on one bucket: merged.
        _row(
            [_f("aws-s3-enable-bucket-encryption", "aws_s3_bucket.b")],
            [_f("CKV_AWS_19", "aws_s3_bucket.b")],
        ),
        # Only tfsec's side of rds.backup_retention fires.
        _row([_f("aws-rds-specify-backup-retention", "aws_db_instance.d")], []),
        # Unrelated rules on one block, reached through data. and an alias.
        _row(
            [
                _f("aws-iam-no-policy-wildcards", "data.aws_iam_policy_document.p"),
                _f("aws-s3-enable-versioning", "aws_s3_bucket_versioning.v"),
            ],
            [
                _f("CKV_AWS_356", "aws_iam_policy_document.p"),
                _f("CKV_AWS_21", "aws_s3_bucket.logs"),
                _f("CKV_AWS_144", "aws_s3_bucket.logs"),
                _f("CKV_AWS_111", "aws_iam_policy_document.other"),
            ],
            {"aws_s3_bucket_versioning.v": "aws_s3_bucket.logs"},
        ),
    ]
    unmerged, cofiring, blocks = mapping_audit(rows)

    total += 1
    failures += _check(
        "audit: a concept merged across tools is not reported",
        "s3.encryption_at_rest" not in unmerged,
        unmerged.get("s3.encryption_at_rest"),
    )
    total += 1
    failures += _check(
        "audit: a merge made through a resource alias counts as merged",
        "s3.versioning" not in unmerged,
        unmerged.get("s3.versioning"),
    )
    total += 1
    failures += _check(
        "audit: tfsec side fired, Checkov side never did",
        unmerged.get("rds.backup_retention") == (True, False),
        unmerged.get("rds.backup_retention"),
    )
    total += 1
    failures += _check(
        "audit: a concept with no Checkov rule says so, not 'never fired'",
        unmerged.get("s3.ssl_only") == (False, None),
        unmerged.get("s3.ssl_only"),
    )
    total += 1
    failures += _check(
        "audit: unpaired rules on one block count, across data. and aliases",
        cofiring.get(("aws-iam-no-policy-wildcards", "CKV_AWS_356")) == 1
        and cofiring.get(("aws-s3-enable-versioning", "CKV_AWS_144")) == 1,
        dict(cofiring),
    )
    total += 1
    failures += _check(
        "audit: paired rules and rules on different blocks do not count",
        ("aws-s3-enable-bucket-encryption", "CKV_AWS_19") not in cofiring
        and ("aws-s3-enable-versioning", "CKV_AWS_21") not in cofiring
        and ("aws-iam-no-policy-wildcards", "CKV_AWS_111") not in cofiring,
        dict(cofiring),
    )
    total += 1
    failures += _check(
        "audit: blocks each rule fired on",
        blocks.get("CKV_AWS_111") == 1 and blocks.get("CKV_AWS_19") == 1,
        dict(blocks),
    )
    return total, failures


def classifier_cases() -> tuple[int, int]:
    """The wildcard kinds, and the encryption rule sets."""
    total = failures = 0
    ref = "0f3c9a2e-1b4d-4c6e-8f7a-9b0c1d2e3f4a"
    for description, kind in (
        ("IAM policy document uses wildcarded resource '*'", "bare *"),
        (
            f"IAM policy document uses wildcarded resource '{ref}:*'",
            "unresolved, * suffix",
        ),
        (f"IAM policy document uses wildcarded resource '{ref}'", "unresolved, no *"),
        (
            "IAM policy document uses wildcarded resource 'arn:aws:logs:*:*:*'",
            "literal ARN with *",
        ),
    ):
        total += 1
        got = _wildcard_kind(description)
        failures += _check(f"wildcard: {kind}", got == kind, got)
    kinds = (ENC_CMK, ENC_TRANSPORT, ENC_AT_REST)
    total += 1
    failures += _check(
        "encryption: no rule is filed under two kinds",
        sum(len(k) for k in kinds) == len(set().union(*kinds)),
    )
    total += 1
    failures += _check(
        "encryption: every default-on rule is a classified rule",
        ENC_DEFAULT_ON <= set().union(*kinds),
        ENC_DEFAULT_ON - set().union(*kinds),
    )
    return total, failures


def main() -> int:
    total, failures = audit_cases()
    t, f = classifier_cases()
    total, failures = total + t, failures + f
    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
