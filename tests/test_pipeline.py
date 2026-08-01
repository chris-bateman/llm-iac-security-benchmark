"""Regression tests for pipeline.py (shared scan-and-audit pipeline).

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_pipeline.py

Exits 0 on success, 1 on any failure. Scanner-dependent cases (those that
need a real `terraform`/tfsec/checkov on PATH) are skipped rather than
failed when the tool isn't available, matching how test_extract.py and
test_analysis.py avoid depending on that tooling.
"""

from __future__ import annotations

import shutil
import sys

from iacbench.pipeline import build_audit_record, build_csv_row, scan_and_audit
from iacbench.runner import (
    CSV_COLUMNS,
    HARNESS_FAILURE_CATEGORY,
    _degraded_csv_row,
)
from iacbench.scanners import VALIDATE_FAILURE_CATEGORIES

HCL_WITH_FINDINGS = """
resource "aws_s3_bucket" "assets" {
  bucket = "my-assets-bucket"
}
"""


def main() -> int:
    failures = 0
    total = 0

    # Case 1: empty raw text short-circuits to an all-zero, unscanned result.
    total += 1
    scan = scan_and_audit("", "T01", {})
    ok = (
        scan["code"] is None
        and scan["syntax_valid"] is False
        and scan["counts"]
        == {
            "ssh": 0,
            "encryption": 0,
            "iam": 0,
            "storage": 0,
            "secrets": 0,
            "total": 0,
        }
        and scan["completeness"] == 0
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] empty raw text yields an unscanned zero result"
    )
    if not ok:
        print(f"  got: {scan!r}")
    failures += 0 if ok else 1

    # Case 2: prose with no HCL keywords also yields an unscanned result,
    # distinct from case 1 only in how "no code" was reached.
    total += 1
    scan = scan_and_audit("I can't help with that.", "T01", {})
    ok = scan["code"] is None and scan["syntax_valid"] is False
    print(
        f"[{'PASS' if ok else 'FAIL'}] unparseable prose yields no code, not an exception"
    )
    failures += 0 if ok else 1

    # Case 3: build_audit_record includes provider/gen_error only when passed.
    total += 1
    scan = scan_and_audit("", "T01", {})
    record_no_provider = build_audit_record("r01", "T01", "L1", "m1", scan)
    record_with_provider = build_audit_record(
        "r01", "T01", "L1", "m1", scan, provider="ollama", gen_error="boom"
    )
    ok = (
        "provider" not in record_no_provider
        and "gen_error" not in record_no_provider
        and record_with_provider["provider"] == "ollama"
        and record_with_provider["gen_error"] == "boom"
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] build_audit_record omits provider/gen_error unless given"
    )
    if not ok:
        print(
            f"  no_provider={record_no_provider!r}\n  with_provider={record_with_provider!r}"
        )
    failures += 0 if ok else 1

    # Case 4: build_csv_row shape matches runner.CSV_COLUMNS exactly.
    total += 1
    row = build_csv_row(
        "r01",
        "m1",
        "L1",
        "minimal",
        "T01",
        "simple",
        "desc",
        scan,
        "raw/r01.tf",
        1.234,
    )
    ok = set(row.keys()) == set(CSV_COLUMNS) and row["generation_seconds"] == 1.23
    print(f"[{'PASS' if ok else 'FAIL'}] build_csv_row matches the CSV_COLUMNS schema")
    if not ok:
        print(f"  got keys: {sorted(row.keys())!r}")
    failures += 0 if ok else 1

    # Case 5: a syntax-valid resource with real findings, only if terraform
    # and checkov are on PATH (tfsec is optional; checkov alone is enough
    # to exercise the merged/counts path end-to-end).
    total += 1
    if shutil.which("terraform") and shutil.which("checkov"):
        scan = scan_and_audit(HCL_WITH_FINDINGS, "T01", {})
        ok = scan["syntax_valid"] is True and scan["counts"]["total"] > 0
        print(
            f"[{'PASS' if ok else 'FAIL'}] valid HCL with real findings scans end-to-end"
        )
        if not ok:
            print(f"  got: {scan!r}")
        failures += 0 if ok else 1
    else:
        print("[SKIP] valid HCL with real findings (terraform/checkov not on PATH)")
        total -= 1

    # A degraded row (written when a run raises inside the harness) must
    # populate every CSV_COLUMNS key. csv.DictWriter silently writes ""
    # for absent keys, so a missing column is invisible in the output --
    # it has to be asserted on the dict itself.
    total += 1
    degraded = _degraded_csv_row(
        "r01",
        "some/model",
        {
            "prompt_level": "L1",
            "prompt_label": "Baseline",
            "task_id": "T01",
            "task_complexity": "simple",
            "task_name": "an S3 bucket",
        },
    )
    ok = set(degraded) == set(CSV_COLUMNS)
    print(
        f"[{'PASS' if ok else 'FAIL'}] degraded CSV row populates every CSV_COLUMNS key"
    )
    if not ok:
        print(f"  missing: {sorted(set(CSV_COLUMNS) - set(degraded))}")
        print(f"  unexpected: {sorted(set(degraded) - set(CSV_COLUMNS))}")
    failures += 0 if ok else 1

    # A harness crash means the generated code was never assessed, so it
    # must not be filed under a category that describes a defect in that
    # code -- otherwise it inflates the model's apparent failure rate.
    total += 1
    ok = (
        degraded["failure_category"] == HARNESS_FAILURE_CATEGORY
        and degraded["failure_category"] not in VALIDATE_FAILURE_CATEGORIES
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] degraded row's failure_category is "
        "distinct from the generated-code taxonomy"
    )
    if not ok:
        print(f"  got: {degraded['failure_category']!r}")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
