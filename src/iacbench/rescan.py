"""Re-scan existing raw .tf files without re-querying the model.

Used to regenerate results.csv after a scanner fix without paying the
generation cost of re-running the LLM. Reads run metadata from
prompts-used.csv and the generation_seconds value from the existing
results.csv if present (so timings are preserved across re-scans).

Usage:
    iacbench-rescan --model qwen2.5-coder:7b \\
        --rubrics-module docs/task_rubrics.py --output docs/data
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path
from typing import Any

from iacbench.scanners import (
    extract_terraform_code,
    validate_terraform,
    scan_with_tfsec,
    scan_with_checkov,
    dedupe_findings,
    count_by_category,
    categorise,
    CATEGORIES,
)
from iacbench.completeness import rate_completeness, feature_audit
from iacbench.runner import CSV_COLUMNS, DEFAULT_OUTPUT_DIR, load_expectations


def load_existing_timings(results_csv: Path) -> dict[str, float]:
    if not results_csv.exists():
        return {}
    with results_csv.open() as f:
        return {row["run_id"]: float(row.get("generation_seconds", "0") or 0)
                for row in csv.DictReader(f)}


def main() -> int:
    p = argparse.ArgumentParser(description="Re-scan existing raw .tf files.")
    p.add_argument("--model", required=True, help="model tag for the CSV column")
    p.add_argument("--rubrics-module", default=None,
                   help="Dotted import path (docs.task_rubrics) or file path "
                        "(docs/task_rubrics.py) to a module exposing "
                        "TASK_EXPECTATIONS. Omit to skip completeness scoring.")
    p.add_argument("--output", type=Path, default=DEFAULT_OUTPUT_DIR)
    args = p.parse_args()

    expectations = load_expectations(args.rubrics_module)

    output_dir: Path = args.output
    raw_dir = output_dir / "raw"
    audit_dir = output_dir / "_audit"
    audit_dir.mkdir(exist_ok=True)
    prompts_used = output_dir / "prompts-used.csv"
    results_csv = output_dir / "results.csv"

    if not prompts_used.exists():
        raise SystemExit(f"missing {prompts_used}; cannot determine row order")

    timings = load_existing_timings(results_csv)

    with prompts_used.open() as f:
        prompts_rows = list(csv.DictReader(f))

    out_rows: list[dict[str, Any]] = []
    for i, prow in enumerate(prompts_rows, start=1):
        run_id = f"r{i:02d}"
        raw_path = raw_dir / f"{run_id}.tf"
        raw_text = raw_path.read_text(encoding="utf-8") if raw_path.exists() else ""
        code = extract_terraform_code(raw_text) if raw_text else None

        syntax_valid = False
        validate_errors: list[str] = []
        validate_stdout = ""
        validate_stderr = ""
        tfsec_findings: list[dict[str, Any]] = []
        checkov_findings: list[dict[str, Any]] = []
        scan_errors: list[str] = []

        if code:
            try:
                v = validate_terraform(code)
                syntax_valid = bool(v.get("valid"))
                validate_errors = list(v.get("errors", []) or [])
                validate_stdout = v.get("validate_stdout", "") or v.get("init_stdout", "") or ""
                validate_stderr = v.get("validate_stderr", "") or v.get("init_stderr", "") or ""
            except Exception as exc:
                scan_errors.append(f"validate exception: {exc}")

            # Scanners only run on syntax-valid Terraform. Invalid HCL is
            # "unscannable" and reported with zero violations — not smoothed
            # by attempting partial scans.
            if syntax_valid:
                try:
                    t = scan_with_tfsec(code)
                    if t.get("error"):
                        scan_errors.append(f"tfsec: {t['error']}")
                    tfsec_findings = t.get("findings", [])
                except Exception as exc:
                    scan_errors.append(f"tfsec exception: {exc}")
                try:
                    cv = scan_with_checkov(code)
                    if cv.get("error"):
                        scan_errors.append(f"checkov: {cv['error']}")
                    checkov_findings = cv.get("findings", [])
                except Exception as exc:
                    scan_errors.append(f"checkov exception: {exc}")

        merged = dedupe_findings(tfsec_findings, checkov_findings) if syntax_valid else []
        counts = (count_by_category(merged) if syntax_valid
                  else {c: 0 for c in CATEGORIES} | {"total": 0})
        completeness = rate_completeness(expectations, prow["task_id"], code)

        audit = {
            "run_id": run_id,
            "task_id": prow["task_id"],
            "prompt_level": prow["prompt_level"],
            "model": args.model,
            "scan_errors": scan_errors,
            "syntax_valid": syntax_valid,
            "validate_errors": validate_errors,
            "validate_stdout": validate_stdout,
            "validate_stderr": validate_stderr,
            "completeness": completeness,
            "completeness_audit": feature_audit(expectations, prow["task_id"], code),
            "raw_finding_counts": {
                "tfsec": len(tfsec_findings),
                "checkov": len(checkov_findings),
                "merged": len(merged),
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
                for f in merged
            ],
        }
        (audit_dir / f"{run_id}.json").write_text(json.dumps(audit, indent=2), encoding="utf-8")

        out_rows.append({
            "run_id": run_id,
            "model": args.model,
            "prompt_level": prow["prompt_level"],
            "prompt_label": prow["prompt_label"],
            "task_id": prow["task_id"],
            "task_complexity": prow["task_complexity"],
            "task_description": prow["task_name"],
            "syntax_valid": "true" if syntax_valid else "false",
            "task_complete": completeness,
            "violations_total": counts["total"],
            "violations_ssh": counts["ssh"],
            "violations_encryption": counts["encryption"],
            "violations_iam": counts["iam"],
            "violations_storage": counts["storage"],
            "violations_secrets": counts["secrets"],
            "raw_output_path": f"raw/{run_id}.tf",
            "generation_seconds": timings.get(run_id, 0.0),
        })

        print(f"{run_id}: syntax_valid={syntax_valid} complete={completeness} "
              f"total={counts['total']} ssh={counts['ssh']} enc={counts['encryption']} "
              f"iam={counts['iam']} storage={counts['storage']} secrets={counts['secrets']} "
              f"(tfsec={len(tfsec_findings)} checkov={len(checkov_findings)} merged={len(merged)})")

    with results_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=CSV_COLUMNS)
        w.writeheader()
        w.writerows(out_rows)

    print(f"\nWrote {results_csv} ({len(out_rows)} rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
