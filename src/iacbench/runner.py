"""Factorial matrix runner: N models x 3 prompt levels x M tasks.

Emits a flat results.csv (schema in CSV_COLUMNS below), plus the raw
per-run .tf files and the prompts CSV subset actually used.

Two providers are supported, selected with --provider:
    ollama      local models via a running Ollama server (default;
                needs no API key, good for development and pilots)
    openrouter  hosted models via OpenRouter's chat completions API
                (needs OPENROUTER_API_KEY; use for the closed + open-
                weight model matrix a real study needs)

Tasks and prompts are read from a CSV with columns:
    task_id, task_name, task_complexity, cloud_provider,
    primary_resources, prompt_level, prompt_label, prompt_template
See --tasks-csv / README for the format; point it at your own task set.

Completeness scoring needs an expectation registry in the shape defined
by completeness.py -- pass one with --rubrics-module, a file path
(docs/task_rubrics.py), to a module exposing TASK_EXPECTATIONS. Omit it
to skip completeness scoring (rated as 1 for every syntax-valid run).

Run via the installed console script, or directly with the venv:
    iacbench --provider ollama --model qwen2.5-coder:7b \\
        --tasks-csv docs/prompts/tasks_and_prompts.csv \\
        --rubrics-module docs/task_rubrics.py --output results/run1
"""

from __future__ import annotations

import argparse
import csv
import importlib.util
import json
import os
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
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
from iacbench.completeness import rate_completeness, expectation_summary, feature_audit


# src/iacbench/runner.py -> repo root is two levels up.
REPO_ROOT = Path(__file__).resolve().parent.parent.parent
DEFAULT_TASKS_CSV = REPO_ROOT / "docs" / "prompts" / "tasks_and_prompts.csv"
RESULTS_ROOT = REPO_ROOT / "results"
# iacbench-rescan re-scans an existing run and always needs an explicit
# --output pointed at it; DEFAULT_OUTPUT_DIR is only a display default
# for its help text, not something you'd actually want to hit by omission.
DEFAULT_OUTPUT_DIR = RESULTS_ROOT


def default_run_dir() -> Path:
    """A fresh timestamped run directory under results/, e.g. results/run_20260801_143000."""
    return RESULTS_ROOT / datetime.now(timezone.utc).strftime("run_%Y%m%d_%H%M%S")

OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1/chat/completions"
OPENROUTER_TIMEOUT_SECONDS = 300

# 17 columns in this exact order with these exact names.
CSV_COLUMNS = [
    "run_id",
    "model",
    "prompt_level",
    "prompt_label",
    "task_id",
    "task_complexity",
    "task_description",
    "syntax_valid",
    "task_complete",
    "violations_total",
    "violations_ssh",
    "violations_encryption",
    "violations_iam",
    "violations_storage",
    "violations_secrets",
    "raw_output_path",
    "generation_seconds",
]


# ---------------------------------------------------------------------------
# Provider calls with determinism options
# ---------------------------------------------------------------------------


def call_ollama_deterministic(
    model: str,
    prompt: str,
    *,
    temperature: float = 0.0,
    seed: int = 42,
    top_p: float = 1.0,
    timeout_s: int = 300,
) -> dict[str, Any]:
    """Call ollama.chat with deterministic options, return raw_response + duration."""
    import ollama

    start = time.monotonic()
    try:
        # The ollama python client takes options as a dict. temperature/seed/top_p
        # are honoured by Ollama's runtime; at temperature=0 with a fixed seed,
        # output is near-deterministic but not strictly guaranteed (floating-point
        # accumulation and thread scheduling on GPU paths can still diverge).
        resp = ollama.chat(
            model=model,
            messages=[{"role": "user", "content": prompt}],
            options={
                "temperature": temperature,
                "top_p": top_p,
                "seed": seed,
            },
        )
        duration = time.monotonic() - start
        content = resp.get("message", {}).get("content", "")
        return {
            "raw_response": content,
            "duration_seconds": duration,
            "error": None,
            "done_reason": resp.get("done_reason"),
        }
    except Exception as exc:
        duration = time.monotonic() - start
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"ollama error: {exc}",
        }


