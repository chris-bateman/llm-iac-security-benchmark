"""Tests for re-scan safety and the runner's tool preflight.

Runs on its own, without pytest:

    .venv/bin/python tests/test_run_integrity.py

Exits 0 on success, 1 on any failure. The re-scan loop runs with a stubbed
scanner, so nothing shells out to terraform/tfsec/checkov
(test_pipeline.py covers those end-to-end).
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import random
import shutil
import sys
import tempfile
import time
from pathlib import Path

from iacbench import pipeline as pipeline_module
from iacbench import rescan as rescan_module
from iacbench import runner as runner_module
from iacbench import backoff as backoff_module
from iacbench import environment as environment_module
from iacbench.rescan import load_existing_models, load_existing_timings
from iacbench.rescan import main as rescan_main
from iacbench.runner import check_required_tools, preflight

MULTI_MODEL_ROWS = [
    {"run_id": "r01", "model": "openai/gpt-5.3-codex", "generation_seconds": "8.17"},
    {"run_id": "r02", "model": "openai/gpt-5.3-codex", "generation_seconds": "18.5"},
    {"run_id": "r03", "model": "google/gemini-3.6-flash", "generation_seconds": "4.2"},
    {"run_id": "r04", "model": "qwen/qwen3-coder-next", "generation_seconds": "2.0"},
]


def _write(path: Path, rows: list[dict[str, str]]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)


def _stub_scan(raw_text: str, task_id: str, _expectations) -> dict:
    """Stand in for scan_and_audit with a deterministic per-row result.

    Sleeps a random short time so completion order differs from row order
    under concurrency. Values are derived from the row's own content, so a
    row landing in the wrong slot shows up as changed output.
    """
    time.sleep(random.uniform(0.001, 0.03))
    n = len(raw_text)
    return {
        "code": raw_text or None,
        "extraction_method": "single_fence",
        "syntax_valid": True,
        "failure_category": "",
        "validate_errors": [],
        "validate_stdout": "",
        "validate_stderr": "",
        "tfsec_findings": [],
        "checkov_findings": [],
        "merged_findings": [],
        "n_loc": n % 40,
        "n_resources": n % 5,
        "counts": {
            "ingress": n % 3,
            "encryption": 0,
            "iam": 0,
            "storage": 0,
            "secrets": 0,
            "total": n % 3,
        },
        "completeness": len(task_id) % 4,
        "completeness_audit": {},
        "scan_errors": [],
    }


def _build_run_dir(root: Path) -> Path:
    """Lay out a minimal run directory that _rescan_locked can re-scan."""
    run_dir = root / "run1"
    (run_dir / "raw").mkdir(parents=True)
    _write(run_dir / "results.csv", MULTI_MODEL_ROWS)
    prompts = [
        {
            "task_id": f"T{i:02d}",
            "task_name": f"task {i}",
            "task_complexity": "simple",
            "prompt_level": f"L{(i % 3) + 1}",
            "prompt_label": "Baseline",
        }
        for i in range(1, len(MULTI_MODEL_ROWS) + 1)
    ]
    _write(run_dir / "prompts-used.csv", prompts)
    for i in range(1, len(MULTI_MODEL_ROWS) + 1):
        (run_dir / "raw" / f"r{i:02d}.tf").write_text(
            f'resource "aws_s3_bucket" "b{i}" {{}}' + "x" * i, encoding="utf-8"
        )
    return run_dir


def _rescan_both_ways() -> tuple[str | None, str | None, list[tuple[str, str]]]:
    """Re-scan one fixture serially and at 6 workers; return both CSVs.

    Patches the scanner entry point and disables the plugin cache, so no
    terraform init is attempted.
    """
    outputs: list[str | None] = []
    models_seen: list[tuple[str, str]] = []
    real_scan = rescan_module.scan_and_audit
    try:
        rescan_module.scan_and_audit = _stub_scan
        for workers in (1, 6):
            with tempfile.TemporaryDirectory() as tmpdir:
                run_dir = _build_run_dir(Path(tmpdir))
                args = argparse.Namespace(
                    model=None,
                    rubrics_module=None,
                    output=run_dir,
                    plugin_cache_dir=None,
                    workers=workers,
                    reuse_findings=False,
                )
                rescan_module._rescan_locked(
                    args, run_dir, run_dir / "prompts-used.csv"
                )
                outputs.append((run_dir / "results.csv").read_text(encoding="utf-8"))
                if workers == 6:
                    with (run_dir / "results.csv").open() as handle:
                        models_seen = [
                            (r["run_id"], r["model"]) for r in csv.DictReader(handle)
                        ]
    finally:
        rescan_module.scan_and_audit = real_scan
    return outputs[0], outputs[1], models_seen


def _rescan_generation_side() -> tuple[list[str], dict]:
    """Re-scan a fixture whose rows carry generation-side data.

    Returns the served_by column of the rewritten results.csv and the
    rewritten _audit/r01.json. A re-scan makes no model call, so anything
    in these fields comes from what the collection run recorded.
    """
    real_scan = rescan_module.scan_and_audit
    try:
        rescan_module.scan_and_audit = _stub_scan
        with tempfile.TemporaryDirectory() as tmpdir:
            run_dir = _build_run_dir(Path(tmpdir))
            served = ["Anthropic", "Google", "DeepInfra", "OpenAI"]
            _write(
                run_dir / "results.csv",
                [
                    dict(row, served_by=served[i])
                    for i, row in enumerate(MULTI_MODEL_ROWS)
                ],
            )
            audit_dir = run_dir / "_audit"
            audit_dir.mkdir()
            (audit_dir / "r01.json").write_text(
                json.dumps(
                    {
                        "run_id": "r01",
                        "provider": "openrouter",
                        "gen_error": "timeout",
                        "routing": {"served_by": "Anthropic"},
                        "generation": {"done_reason": "stop", "usage": None},
                        "completeness": 99,
                    }
                ),
                encoding="utf-8",
            )
            args = argparse.Namespace(
                model=None,
                rubrics_module=None,
                output=run_dir,
                plugin_cache_dir=None,
                workers=1,
                reuse_findings=False,
            )
            rescan_module._rescan_locked(args, run_dir, run_dir / "prompts-used.csv")
            with (run_dir / "results.csv").open() as handle:
                served_after = [r["served_by"] for r in csv.DictReader(handle)]
            audit = json.loads((audit_dir / "r01.json").read_text(encoding="utf-8"))
    finally:
        rescan_module.scan_and_audit = real_scan
    return served_after, audit


def _stored_audit(run_id: str) -> dict:
    """An audit record as a collection run leaves it: one SQS queue that
    both scanners flagged for missing encryption, recorded as two
    findings because the old dedup mapping did not pair them."""
    return {
        "run_id": run_id,
        "provider": "openrouter",
        "routing": {"served_by": "Anthropic"},
        "extraction_method": "single_fence",
        "syntax_valid": True,
        "failure_category": None,
        "validate_errors": [],
        "validate_stdout": "",
        "validate_stderr": "",
        "completeness": 2,
        "completeness_audit": {"features": {"queue": True}},
        "n_loc": 17,
        "n_resources": 1,
        "scan_errors": [],
        "tfsec_findings": [
            {
                "source": "tfsec",
                "rule_id": "aws-sqs-enable-queue-encryption",
                "resource": "aws_sqs_queue.jobs",
                "description": "Queue is not encrypted",
                "location": "main.tf:1",
            }
        ],
        "checkov_findings": [
            {
                "source": "checkov",
                "rule_id": "CKV_AWS_27",
                "resource": "aws_sqs_queue.jobs",
                "description": "Ensure all data stored in the SQS queue is encrypted",
                "location": "main.tf",
            }
        ],
        "merged_findings": [{"rule_id": "stale"}, {"rule_id": "stale"}],
    }


def _rescan_reusing_findings(
    *, with_audits: bool
) -> tuple[list[dict[str, str]], dict, str]:
    """Re-score a fixture from its stored findings with the scanners made
    unusable, so any attempt to re-scan fails the case.

    Returns the rewritten results.csv rows, the rewritten _audit/r01.json
    and the SystemExit message if the re-score refused to run.
    """

    def _no_scan(*_args, **_kwargs):
        raise AssertionError("--reuse-findings must not re-scan")

    real_scan = rescan_module.scan_and_audit
    rows: list[dict[str, str]] = []
    audit: dict = {}
    refused = ""
    try:
        rescan_module.scan_and_audit = _no_scan
        with tempfile.TemporaryDirectory() as tmpdir:
            run_dir = _build_run_dir(Path(tmpdir))
            audit_dir = run_dir / "_audit"
            audit_dir.mkdir()
            if with_audits:
                for i in range(1, len(MULTI_MODEL_ROWS) + 1):
                    run_id = f"r{i:02d}"
                    (audit_dir / f"{run_id}.json").write_text(
                        json.dumps(_stored_audit(run_id)), encoding="utf-8"
                    )
            args = argparse.Namespace(
                model=None,
                rubrics_module=None,
                output=run_dir,
                plugin_cache_dir=None,
                workers=1,
                reuse_findings=True,
            )
            try:
                rescan_module._rescan_locked(
                    args, run_dir, run_dir / "prompts-used.csv"
                )
            except SystemExit as exc:
                refused = str(exc)
            if not refused:
                with (run_dir / "results.csv").open() as handle:
                    rows = list(csv.DictReader(handle))
                audit = json.loads((audit_dir / "r01.json").read_text("utf-8"))
    finally:
        rescan_module.scan_and_audit = real_scan
    return rows, audit, refused


def main() -> int:
    failures = 0
    total = 0

    with tempfile.TemporaryDirectory() as tmpdir:
        results_csv = Path(tmpdir) / "results.csv"
        _write(results_csv, MULTI_MODEL_ROWS)

        # A directory built with `iacbench --append` holds several models.
        # Re-scanning keeps each row's own model.
        total += 1
        models = load_existing_models(results_csv)
        ok = models == {
            "r01": "openai/gpt-5.3-codex",
            "r02": "openai/gpt-5.3-codex",
            "r03": "google/gemini-3.6-flash",
            "r04": "qwen/qwen3-coder-next",
        }
        print(
            f"[{'PASS' if ok else 'FAIL'}] per-row models are preserved across "
            "a multi-model run directory"
        )
        if not ok:
            print(f"  got: {models!r}")
        failures += 0 if ok else 1

        # Timings survive the same round-trip; a re-scan cannot recompute them.
        total += 1
        timings = load_existing_timings(results_csv)
        ok = timings == {"r01": 8.17, "r02": 18.5, "r03": 4.2, "r04": 2.0}
        print(f"[{'PASS' if ok else 'FAIL'}] generation timings survive a re-scan")
        if not ok:
            print(f"  got: {timings!r}")
        failures += 0 if ok else 1

    # A missing results.csv yields no models, so --model is the fallback.
    with tempfile.TemporaryDirectory() as tmpdir:
        total += 1
        models = load_existing_models(Path(tmpdir) / "nonexistent.csv")
        ok = models == {}
        print(f"[{'PASS' if ok else 'FAIL'}] absent results.csv yields no models")
        if not ok:
            print(f"  got: {models!r}")
        failures += 0 if ok else 1

    # Rows with an empty model column are skipped, so the --model fallback
    # applies to them.
    with tempfile.TemporaryDirectory() as tmpdir:
        total += 1
        results_csv = Path(tmpdir) / "results.csv"
        _write(
            results_csv,
            [
                {"run_id": "r01", "model": "", "generation_seconds": "1.0"},
                {"run_id": "r02", "model": "m2", "generation_seconds": "1.0"},
            ],
        )
        models = load_existing_models(results_csv)
        ok = models == {"r02": "m2"}
        print(
            f"[{'PASS' if ok else 'FAIL'}] blank model cells fall through to "
            "the --model fallback"
        )
        if not ok:
            print(f"  got: {models!r}")
        failures += 0 if ok else 1

    # Re-scanning at --workers N produces byte-identical output to a serial
    # re-scan (issue #35). The stubbed scan_and_audit has random durations,
    # so completion order differs from row order.
    total += 1
    serial_bytes, parallel_bytes, per_row_models = _rescan_both_ways()
    ok = serial_bytes == parallel_bytes and serial_bytes is not None
    print(
        f"[{'PASS' if ok else 'FAIL'}] --workers 6 re-scan is byte-identical "
        "to a serial re-scan"
    )
    if not ok:
        print(f"  serial={serial_bytes!r}\n  parallel={parallel_bytes!r}")
    failures += 0 if ok else 1

    # A re-scan carries the collection run's generation-side record through
    # unchanged: served_by and the routing block stay as recorded.
    total += 1
    served_after, audit_after = _rescan_generation_side()
    ok = (
        served_after == ["Anthropic", "Google", "DeepInfra", "OpenAI"]
        and audit_after.get("provider") == "openrouter"
        and audit_after.get("routing") == {"served_by": "Anthropic"}
        and audit_after.get("generation") == {"done_reason": "stop", "usage": None}
        and audit_after.get("gen_error") == "timeout"
        and audit_after.get("completeness") != 99
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] a re-scan keeps served_by and the "
        "audit's generation-side fields"
    )
    if not ok:
        print(f"  served_by={served_after!r}\n  audit={audit_after!r}")
    failures += 0 if ok else 1

    # A revised dedup mapping is re-applied from the per-tool findings held
    # in the audit records. The scanners are not re-run.
    total += 1
    rows, audit_reused, refused = _rescan_reusing_findings(with_audits=True)
    ok = (
        not refused
        and [r["violations_total"] for r in rows] == ["1"] * len(MULTI_MODEL_ROWS)
        and {r["n_loc"] for r in rows} == {"17"}
        and {r["task_complete"] for r in rows} == {"2"}
        and [r["model"] for r in rows] == [r["model"] for r in MULTI_MODEL_ROWS]
        and len(audit_reused.get("merged_findings", [])) == 1
        and audit_reused.get("routing") == {"served_by": "Anthropic"}
        and audit_reused.get("completeness_audit") == {"features": {"queue": True}}
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] --reuse-findings re-merges stored "
        "findings without re-scanning"
    )
    if not ok:
        print(f"  refused={refused!r}\n  rows={rows!r}\n  audit={audit_reused!r}")
    failures += 0 if ok else 1

    # With no stored findings there is nothing to re-merge, and the re-score
    # refuses to run.
    total += 1
    _rows, _audit, refused = _rescan_reusing_findings(with_audits=False)
    ok = "r01" in refused and "audit" in refused
    print(
        f"[{'PASS' if ok else 'FAIL'}] --reuse-findings refuses a row with "
        "no stored audit record"
    )
    if not ok:
        print(f"  refused={refused!r}")
    failures += 0 if ok else 1

    # Re-merging needs no scanner, terraform or registry, so the CLI does
    # not preflight them. The provenance record says the counts came from
    # stored findings.
    total += 1
    real_which = shutil.which
    real_argv = sys.argv
    real_registry = environment_module.registry_reachable
    record: dict = {}
    code = None
    try:
        shutil.which = lambda tool: None
        environment_module.registry_reachable = lambda timeout=15: "URLError"
        with tempfile.TemporaryDirectory() as tmpdir:
            run_dir = _build_run_dir(Path(tmpdir))
            (run_dir / "_audit").mkdir()
            for i in range(1, len(MULTI_MODEL_ROWS) + 1):
                (run_dir / "_audit" / f"r{i:02d}.json").write_text(
                    json.dumps(_stored_audit(f"r{i:02d}")), encoding="utf-8"
                )
            sys.argv = ["iacbench-rescan", "--output", str(run_dir), "--reuse-findings"]
            try:
                code = rescan_main()
            except SystemExit as exc:
                code = str(exc)
            prov = run_dir / "rescan-provenance.json"
            if prov.exists():
                record = json.loads(prov.read_text(encoding="utf-8"))[-1]
    finally:
        shutil.which = real_which
        sys.argv = real_argv
        environment_module.registry_reachable = real_registry
    ok = code == 0 and record.get("mode") == "reuse-findings"
    print(
        f"[{'PASS' if ok else 'FAIL'}] iacbench-rescan --reuse-findings runs "
        "without scanners and records its mode"
    )
    if not ok:
        print(f"  exit={code!r}\n  provenance={record!r}")
    failures += 0 if ok else 1

    # Each row keeps its own model under parallel dispatch.
    total += 1
    ok = per_row_models == [
        ("r01", "openai/gpt-5.3-codex"),
        ("r02", "openai/gpt-5.3-codex"),
        ("r03", "google/gemini-3.6-flash"),
        ("r04", "qwen/qwen3-coder-next"),
    ]
    print(
        f"[{'PASS' if ok else 'FAIL'}] a parallel re-scan keeps each row's " "own model"
    )
    if not ok:
        print(f"  got: {per_row_models!r}")
    failures += 0 if ok else 1

    # A missing scanner only records a scan error and the run continues with
    # the other tool, so a whole matrix could be scanned by one tool.
    # Preflight refuses to start.
    total += 1
    real_which = shutil.which
    real_registry = environment_module.registry_reachable
    try:
        shutil.which = lambda tool: None if tool == "tfsec" else f"/usr/bin/{tool}"
        # Pin the registry check so the case does not need network access.
        environment_module.registry_reachable = lambda timeout=15: None
        missing = check_required_tools()
        aborted = False
        try:
            preflight(skip=False)
        except SystemExit:
            aborted = True
        # --skip-preflight still lets the run through.
        preflight(skip=True)
        ok = missing == ["tfsec"] and aborted
    finally:
        shutil.which = real_which
        environment_module.registry_reachable = real_registry
    print(f"[{'PASS' if ok else 'FAIL'}] preflight aborts on a missing scanner")
    if not ok:
        print(f"  missing={missing!r} aborted={aborted!r}")
    failures += 0 if ok else 1

    # The rescanner has the same guard. It overwrites an existing
    # results.csv, so a one-tool pass would replace two-tool numbers with
    # lower ones (without checkov on PATH, mean violations fell from 14.55
    # to 5.40 on identical input).
    total += 1
    real_which = shutil.which
    real_argv = sys.argv
    real_registry = environment_module.registry_reachable
    try:
        shutil.which = lambda tool: None if tool == "checkov" else f"/usr/bin/{tool}"
        environment_module.registry_reachable = lambda timeout=15: None
        sys.argv = ["iacbench-rescan", "--output", "/nonexistent-run-dir"]
        aborted = False
        try:
            rescan_main()
        except SystemExit as exc:
            # Aborts on the missing tool; preflight runs before any path
            # handling.
            aborted = "checkov" in str(exc)
        ok = aborted
    finally:
        shutil.which = real_which
        sys.argv = real_argv
        environment_module.registry_reachable = real_registry
    print(
        f"[{'PASS' if ok else 'FAIL'}] iacbench-rescan preflights before overwriting results"
    )
    failures += 0 if ok else 1

    # Issue #54. `terraform init` resolves the provider constraint over the
    # network even when the plugin is cached, so an unreachable registry
    # fails init for valid code. The row then records syntax_valid=false
    # with zero violations, which reads as a more secure configuration.
    # Three guards are tested: the detector tells an environment fault from
    # an HCL error, preflight refuses to start with the registry down, and
    # the pipeline records a mid-run fault as a scan error.
    total += 1
    registry_stderr = (
        "Error: Failed to query available provider packages\n\n"
        "Could not retrieve the list of available versions for provider\n"
        "hashicorp/aws: could not connect to registry.terraform.io: failed to\n"
        "request discovery document: Get "
        '"https://registry.terraform.io/.well-known/terraform.json": dial tcp: '
        "lookup registry.terraform.io: no such host"
    )
    # Terraform hard-wraps its error text, so a newline can fall inside the
    # phrase the detector matches on.
    detected = environment_module.environment_failure(registry_stderr)
    genuine = environment_module.environment_failure(
        'Error: Unsupported argument\n\nAn argument named "node_groups" is not '
        "expected here."
    )
    ok = detected is not None and genuine is None
    print(
        f"[{'PASS' if ok else 'FAIL'}] a registry fault is told apart from invalid HCL"
    )
    if not ok:
        print(f"  detected={detected!r} genuine={genuine!r}")
    failures += 0 if ok else 1

    # Preflight aborts on an unreachable registry, as it does on a missing
    # scanner.
    total += 1
    real_which = shutil.which
    real_registry = environment_module.registry_reachable
    try:
        shutil.which = lambda tool: f"/usr/bin/{tool}"
        environment_module.registry_reachable = lambda timeout=15: "URLError: no route"
        aborted = ""
        try:
            preflight(skip=False)
        except SystemExit as exc:
            aborted = str(exc)
        # The operator override still works.
        preflight(skip=True)
        ok = "registry.terraform.io" in aborted
    finally:
        shutil.which = real_which
        environment_module.registry_reachable = real_registry
    print(f"[{'PASS' if ok else 'FAIL'}] preflight aborts on an unreachable registry")
    if not ok:
        print(f"  aborted={aborted!r}")
    failures += 0 if ok else 1

    # The registry can go down during a run, after preflight has passed.
    # The row carries a scan error so it can be excluded.
    total += 1
    real_validate = pipeline_module.validate_terraform
    real_extract = pipeline_module.extract_terraform_code
    try:
        # Extraction validates its own candidate, so the pre-validated result
        # is absent and scan_and_audit reaches the re-validation path where
        # an environment fault surfaces.
        pipeline_module.extract_terraform_code = lambda raw: (
            'resource "aws_s3_bucket" "b" {}',
            "fenced_hcl",
            None,
        )
        pipeline_module.validate_terraform = lambda code: {
            "valid": False,
            "environment_error": r"could not connect to registry\.terraform\.io",
            "errors": ["terraform init failed: ..."],
            "init_stdout": "",
            "init_stderr": registry_stderr,
        }
        scan = pipeline_module.scan_and_audit(
            '```hcl\nresource "aws_s3_bucket" "b" {\n  bucket = "x"\n}\n```',
            "T01",
            {},
        )
        flagged = [e for e in scan["scan_errors"] if e.startswith("environment:")]
        # The row still reports syntax_valid=false; the scan error records
        # the cause.
        ok = bool(flagged) and scan["syntax_valid"] is False
    finally:
        pipeline_module.validate_terraform = real_validate
        pipeline_module.extract_terraform_code = real_extract
    print(
        f"[{'PASS' if ok else 'FAIL'}] a mid-run registry fault is recorded as a scan error"
    )
    if not ok:
        print(f"  scan_errors={scan['scan_errors']!r}")
    failures += 0 if ok else 1

    # A sustained registry outage after preflight aborts the run. A partial
    # matrix can be resumed; zero-violation rows from an outage cannot be
    # told apart from real results.
    audits: list[dict] = []

    def run_one_cell() -> str:
        """Drive process_run over a stubbed generator and scanner."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for sub in ("raw", "audit"):
                (root / sub).mkdir()
            row = runner_module.process_run(
                "r07",
                "stub",
                "stub/model",
                {
                    "task_id": "T01",
                    "prompt_level": "L1",
                    "prompt_label": "Baseline",
                    "task_complexity": "simple",
                    "task_name": "bucket",
                    "prompt_template": "make a bucket",
                },
                root / "raw",
                root / "audit",
                root,
                {},
            )
            audits.append(
                json.loads((root / "audit" / "r07.json").read_text(encoding="utf-8"))
            )
            return row

    total += 1
    real_scan = runner_module.scan_and_audit
    real_registry = environment_module.registry_reachable
    real_providers = dict(runner_module.PROVIDERS)
    try:
        runner_module.PROVIDERS["stub"] = lambda model, prompt: {
            "raw_response": "resource {}",
            "duration_seconds": 0.1,
            "error": None,
            "done_reason": "length",
            "usage": {"completion_tokens": 8192},
        }
        runner_module.scan_and_audit = lambda raw, task, exp: {
            "code": "resource {}",
            "extraction_method": "fenced_hcl",
            "syntax_valid": False,
            "failure_category": "runtime",
            "validate_errors": [],
            "validate_stdout": "",
            "validate_stderr": "",
            "tfsec_findings": [],
            "checkov_findings": [],
            "merged_findings": [],
            "counts": {
                c: 0 for c in ("ingress", "encryption", "iam", "storage", "secrets")
            }
            | {"total": 0},
            "n_loc": 1,
            "n_resources": 1,
            "completeness": 0,
            "completeness_audit": {},
            "scan_errors": ["environment: could not connect to registry"],
        }

        # Sustained outage -> abort.
        environment_module.registry_reachable = lambda timeout=15: "URLError: down"
        aborted = ""
        try:
            run_one_cell()
        except SystemExit as exc:
            aborted = str(exc)

        # Transient blip that has already cleared -> keep going.
        environment_module.registry_reachable = lambda timeout=15: None
        recovered = run_one_cell()
        ok = "unreachable" in aborted and recovered["run_id"] == "r07"
    finally:
        runner_module.scan_and_audit = real_scan
        environment_module.registry_reachable = real_registry
        runner_module.PROVIDERS.clear()
        runner_module.PROVIDERS.update(real_providers)
    print(
        f"[{'PASS' if ok else 'FAIL'}] a sustained outage aborts the run, a blip does not"
    )
    if not ok:
        print(f"  aborted={aborted!r}")
    failures += 0 if ok else 1

    # The audit keeps the stop reason and token usage. A response cut off at
    # the token limit scans as truncated Terraform; done_reason tells it
    # apart from a model that stopped on its own.
    total += 1
    ok = bool(audits) and audits[-1].get("generation") == {
        "done_reason": "length",
        "usage": {"completion_tokens": 8192},
    }
    print(f"[{'PASS' if ok else 'FAIL'}] the audit records done_reason and usage")
    if not ok:
        print(f"  audit={audits[-1] if audits else None!r}")
    failures += 0 if ok else 1

    # --- credential and generation faults (same bias shape as #54) ---

    # A missing key makes every generation return empty, which scans as
    # syntax_valid=false with zero violations. Preflight refuses to start.
    total += 1
    saved_key = os.environ.pop("OPENROUTER_API_KEY", None)
    aborted = ""
    try:
        runner_module.preflight(skip=False, provider="openrouter")
    except SystemExit as exc:
        aborted = str(exc)
    finally:
        if saved_key is not None:
            os.environ["OPENROUTER_API_KEY"] = saved_key
    ok = "OPENROUTER_API_KEY is not set" in aborted
    print(f"[{'PASS' if ok else 'FAIL'}] preflight aborts when the API key is missing")
    if not ok:
        print(f"  aborted={aborted!r}")
    failures += 0 if ok else 1

    # A rejected key or unknown slug affects every remaining row and cannot
    # be waited out. A 429 or 5xx is the provider's capacity at that moment
    # and is retried. The classification decides whether to retry; a fault
    # that outlasts the attempt budget stops the run.
    total += 1
    fatal_statuses = (400, 401, 403, 404)
    retryable_statuses = (408, 429, 500, 502, 503, 504)
    ok = all(not backoff_module.is_retryable_status(s) for s in fatal_statuses) and all(
        backoff_module.is_retryable_status(s) for s in retryable_statuses
    )
    # 402 is insufficient credits, which waiting cannot fix, except for
    # OpenRouter's in-flight budget, which frees up on its own.
    ok = ok and not backoff_module.is_retryable_status(402)
    ok = ok and backoff_module.is_retryable_status(
        402, {"error": {"metadata": {"limit_source": "openrouter_in_flight_budget"}}}
    )
    transport = ("openrouter error: i/o timeout", "openrouter error: connection reset")
    ok = ok and all(backoff_module.is_retryable_transport(m) for m in transport)
    ok = ok and not backoff_module.is_retryable_transport(
        "OPENROUTER_API_KEY is not set"
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] retryable provider faults are told apart "
        "from fatal ones"
    )
    failures += 0 if ok else 1

    # .env reaches os.environ, an explicit export wins, and a blank value is
    # skipped.
    total += 1
    with tempfile.TemporaryDirectory() as tmpdir:
        env_file = Path(tmpdir) / ".env"
        env_file.write_text(
            "DOTENV_FRESH=loaded\nDOTENV_HELD=from-file\nDOTENV_BLANK=\n",
            encoding="utf-8",
        )
        for name in ("DOTENV_FRESH", "DOTENV_BLANK"):
            os.environ.pop(name, None)
        os.environ["DOTENV_HELD"] = "from-env"
        try:
            environment_module.load_dotenv(env_file)
            ok = (
                os.environ.get("DOTENV_FRESH") == "loaded"
                and os.environ.get("DOTENV_HELD") == "from-env"
                and "DOTENV_BLANK" not in os.environ
            )
        finally:
            for name in ("DOTENV_FRESH", "DOTENV_HELD", "DOTENV_BLANK"):
                os.environ.pop(name, None)
    print(
        f"[{'PASS' if ok else 'FAIL'}] .env loads, an export wins, a blank "
        "value is skipped"
    )
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
