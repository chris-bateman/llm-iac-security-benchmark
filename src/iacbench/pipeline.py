"""Shared scan-and-audit pipeline used by both the runner and the rescanner.

Both entry points (runner.process_run for a fresh generation, rescan.main
for re-scanning an existing raw .tf file) need the same sequence: extract
HCL, validate it, run tfsec + Checkov, dedupe, categorise, and rate
completeness. This module owns that sequence so the two callers only
differ in how they obtain the raw text and what they do with the result.
"""

from __future__ import annotations

import re
from typing import Any

from iacbench.completeness import ExpectationRegistry, feature_audit, rate_completeness
from iacbench.findings import (
    CATEGORIES,
    categorise,
    count_by_category,
    dedupe_findings,
    resource_aliases,
)
from iacbench.scanners import (
    classify_validate_failure,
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
    code, extraction_method, validate_result = (
        extract_terraform_code(raw_text) if raw_text else (None, "none", None)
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
            # Extraction picks its winning candidate by validating it, so a
            # validated extraction already holds the result for these exact
            # bytes. Reusing it skips a second identical tmpdir + terraform
            # init + validate cycle (~16s/config, issue #53). Nothing about
            # which outputs count as valid changes: this is the same dict
            # the recomputation would have produced. Extraction paths that
            # validated nothing return None and are re-validated here, which
            # is what records the failure detail.
            result = (
                validate_result
                if validate_result is not None
                else validate_terraform(code)
            )
            syntax_valid = bool(result.get("valid"))
            # An unreachable provider registry fails init for valid code and
            # records it as syntax_valid=false with zero violations, which
            # reads as a more secure configuration rather than as an error
            # (issue #54). Surface it as a scan error so the row is flagged
            # rather than silently counted as a result.
            environment_error = result.get("environment_error")
            if environment_error:
                scan_errors.append(f"environment: {environment_error}")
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

    merged, counts = _merge_and_count(
        tfsec_findings, checkov_findings, syntax_valid, resource_aliases(code or "")
    )
    completeness = rate_completeness(expectations, task_id, code)
    n_loc, n_resources = measure_code_size(code)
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
        "n_loc": n_loc,
        "n_resources": n_resources,
        "completeness": completeness,
        "completeness_audit": feature_audit(expectations, task_id, code),
        "scan_errors": scan_errors,
    }


def _merge_and_count(
    tfsec_findings: list[dict[str, Any]],
    checkov_findings: list[dict[str, Any]],
    syntax_valid: bool,
    aliases: dict[str, str],
) -> tuple[list[dict[str, Any]], dict[str, int]]:
    """Deduplicate and count a row's findings; an invalid row scores nothing."""
    if not syntax_valid:
        return [], {c: 0 for c in CATEGORIES} | {"total": 0}
    merged = dedupe_findings(tfsec_findings, checkov_findings, aliases)
    return merged, count_by_category(merged)


# What a scan measured, as opposed to how its findings were merged.
# rescore_stored carries these over from the audit record unchanged.
MEASURED_AUDIT_KEYS = (
    "extraction_method",
    "syntax_valid",
    "failure_category",
    "validate_errors",
    "validate_stdout",
    "validate_stderr",
    "completeness",
    "completeness_audit",
    "n_loc",
    "n_resources",
    "scan_errors",
)


def rescore_stored(raw_text: str, audit: dict[str, Any]) -> dict[str, Any]:
    """Re-merge an audit record's per-tool findings without re-scanning.

    A revised dedup mapping changes only how findings are merged, so it
    can be applied to collected data from the per-tool findings the audit
    record retains: no terraform, no scanner and no network. Everything
    the scan measured is carried over as recorded (MEASURED_AUDIT_KEYS).

    The extracted code is not stored, so resource aliases are read from
    the raw response instead. resource_aliases drops any name the
    response binds to different buckets, so a competing fence can only
    remove an alias, never add a wrong one.

    Returns a dict shaped like scan_and_audit's, with ``code`` None.
    """
    measured = {k: audit[k] for k in MEASURED_AUDIT_KEYS}
    tfsec_findings = list(audit.get("tfsec_findings") or [])
    checkov_findings = list(audit.get("checkov_findings") or [])
    merged, counts = _merge_and_count(
        tfsec_findings,
        checkov_findings,
        bool(measured["syntax_valid"]),
        resource_aliases(raw_text),
    )
    return {
        "code": None,
        **measured,
        "tfsec_findings": tfsec_findings,
        "checkov_findings": checkov_findings,
        "merged_findings": merged,
        "counts": counts,
    }


def measure_code_size(code: str | None) -> tuple[int, int]:
    """Return (non-comment LOC, resource-block count) for extracted HCL.

    Violation counts are not scale-free: a configuration that declares
    more infrastructure has more surface for a scanner to fire on, and
    elaborated prompts produce substantially more code than terse ones.
    Reporting findings as a density rather than a raw count is the
    convention in this literature -- Rahman et al. report security-smell
    density per KLOC, and Tony et al. (2025) run their significance tests
    on weakness density rather than raw counts for exactly this reason.

    Measured on the *extracted* HCL, never on the raw model response,
    which also contains prose and markdown fences and would inflate LOC
    for conversational models.

    Blank lines and whole-line ``#``/``//`` comments are excluded.
    Resources are counted from top-level ``resource "..."`` declarations,
    which is what the scanners attach findings to.
    """
    if not code:
        return 0, 0
    loc = 0
    for line in code.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith(("#", "//")):
            continue
        loc += 1
    resources = len(re.findall(r'^\s*resource\s+"', code, re.MULTILINE))
    return loc, resources


def _audit_finding(finding: dict[str, Any]) -> dict[str, Any]:
    """Reduce one raw scanner finding to its retained audit fields.

    Keeps everything needed to re-categorise, re-weight, or re-dedupe
    offline: the rule identity, the severity the tool assigned, the
    resource and file position it fired on, and its description. The
    category is recomputed here too so a per-tool finding can be read
    without replaying the mapping.

    Note that severity coverage is uneven between the two tools: tfsec
    reports CRITICAL/HIGH/MEDIUM/LOW per finding, while the open-source
    Checkov CLI omits severity entirely (it is a Prisma Cloud feature),
    so Checkov findings record "UNKNOWN". Severity-weighted analysis is
    therefore only well-defined over tfsec findings, or over the merged
    set restricted to those tfsec contributed. Retaining the field
    unweighted here keeps that an analysis-time decision.

    Deliberately drops the tool's full raw JSON blob, which is large and
    adds nothing these fields don't already carry.
    """
    return {
        "source": finding.get("source"),
        "rule_id": finding.get("rule_id"),
        "avd_id": finding.get("avd_id", ""),
        "severity": finding.get("severity", "UNKNOWN"),
        "description": finding.get("description", ""),
        "resource": finding.get("resource", ""),
        "location": finding.get("location", ""),
        "category": categorise(finding),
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
    routing: dict[str, Any] | None = None,
    generation: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Assemble the per-run audit JSON written to `_audit/<run_id>.json`.

    Args:
        run_id: Row identifier, e.g. "r01".
        task_id: Task ID for this run.
        prompt_level: Prompt level label for this run (e.g. "L1"),
            opaque to the pipeline.
        model: Model identifier used for this run.
        scan: Output of scan_and_audit.
        provider: Provider name (only present when generation happened in
            this process; omitted on rescan since no generation occurred).
        gen_error: Generation error message, if any (omitted on rescan).
        routing: What served the call and under what policy -- the
            requested provider order, the provider that answered, the
            resolved model id and the system fingerprint. Recorded so the
            routing pin can be audited after the fact rather than
            assumed; omitted on rescan, where no call was made.
        generation: The provider's stop reason (done_reason) and token
            usage. A response cut off at the token limit scans as
            truncated Terraform, and only the stop reason tells that
            apart from a model that stopped of its own accord.

    A re-scan makes no call, so it passes none of provider, gen_error,
    routing or generation itself; iacbench-rescan carries the collection
    run's values forward from the existing audit record instead.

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
    if routing is not None:
        record["routing"] = routing
    if gen_error is not None:
        record["gen_error"] = gen_error
    if generation is not None:
        record["generation"] = generation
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
            "n_loc": scan["n_loc"],
            "n_resources": scan["n_resources"],
            "raw_finding_counts": {
                "tfsec": len(scan["tfsec_findings"]),
                "checkov": len(scan["checkov_findings"]),
                "merged": len(scan["merged_findings"]),
            },
            # Pre-merge, per-tool findings, retained in full. Deduplication
            # is a measurement decision, and the study's reliability rests
            # on the audit trail rather than on determinism, so the *inputs*
            # to the dedup rule have to survive
            # collection: without them, revising a _CONCEPT_PAIRS mapping
            # later cannot be evaluated against already-collected data, and
            # there is no way to show the mapping was applied correctly.
            # Severity is the other thing lost by counting alone -- a total
            # that scores "missing security-group rule description" the same
            # as "unrestricted port 22 ingress" is the crudest possible
            # aggregation, and neither tool's severity was retained anywhere.
            # Cost is disk only; these are small JSON documents.
            "tfsec_findings": [_audit_finding(f) for f in scan["tfsec_findings"]],
            "checkov_findings": [_audit_finding(f) for f in scan["checkov_findings"]],
            "merged_findings": [
                {
                    "source": f.get("source"),
                    "rule_id": f.get("rule_id"),
                    "avd_id": f.get("avd_id", ""),
                    "severity": f.get("severity", "UNKNOWN"),
                    "resource": f.get("resource"),
                    # categorise() matches on rule_id AND description, so
                    # omitting the description made the stored category
                    # unreproducible from the record: a revised mapping could
                    # not be re-evaluated against collected data, which is
                    # exactly what the comment above says these records exist
                    # to allow. _audit_finding retains it for the per-tool
                    # records; the merged ones now match (#review 2026-09-19).
                    "description": f.get("description", ""),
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
    served_by: str = "",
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
        "violations_ingress": counts["ingress"],
        "violations_encryption": counts["encryption"],
        "violations_iam": counts["iam"],
        "violations_storage": counts["storage"],
        "violations_secrets": counts["secrets"],
        "n_loc": scan["n_loc"],
        "n_resources": scan["n_resources"],
        "raw_output_path": raw_output_path,
        "generation_seconds": round(generation_seconds, 2),
        # Which upstream provider actually served the call. Routing is
        # pinned, so this column is the evidence the pin held rather than
        # a free-floating covariate: a value that varies within a model
        # means the dataset mixes endpoints, possibly at differing
        # quantisation, and the model factor is confounded.
        "served_by": served_by,
    }