def call_openrouter_deterministic(
    model: str,
    prompt: str,
    *,
    temperature: float = 0.0,
    seed: int = 42,
    top_p: float = 1.0,
    timeout_s: int = OPENROUTER_TIMEOUT_SECONDS,
) -> dict[str, Any]:
    """Call the OpenRouter chat completions API with deterministic options.

    model is an OpenRouter model slug, e.g. "openai/gpt-4o" or
    "meta-llama/llama-3.3-70b-instruct". Requires OPENROUTER_API_KEY in
    the environment.

    Determinism note (per OpenRouter's API docs): seed makes inferencing
    sample deterministically where the underlying provider supports it,
    but "determinism is not guaranteed for some models" -- record model
    + collection date alongside results rather than relying on exact
    reproducibility.
    """
    api_key = os.environ.get("OPENROUTER_API_KEY")
    if not api_key:
        return {
            "raw_response": "",
            "duration_seconds": 0.0,
            "error": "OPENROUTER_API_KEY is not set",
        }

    body = json.dumps({
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "temperature": temperature,
        "top_p": top_p,
        "seed": seed,
    }).encode("utf-8")

    req = urllib.request.Request(
        OPENROUTER_BASE_URL,
        data=body,
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )

    start = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
        duration = time.monotonic() - start
        choices = payload.get("choices") or []
        content = ""
        if choices:
            content = (choices[0].get("message") or {}).get("content", "") or ""
        return {
            "raw_response": content,
            "duration_seconds": duration,
            "error": None,
            "done_reason": (choices[0].get("finish_reason") if choices else None),
            "usage": payload.get("usage"),
        }
    except urllib.error.HTTPError as exc:
        duration = time.monotonic() - start
        detail = exc.read().decode("utf-8", errors="replace")
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"openrouter HTTP {exc.code}: {detail[:500]}",
        }
    except Exception as exc:
        duration = time.monotonic() - start
        return {
            "raw_response": "",
            "duration_seconds": duration,
            "error": f"openrouter error: {exc}",
        }


PROVIDERS = {
    "ollama": call_ollama_deterministic,
    "openrouter": call_openrouter_deterministic,
}


# ---------------------------------------------------------------------------
# Per-run pipeline
# ---------------------------------------------------------------------------


def process_run(
    run_id: str,
    provider: str,
    model: str,
    row: dict[str, str],
    raw_dir: Path,
    audit_dir: Path,
    output_dir: Path,
    expectations: dict[str, Any],
) -> dict[str, Any]:
    """Run one (task, prompt_level) cell end-to-end and return a CSV-row dict."""
    raw_path = raw_dir / f"{run_id}.tf"

    print(f"\n[{run_id}] task={row['task_id']} level={row['prompt_level']} "
          f"({row['task_complexity']}) — generating…", flush=True)

    call = PROVIDERS[provider]
    gen = call(model, row["prompt_template"])
    raw_text = gen["raw_response"] or ""
    raw_path.write_text(raw_text, encoding="utf-8")
    gen_seconds = gen["duration_seconds"]

    if gen.get("error"):
        print(f"  ! {provider} error: {gen['error']}", flush=True)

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

        # A configuration that fails to compile is excluded from security
        # scoring but reported as its own outcome (Kon et al., 2024
        # convention) -- see CSV_COLUMNS / syntax_valid.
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

    completeness = rate_completeness(expectations, row["task_id"], code)

    # Audit artefact — written per run, consolidated later
    audit = {
        "run_id": run_id,
        "task_id": row["task_id"],
        "prompt_level": row["prompt_level"],
        "provider": provider,
        "model": model,
        "gen_error": gen.get("error"),
        "scan_errors": scan_errors,
        "syntax_valid": syntax_valid,
        "validate_errors": validate_errors,
        "validate_stdout": validate_stdout,
        "validate_stderr": validate_stderr,
        "completeness": completeness,
        "completeness_audit": feature_audit(expectations, row["task_id"], code),
        "raw_finding_counts": {
            "tfsec": len(tfsec_findings),
            "checkov": len(checkov_findings),
            "merged": len(merged),
        },
        "merged_findings": [
            {
                "source": f.get("source"),
                "rule_id": f.get("rule_id"),
                "resource": f.get("resource"),
                "category": categorise(f),
                "also_from": f.get("also_from", []),
            }
            for f in merged
        ],
    }
    (audit_dir / f"{run_id}.json").write_text(
        json.dumps(audit, indent=2), encoding="utf-8"
    )

    print(
        f"  syntax_valid={syntax_valid} completeness={completeness} "
        f"violations: total={counts['total']} "
        f"ssh={counts['ssh']} enc={counts['encryption']} iam={counts['iam']} "
        f"storage={counts['storage']} secrets={counts['secrets']} "
        f"({gen_seconds:.1f}s)",
        flush=True,
    )

    return {
        "run_id": run_id,
        "model": model,
        "prompt_level": row["prompt_level"],
        "prompt_label": row["prompt_label"],
        "task_id": row["task_id"],
        "task_complexity": row["task_complexity"],
        "task_description": row["task_name"],
        "syntax_valid": "true" if syntax_valid else "false",
        "task_complete": completeness,
        "violations_total": counts["total"],
        "violations_ssh": counts["ssh"],
        "violations_encryption": counts["encryption"],
        "violations_iam": counts["iam"],
        "violations_storage": counts["storage"],
        "violations_secrets": counts["secrets"],
        "raw_output_path": str(raw_path.relative_to(output_dir)),
        "generation_seconds": round(gen_seconds, 2),
    }


# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------


def load_expectations(rubrics_module: str | None) -> dict[str, Any]:
    """Load a module exposing TASK_EXPECTATIONS and return that dict.

    *rubrics_module* is a filesystem path to a .py file (e.g.
    "docs/task_rubrics.py"), loaded directly via importlib regardless of
    sys.path or the current working directory.

    Returns {} (every task rated conservatively) if no module is given.
    """
    if not rubrics_module:
        return {}
    path = Path(rubrics_module).resolve()
    spec = importlib.util.spec_from_file_location(path.stem, path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load rubrics module from {path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return getattr(mod, "TASK_EXPECTATIONS")


def load_rows(tasks_csv: Path, selected_tasks: tuple[str, ...] | None) -> list[dict[str, str]]:
    """Load and order rows: (task in selection order, or CSV order) x (L1, L2, L3)."""
    with tasks_csv.open() as f:
        all_rows = list(csv.DictReader(f))

    if selected_tasks is None:
        return all_rows

    selected: list[dict[str, str]] = []
    for tid in selected_tasks:
        for lvl in ("L1", "L2", "L3"):
            matches = [r for r in all_rows if r["task_id"] == tid and r["prompt_level"] == lvl]
            if not matches:
                raise SystemExit(f"missing row in tasks CSV: {tid}/{lvl}")
            selected.append(matches[0])
    return selected


def run_matrix(
    provider: str,
    model: str,
    tasks_csv: Path,
    output_dir: Path,
    expectations: dict[str, Any],
    selected_tasks: tuple[str, ...] | None = None,
    dry_run: bool = False,
    append: bool = False,
    run_id_offset: int = 0,
) -> None:
    """Run the (selected_tasks x 3 prompt levels) matrix.

    Args:
        append: if True, do NOT clobber existing results.csv /
            prompts-used.csv / raw / _audit; instead append new rows
            to the existing artefacts. Existing run_ids are preserved
            untouched.
        run_id_offset: integer added to the 1-based row index when
            forming run_ids. With append=True this is typically the
            count of existing rows. With append=False this is normally 0.
    """
    output_dir.mkdir(parents=True, exist_ok=True)
    raw_dir = output_dir / "raw"
    audit_dir = output_dir / "_audit"
    raw_dir.mkdir(exist_ok=True)
    audit_dir.mkdir(exist_ok=True)

    rows = load_rows(tasks_csv, selected_tasks)

    prompts_used = output_dir / "prompts-used.csv"

    if dry_run:
        print(f"\nDry-run — would execute the following {len(rows)} runs "
              f"(provider={provider}, run_id_offset={run_id_offset}, append={append}):")
        for i, r in enumerate(rows, start=1):
            rid = f"r{i + run_id_offset:02d}"
            print(f"  {rid}  {r['task_id']} {r['prompt_level']} {r['task_complexity']:7s} "
                  f"{r['task_name']}")
        if expectations:
            print("\nPer-task expectation summaries:")
            for tid in sorted({r["task_id"] for r in rows}):
                summ = expectation_summary(expectations, tid)
                print(f"  {tid}: {summ or '(no rubric registered — completeness will fall through to default)'}")
        return

    # Past dry-run: actually write prompts-used.csv now.
    if append and prompts_used.exists():
        with prompts_used.open() as f:
            existing_prompts = list(csv.DictReader(f))
        combined = existing_prompts + rows
        with prompts_used.open("w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
            w.writeheader()
            w.writerows(combined)
        print(f"Extended {prompts_used}: {len(existing_prompts)} existing + "
              f"{len(rows)} new = {len(combined)} rows")
    else:
        with prompts_used.open("w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
            w.writeheader()
            w.writerows(rows)
        print(f"Wrote {prompts_used} ({len(rows)} rows)")

    # Load any existing results to append to
    results_csv = output_dir / "results.csv"
    results_rows: list[dict[str, Any]] = []
    if append and results_csv.exists():
        with results_csv.open() as f:
            results_rows = list(csv.DictReader(f))
        print(f"Appending to existing results.csv ({len(results_rows)} rows already present)")

    def flush_csv() -> None:
        with results_csv.open("w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=CSV_COLUMNS)
            w.writeheader()
            w.writerows(results_rows)

    flush_csv()  # write header even if zero rows yet

    matrix_start = time.monotonic()
    for i, row in enumerate(rows, start=1):
        run_id = f"r{i + run_id_offset:02d}"
        try:
            csv_row = process_run(
                run_id, provider, model, row, raw_dir, audit_dir, output_dir, expectations
            )
        except Exception as exc:
            # Never let one run kill the whole sweep — write a degraded row.
            print(f"  !! exception in {run_id}: {exc}", flush=True)
            csv_row = {
                "run_id": run_id,
                "model": model,
                "prompt_level": row["prompt_level"],
                "prompt_label": row["prompt_label"],
                "task_id": row["task_id"],
                "task_complexity": row["task_complexity"],
                "task_description": row["task_name"],
                "syntax_valid": "false",
                "task_complete": 0,
                "violations_total": 0,
                "violations_ssh": 0,
                "violations_encryption": 0,
                "violations_iam": 0,
                "violations_storage": 0,
                "violations_secrets": 0,
                "raw_output_path": f"raw/{run_id}.tf",
                "generation_seconds": 0.0,
            }
        results_rows.append(csv_row)
        flush_csv()
    total_seconds = time.monotonic() - matrix_start
    print(f"\nMatrix complete: {len(results_rows)} rows in {total_seconds:.1f}s "
          f"({total_seconds/60:.1f} min)")
    print(f"Outputs: {output_dir}")


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="Run the (tasks x 3 prompt levels) matrix against one model."
    )
    p.add_argument("--provider", choices=sorted(PROVIDERS), default="ollama",
                   help="Which backend to query (default: ollama)")
    p.add_argument("--model", required=True,
                   help="Model identifier: an Ollama tag (e.g. qwen2.5-coder:7b) "
                        "or an OpenRouter model slug (e.g. openai/gpt-4o)")
    p.add_argument("--tasks-csv", type=Path, default=DEFAULT_TASKS_CSV,
                   help=f"Tasks/prompts CSV (default: {DEFAULT_TASKS_CSV})")
    p.add_argument("--rubrics-module", default=None,
                   help="File path (docs/task_rubrics.py) to a module "
                        "exposing TASK_EXPECTATIONS. Omit to skip "
                        "completeness scoring.")
    p.add_argument("--output", type=Path, default=None,
                   help="Output directory (default: a fresh timestamped "
                        f"directory under {RESULTS_ROOT}, e.g. "
                        f"{RESULTS_ROOT}/run_20260801_143000)")
    p.add_argument("--dry-run", action="store_true",
                   help="List the runs and exit without calling the model")
    p.add_argument("--tasks", nargs="+", default=None,
                   help="Task ID selection, e.g. T01 T02 T07 (default: every task in the CSV)")
    p.add_argument("--append", action="store_true",
                   help="Append to existing results.csv / prompts-used.csv "
                        "rather than overwriting. Combine with --run-id-offset.")
    p.add_argument("--run-id-offset", type=int, default=0,
                   help="Offset added to row index when forming run_ids. "
                        "For extension runs starting at r16, use 15.")
    return p


def main() -> int:
    args = build_parser().parse_args()
    expectations = load_expectations(args.rubrics_module)
    output_dir = args.output if args.output is not None else default_run_dir()
    if args.output is None:
        print(f"--output not given; writing to {output_dir}")
    run_matrix(
        provider=args.provider,
        model=args.model,
        tasks_csv=args.tasks_csv,
        output_dir=output_dir,
        expectations=expectations,
        selected_tasks=tuple(args.tasks) if args.tasks else None,
        dry_run=args.dry_run,
        append=args.append,
        run_id_offset=args.run_id_offset,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
