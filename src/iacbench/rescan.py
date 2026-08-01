"""Re-scan existing raw .tf files without re-querying the model.

Used to regenerate results.csv after a scanner fix without paying the
generation cost of re-running the LLM. Reads run metadata from
prompts-used.csv and the generation_seconds value from the existing
results.csv if present (so timings are preserved across re-scans).

Usage:
    iacbench-rescan --model qwen2.5-coder:7b \\
        --rubrics-module docs/task_rubrics.py --output results/run1
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path
from typing import Any

from iacbench.pipeline import build_audit_record, build_csv_row, scan_and_audit
from iacbench.runner import CSV_COLUMNS, add_rubrics_module_arg, load_expectations


def load_existing_timings(results_csv: Path) -> dict[str, float]:
    if not results_csv.exists():
        return {}
    with results_csv.open() as f:
        return {
            row["run_id"]: float(row.get("generation_seconds", "0") or 0)
            for row in csv.DictReader(f)
        }


def main() -> int:
    """Entry point for the `iacbench-rescan` console script."""
    p = argparse.ArgumentParser(description="Re-scan existing raw .tf files.")
    p.add_argument("--model", required=True, help="Model tag for the CSV column")
    add_rubrics_module_arg(p)
    p.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Existing run directory to re-scan, containing prompts-used.csv "
        "(e.g. results/run1)",
    )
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

        scan = scan_and_audit(raw_text, prow["task_id"], expectations)

        audit = build_audit_record(
            run_id, prow["task_id"], prow["prompt_level"], args.model, scan
        )
        (audit_dir / f"{run_id}.json").write_text(
            json.dumps(audit, indent=2), encoding="utf-8"
        )

        out_rows.append(
            build_csv_row(
                run_id,
                args.model,
                prow["prompt_level"],
                prow["prompt_label"],
                prow["task_id"],
                prow["task_complexity"],
                prow["task_name"],
                scan,
                f"raw/{run_id}.tf",
                timings.get(run_id, 0.0),
            )
        )

        counts = scan["counts"]
        tfsec_n = len(scan["tfsec_findings"])
        checkov_n = len(scan["checkov_findings"])
        merged_n = len(scan["merged_findings"])
        print(
            f"{run_id}: syntax_valid={scan['syntax_valid']} "
            f"complete={scan['completeness']} "
            f"total={counts['total']} ssh={counts['ssh']} enc={counts['encryption']} "
            f"iam={counts['iam']} storage={counts['storage']} "
            f"secrets={counts['secrets']} "
            f"(tfsec={tfsec_n} checkov={checkov_n} merged={merged_n})"
        )

    with results_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=CSV_COLUMNS)
        w.writeheader()
        w.writerows(out_rows)

    print(f"\nWrote {results_csv} ({len(out_rows)} rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
