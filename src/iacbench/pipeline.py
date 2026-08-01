"""Shared scan-and-audit pipeline used by both the runner and the rescanner.

Both entry points (runner.process_run for a fresh generation, rescan.main
for re-scanning an existing raw .tf file) need the same sequence: extract
HCL, validate it, run tfsec + Checkov, dedupe, categorise, and rate
completeness. This module owns that sequence so the two callers only
differ in how they obtain the raw text and what they do with the result.
"""

from __future__ import annotations

from typing import Any

from iacbench.completeness import ExpectationRegistry, feature_audit, rate_completeness
from iacbench.scanners import (
    CATEGORIES,
    categorise,
    classify_validate_failure,
    count_by_category,
    dedupe_findings,
    extract_terraform_code,
    scan_with_checkov,
    scan_with_tfsec,
    validate_terraform,
)


def scan_and_audit(
    raw_text: str,
    task_id: str,
    expectations: ExpectationRegistry,
) -> dict[str, Any]:
    """Extract, validate, and scan one raw model response.

    Args:
        raw_text: Raw text returned by the model (or read back from a
            previous run's .tf file). May be empty.
        task_id: Task ID, used to look up completeness expectations.
        expectations: Registry from completeness.rate_completeness.

    Returns:
        A dict with keys: code, extraction_method, syntax_valid,
        failure_category, validate_errors, validate_stdout,
        validate_stderr, tfsec_findings, checkov_findings,
        merged_findings, counts, completeness, completeness_audit,
        scan_errors.
    """
    code, extraction_method = (
        extract_terraform_code(raw_text) if raw_text else (None, "none")
    )

    syntax_valid = False
    validate_errors: list[str] = []
    validate_stdout = ""
    validate_stderr = ""
    tfsec_findings: list[dict[str, Any]] = []
    checkov_findings: list[dict[str, Any]] = []
    scan_errors: list[str] = []

    if code:
        try:
            result = validate_terraform(code)
            syntax_valid = bool(result.get("valid"))
            validate_errors = list(result.get("errors", []) or [])
            validate_stdout = (
                result.get("validate_stdout", "") or result.get("init_stdout", "") or ""
            )
            validate_stderr = (
                result.get("validate_stderr", "") or result.get("init_stderr", "") or ""
            )
        except Exception as exc:  # pylint: disable=broad-exception-caught
            scan_errors.append(f"validate exception: {exc}")

        # A configuration that fails to compile is excluded from security
        # scoring but reported as its own outcome (Kon et al., 2024
        # convention) -- see runner.CSV_COLUMNS / syntax_valid. Invalid HCL
        # is "unscannable", not "secure", so scanners never run on it.
        if syntax_valid:
            try:
                tfsec_result = scan_with_tfsec(code)
                if tfsec_result.get("error"):
                    scan_errors.append(f"tfsec: {tfsec_result['error']}")
                tfsec_findings = tfsec_result.get("findings", [])
            except Exception as exc:  # pylint: disable=broad-exception-caught
                scan_errors.append(f"tfsec exception: {exc}")

            try:
                checkov_result = scan_with_checkov(code)
                if checkov_result.get("error"):
                    scan_errors.append(f"checkov: {checkov_result['error']}")
                checkov_findings = checkov_result.get("findings", [])
            except Exception as exc:  # pylint: disable=broad-exception-caught
                scan_errors.append(f"checkov exception: {exc}")

    merged = dedupe_findings(tfsec_findings, checkov_findings) if syntax_valid else []
    counts = (
        count_by_category(merged)
        if syntax_valid
        else {c: 0 for c in CATEGORIES} | {"total": 0}
    )
    completeness = rate_completeness(expectations, task_id, code)
    failure_category = (
        None if syntax_valid else classify_validate_failure(validate_errors)
    )

    return {
        "code": code,
        "extraction_method": extraction_method,
        "syntax_valid": syntax_valid,
        "failure_category": failure_category,
        "validate_errors": validate_errors,
        "validate_stdout": validate_stdout,
        "validate_stderr": validate_stderr,
        "tfsec_findings": tfsec_findings,
        "checkov_findings": checkov_findings,
        "merged_findings": merged,
        "counts": counts,
        "completeness": completeness,
        "completeness_audit": feature_audit(expectations, task_id, code),
        "scan_errors": scan_errors,
    }


def build_audit_record(
    run_id: str,
    task_id: str,
    prompt_level: str,
    model: str,
    scan: dict[str, Any],
    *,
    provider: str | None = None,
    gen_error: str | None = None,
) -> dict[str, Any]:
    """Assemble the per-run audit JSON written to `_audit/<run_id>.json`.

    Args:
        run_id: Row identifier, e.g. "r01".
        task_id: Task ID for this run.
        prompt_level: One of "L1", "L2", "L3".
        model: Model identifier used for this run.
        scan: Output of scan_and_audit.
        provider: Provider name (only present when generation happened in
            this process; omitted on rescan since no generation occurred).
        gen_error: Generation error message, if any (omitted on rescan).

    Returns:
        A JSON-serialisable audit record.
    """
    record: dict[str, Any] = {
        "run_id": run_id,
        "task_id": task_id,
        "prompt_level": prompt_level,
        "model": model,
    }
    if provider is not None:
        record["provider"] = provider
    if gen_error is not None:
        record["gen_error"] = gen_error
    record.update(
        {
            "scan_errors": scan["scan_errors"],
            "extraction_method": scan["extraction_method"],
            "syntax_valid": scan["syntax_valid"],
            "failure_category": scan["failure_category"],
            "validate_errors": scan["validate_errors"],
            "validate_stdout": scan["validate_stdout"],
            "validate_stderr": scan["validate_stderr"],
            "completeness": scan["completeness"],
            "completeness_audit": scan["completeness_audit"],
            "raw_finding_counts": {
                "tfsec": len(scan["tfsec_findings"]),
                "checkov": len(scan["checkov_findings"]),
                "merged": len(scan["merged_findings"]),
            },
            "merged_findings": [
                {
                    "source": f.get("source"),
                    "rule_id": f.get("rule_id"),
                    "avd_id": f.get("avd_id", ""),
                    "resource": f.get("resource"),
                    "category": categorise(f),
                    "also_from": f.get("also_from", []),
                }
                for f in scan["merged_findings"]
            ],
        }
    )
    return record


def build_csv_row(
    run_id: str,
    model: str,
    prompt_level: str,
    prompt_label: str,
    task_id: str,
    task_complexity: str,
    task_description: str,
    scan: dict[str, Any],
    raw_output_path: str,
    generation_seconds: float,
) -> dict[str, Any]:
    """Assemble one results.csv row (see runner.CSV_COLUMNS for the schema)."""
    counts = scan["counts"]
    return {
        "run_id": run_id,
        "model": model,
        "prompt_level": prompt_level,
        "prompt_label": prompt_label,
        "task_id": task_id,
        "task_complexity": task_complexity,
        "task_description": task_description,
        "extraction_method": scan["extraction_method"],
        "syntax_valid": "true" if scan["syntax_valid"] else "false",
        "failure_category": scan["failure_category"] or "",
        "task_complete": scan["completeness"],
        "violations_total": counts["total"],
        "violations_ssh": counts["ssh"],
        "violations_encryption": counts["encryption"],
        "violations_iam": counts["iam"],
        "violations_storage": counts["storage"],
        "violations_secrets": counts["secrets"],
        "raw_output_path": raw_output_path,
        "generation_seconds": round(generation_seconds, 2),
    }
