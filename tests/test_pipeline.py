"""Regression tests for pipeline.py (shared scan-and-audit pipeline).

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_pipeline.py

Exits 0 on success, 1 on any failure. Scanner-dependent cases (those that
need a real `terraform`/tfsec/checkov on PATH) are skipped rather than
failed when the tool isn't available, matching how test_extract.py and
test_analysis.py avoid depending on that tooling.
"""

from __future__ import annotations

import json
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

    # Case 3b: the audit record retains the full pre-merge, per-tool
    # findings with severity, not just counts (issue #28). Without these,
    # findings cannot be weighted by seriousness at analysis time and a
    # revised dedup mapping cannot be evaluated against collected data.
    # Uses a synthetic scan so the case runs without tfsec/Checkov present.
    total += 1
    synthetic = dict(scan)
    synthetic["tfsec_findings"] = [
        {
            "rule_id": "aws-vpc-no-public-ingress-sgr",
            "avd_id": "AVD-AWS-0107",
            "severity": "CRITICAL",
            "description": "Security group rule allows ingress from public internet.",
            "resource": "aws_security_group.web",
            "location": "main.tf:12",
            "source": "tfsec",
        }
    ]
    synthetic["checkov_findings"] = [
        {
            "rule_id": "CKV_AWS_23",
            "severity": "LOW",
            "description": "Ensure every security group rule has a description",
            "resource": "aws_security_group.web",
            "location": "main.tf",
            "source": "checkov",
        }
    ]
    synthetic["merged_findings"] = [
        dict(synthetic["tfsec_findings"][0], also_from=[{"source": "checkov"}])
    ]
    record = build_audit_record("r01", "T01", "L1", "m1", synthetic)
    tfsec_kept = (record.get("tfsec_findings") or [{}])[0]
    checkov_kept = (record.get("checkov_findings") or [{}])[0]
    ok = (
        record["raw_finding_counts"] == {"tfsec": 1, "checkov": 1, "merged": 1}
        and tfsec_kept.get("severity") == "CRITICAL"
        and tfsec_kept.get("rule_id") == "aws-vpc-no-public-ingress-sgr"
        and tfsec_kept.get("avd_id") == "AVD-AWS-0107"
        and tfsec_kept.get("location") == "main.tf:12"
        and tfsec_kept.get("description")
        and checkov_kept.get("severity") == "LOW"
        and checkov_kept.get("rule_id") == "CKV_AWS_23"
        and record["merged_findings"][0].get("severity") == "CRITICAL"
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] audit record retains per-tool findings "
        "with severity, not just counts"
    )
    if not ok:
        print(f"  tfsec={tfsec_kept!r}\n  checkov={checkov_kept!r}")
    failures += 0 if ok else 1

    # Case 3c: the retained findings are JSON-serialisable, since they are
    # written straight to _audit/<run_id>.json.
    total += 1
    try:
        json.dumps(record)
        ok = True
    except (TypeError, ValueError) as exc:
        ok = False
        print(f"  json.dumps failed: {exc}")
    print(f"[{'PASS' if ok else 'FAIL'}] the audit record is JSON-serialisable")
    failures += 0 if ok else 1

    # Case 3d: a finding missing severity records UNKNOWN rather than
    # dropping the key -- analysis code can then assume it is always
    # present. Both scanners already default it, so this guards the
    # audit layer against a future finding shape that doesn't.
    total += 1
    sparse = dict(scan)
    sparse["tfsec_findings"] = [{"rule_id": "x", "source": "tfsec"}]
    sparse["checkov_findings"] = []
    sparse["merged_findings"] = []
    sparse_record = build_audit_record("r01", "T01", "L1", "m1", sparse)
    sparse_kept = (sparse_record.get("tfsec_findings") or [{}])[0]
    ok = sparse_kept.get("severity") == "UNKNOWN"
    print(f"[{'PASS' if ok else 'FAIL'}] a finding with no severity records UNKNOWN")
    if not ok:
        print(f"  got: {sparse_kept!r}")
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
