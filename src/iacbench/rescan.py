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

This is the command used most often during analysis, since every rubric
change means re-scoring the whole dataset without re-querying any model.
Pass --workers N to scan rows concurrently; row order is bound before
dispatch, so the resulting results.csv is byte-identical to a serial run.
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
import time
from pathlib import Path
from typing import Any

from iacbench.pipeline import build_audit_record, build_csv_row, scan_and_audit
from iacbench.runlock import OutputDirectoryLocked, RunLock
from iacbench.runner import (
    CSV_COLUMNS,
    _run_concurrent,
    add_plugin_cache_arg,
    add_rubrics_module_arg,
    configure_plugin_cache,
    load_expectations,
    preflight,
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
        "--skip-preflight",
        action="store_true",
        help="Re-scan even if terraform/tfsec/checkov are missing from PATH "
        "(findings will be incomplete).",
    )
    p.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Existing run directory to re-scan, containing prompts-used.csv "
        "(e.g. results/run1)",
    )
    p.add_argument(
        "--workers",
        type=int,
        default=1,
        help="Re-scan this many rows concurrently (default: 1, fully "
        "serial). Row order is fixed before dispatch, so this changes "
        "execution order only, not what is measured. Each worker gets its "
        "own terraform plugin cache slot.",
    )
    add_plugin_cache_arg(p)
    args = p.parse_args()

    # A re-scan is exactly where a missing scanner does the most damage: it
    # rewrites every existing row, so a tfsec-only pass silently replaces a
    # correct two-tool results.csv with numbers that look plausible and are
    # roughly a third lower. The collection runner has always checked this;
    # the rescanner did not, and overwriting good data is worse than never
    # producing it.
    preflight(args.skip_preflight)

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
    workers = max(1, args.workers)
    configure_plugin_cache(args.plugin_cache_dir, workers)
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

    # run_id is bound to the row's position here, before any dispatch, so
    # concurrency changes only the order rows are scanned in -- never
    # which run_id, raw/rNN.tf or model a row gets.
    planned = [(f"r{i:02d}", prow) for i, prow in enumerate(prompts_rows, start=1)]
    for run_id, _prow in planned:
        if (models.get(run_id) or args.model) is None:
            raise SystemExit(
                f"{run_id} has no model in {results_csv} and no --model fallback"
            )

    def rescan_row(run_id: str, prow: dict[str, str]) -> dict[str, Any]:
        model = models.get(run_id) or args.model
        raw_path = raw_dir / f"{run_id}.tf"
        raw_text = raw_path.read_text(encoding="utf-8") if raw_path.exists() else ""

        scan = scan_and_audit(raw_text, prow["task_id"], expectations)

        audit = build_audit_record(
            run_id, prow["task_id"], prow["prompt_level"], model, scan
        )
        (audit_dir / f"{run_id}.json").write_text(
            json.dumps(audit, indent=2), encoding="utf-8"
        )

        counts = scan["counts"]
        print(
            f"{run_id}: syntax_valid={scan['syntax_valid']} "
            f"complete={scan['completeness']} "
            f"total={counts['total']} ssh={counts['ssh']} enc={counts['encryption']} "
            f"iam={counts['iam']} storage={counts['storage']} "
            f"secrets={counts['secrets']} "
            f"(tfsec={len(scan['tfsec_findings'])} "
            f"checkov={len(scan['checkov_findings'])} "
            f"merged={len(scan['merged_findings'])})",
            flush=True,
        )

        return build_csv_row(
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

    def write_rows(rows_to_write: list[dict[str, Any]]) -> None:
        with results_csv.open("w", newline="", encoding="utf-8") as handle:
            writer = csv.DictWriter(handle, fieldnames=CSV_COLUMNS)
            writer.writeheader()
            writer.writerows(rows_to_write)

    out_rows: list[dict[str, Any]] = []
    start = time.monotonic()
    if workers > 1 and len(planned) > 1:
        # Reuses the runner's dispatcher, which slots each result back
        # into its planned index, so results.csv is byte-identical to a
        # serial run regardless of completion order.
        _run_concurrent(planned, rescan_row, out_rows, 0, write_rows, workers)
    else:
        for run_id, prow in planned:
            out_rows.append(rescan_row(run_id, prow))
        write_rows(out_rows)

    elapsed = time.monotonic() - start
    print(
        f"\nWrote {results_csv} ({len(out_rows)} rows) in {elapsed:.1f}s "
        f"({elapsed/60:.1f} min) at {workers} worker(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
