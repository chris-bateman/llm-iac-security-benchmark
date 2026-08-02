"""Re-scan existing raw .tf files without re-querying the model.

Used to regenerate results.csv after a scanner fix without paying the
generation cost of re-running the LLM. Reads run metadata from
prompts-used.csv, and the generation_seconds and model values from the
existing results.csv if present (so timings and per-row model labels are
preserved across re-scans).

Preserving the per-row model matters for a directory built up with
`iacbench --append`, which holds several models' rows in one results.csv:
--model is a fallback for rows that have none, never an override.

Usage:
    iacbench-rescan --rubrics-module rubrics/task_rubrics.py --output results/run1
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path
from typing import Any

from iacbench.pipeline import build_audit_record, build_csv_row, scan_and_audit
from iacbench.runlock import OutputDirectoryLocked, RunLock
from iacbench.runner import (
    CSV_COLUMNS,
    add_plugin_cache_arg,
    add_rubrics_module_arg,
    configure_plugin_cache,
    load_expectations,
)


def load_existing_timings(results_csv: Path) -> dict[str, float]:
    if not results_csv.exists():
        return {}
    with results_csv.open() as f:
        return {
            row["run_id"]: float(row.get("generation_seconds", "0") or 0)
            for row in csv.DictReader(f)
        }


def load_existing_models(results_csv: Path) -> dict[str, str]:
    """Map run_id -> model from an existing results.csv.

    A run directory built up with `iacbench --append` holds rows from
    several models, and prompts-used.csv carries no model column, so the
    per-row model can only be recovered from results.csv. Without this,
    a re-scan would stamp one --model value across every row and silently
    collapse a multi-model matrix into a single model.
    """
    if not results_csv.exists():
        return {}
    with results_csv.open() as f:
        return {
            row["run_id"]: row["model"] for row in csv.DictReader(f) if row.get("model")
        }


def main() -> int:
    """Entry point for the `iacbench-rescan` console script."""
    p = argparse.ArgumentParser(description="Re-scan existing raw .tf files.")
    p.add_argument(
        "--model",
        default=None,
        help="Model tag for rows whose model can't be read from the existing "
        "results.csv. Per-row models already recorded there are preserved, so "
        "a multi-model run directory (built with --append) re-scans correctly "
        "without this flag.",
    )
    add_rubrics_module_arg(p)
    p.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Existing run directory to re-scan, containing prompts-used.csv "
        "(e.g. results/run1)",
    )
    add_plugin_cache_arg(p)
    args = p.parse_args()

    output_dir: Path = args.output
    prompts_used = output_dir / "prompts-used.csv"

    if not prompts_used.exists():
        raise SystemExit(f"missing {prompts_used}; cannot determine row order")

    # A re-scan rewrites results.csv and every _audit record, so it needs
    # the same exclusive hold on the directory as a collection run.
    try:
        with RunLock(output_dir):
            return _rescan_locked(args, output_dir, prompts_used)
    except OutputDirectoryLocked as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


def _rescan_locked(
    args: argparse.Namespace, output_dir: Path, prompts_used: Path
) -> int:
    """Re-scan every row in `output_dir`. Caller holds the directory lock."""
    configure_plugin_cache(args.plugin_cache_dir, workers=1)
    expectations = load_expectations(args.rubrics_module)

    raw_dir = output_dir / "raw"
    audit_dir = output_dir / "_audit"
    audit_dir.mkdir(exist_ok=True)
    results_csv = output_dir / "results.csv"

    timings = load_existing_timings(results_csv)
    models = load_existing_models(results_csv)

    if not models and not args.model:
        raise SystemExit(
            f"no model recorded in {results_csv} and no --model given; "
            "cannot label the re-scanned rows"
        )

    with prompts_used.open() as f:
        prompts_rows = list(csv.DictReader(f))

    out_rows: list[dict[str, Any]] = []
    for i, prow in enumerate(prompts_rows, start=1):
        run_id = f"r{i:02d}"
        model = models.get(run_id) or args.model
        if model is None:
            raise SystemExit(
                f"{run_id} has no model in {results_csv} and no --model fallback"
            )
        raw_path = raw_dir / f"{run_id}.tf"
        raw_text = raw_path.read_text(encoding="utf-8") if raw_path.exists() else ""

        scan = scan_and_audit(raw_text, prow["task_id"], expectations)

        audit = build_audit_record(
            run_id, prow["task_id"], prow["prompt_level"], model, scan
        )
        (audit_dir / f"{run_id}.json").write_text(
            json.dumps(audit, indent=2), encoding="utf-8"
        )

        out_rows.append(
            build_csv_row(
                run_id,
                model,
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
