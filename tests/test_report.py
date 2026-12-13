"""Regression tests for report.py (report.json/html/pdf + index.html generation).

Runs on its own, without pytest:

    .venv/bin/python test_report.py

Exits 0 on success, 1 on any failure. PDF rendering (weasyprint) is tested
only if the "pdf" extra is installed; otherwise that case is skipped, as
write_report skips the PDF.
"""

from __future__ import annotations

import csv
import json
import sys
import tempfile
from pathlib import Path

from iacbench.report import REPORT_JSON, build_index, build_report_data, write_report
from iacbench.runner import CSV_COLUMNS as CSV_HEADER


def _row(run_id, model, level, total) -> dict:
    return {
        "run_id": run_id,
        "model": model,
        "prompt_level": level,
        "prompt_label": level,
        "task_id": "T01",
        "task_complexity": "simple",
        "task_description": "test task",
        "syntax_valid": "true",
        "task_complete": 2,
        "violations_total": total,
        "violations_ingress": total,
        "violations_encryption": 0,
        "violations_iam": 0,
        "violations_storage": 0,
        "violations_secrets": 0,
        "raw_output_path": f"raw/{run_id}.tf",
        "generation_seconds": 1.0,
    }


def _make_run_dir(root: Path, name: str) -> Path:
    run_dir = root / name
    run_dir.mkdir(parents=True)
    rows = [
        _row(f"r{i}", m, lvl, i)
        for i, (m, lvl) in enumerate(
            [("m1", "L1"), ("m1", "L2"), ("m2", "L1"), ("m2", "L2")] * 3
        )
    ]
    with (run_dir / "results.csv").open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=CSV_HEADER)
        w.writeheader()
        w.writerows(rows)
    return run_dir


def main() -> int:
    failures = 0
    total = 0

    with tempfile.TemporaryDirectory() as tmpdir:
        root = Path(tmpdir)
        run_dir = _make_run_dir(root, "output_a")

        # Case 1: build_report_data assembles JSON-serialisable output.
        total += 1
        data = build_report_data(run_dir)
        try:
            json.dumps(data, default=str)
            ok = True
        except TypeError as exc:
            ok = False
            print(f"  json.dumps failed: {exc}")
        print(
            f"[{'PASS' if ok else 'FAIL'}] build_report_data output is JSON-serialisable"
        )
        failures += 0 if ok else 1

        # Case 2: write_report produces report.json + report.html (pdf optional).
        total += 1
        written = write_report(run_dir, make_pdf=False)
        ok = (
            "json" in written
            and written["json"].exists()
            and "html" in written
            and written["html"].exists()
            and "pdf" not in written
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] write_report(make_pdf=False) writes json+html only"
        )
        if not ok:
            print(f"  got: {written!r}")
        failures += 0 if ok else 1

        # Case 3: report.json round-trips with numpy-derived values intact
        # (bool/float from pandas/scipy are not stringified).
        total += 1
        report_json = json.loads((run_dir / REPORT_JSON).read_text())
        vt = next(
            o for o in report_json["outcomes"] if o["outcome"] == "violations_total"
        )
        posthoc_ok = True
        if "posthoc" in vt:
            for factor_result in vt["posthoc"].values():
                for pair in factor_result.get("pairs") or []:
                    reject = pair.get("reject")
                    if reject is not None and not isinstance(reject, (bool, str)):
                        posthoc_ok = False
        print(
            f"[{'PASS' if posthoc_ok else 'FAIL'}] posthoc pair fields are plain JSON types"
        )
        failures += 0 if posthoc_ok else 1

        # Case 4: report.html embeds the run directory name and outcome names.
        total += 1
        html = (run_dir / "report.html").read_text()
        ok = "output_a" in html and "violations_total" in html
        print(
            f"[{'PASS' if ok else 'FAIL'}] report.html contains run metadata and outcomes"
        )
        failures += 0 if ok else 1

        # Case 4b: CSV-derived fields (model, prompt_label, task_description)
        # are HTML-escaped in report.html. select_autoescape(["html"]) does
        # not match the "*.html.j2" template filenames (it checks the name's
        # suffix), so render_html and build_index pass autoescape=True.
        total += 1
        xss_dir = root / "output_xss"
        xss_dir.mkdir()
        payload = "<script>alert(1)</script>"
        rows = [
            _row("r1", payload, "L1", 1),
            _row("r2", payload, "L2", 2),
            _row("r3", "m2", "L1", 3),
            _row("r4", "m2", "L2", 4),
        ]
        with (xss_dir / "results.csv").open("w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=CSV_HEADER)
            w.writeheader()
            w.writerows(rows)
        write_report(xss_dir, make_pdf=False)
        xss_html = (xss_dir / "report.html").read_text()
        ok = payload not in xss_html and "&lt;script&gt;" in xss_html
        print(
            f"[{'PASS' if ok else 'FAIL'}] CSV-derived model name is HTML-escaped in report.html"
        )
        if not ok:
            print(f"  raw payload present: {payload in xss_html}")
        failures += 0 if ok else 1

        # Case 5: build_index lists every run directory that has a report.json,
        # and ignores directories that don't.
        total += 1
        (root / "not_a_run").mkdir()
        _make_run_dir(root, "output_b")
        write_report(root / "output_b", make_pdf=False)
        index_path = build_index(root)
        index_html = index_path.read_text()
        ok = (
            "output_a" in index_html
            and "output_b" in index_html
            and "not_a_run" not in index_html
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] build_index lists only directories with a report.json"
        )
        failures += 0 if ok else 1

        # Case 5b: index.html.j2 escapes run.dir. The test renders the template
        # directly: < and > are legal in POSIX filenames but awkward to
        # round-trip through a test harness. Same autoescape check as 4b, for
        # the index template.
        total += 1
        from jinja2 import Environment, PackageLoader

        env = Environment(loader=PackageLoader("iacbench"), autoescape=True)
        rendered = env.get_template("index.html.j2").render(
            runs=[{"dir": "<b>bold</b>", "n_rows": 1, "models": ["m1"]}]
        )
        ok = "<b>bold</b>" not in rendered and "&lt;b&gt;bold&lt;/b&gt;" in rendered
        print(
            f"[{'PASS' if ok else 'FAIL'}] run directory name is HTML-escaped in index.html"
        )
        failures += 0 if ok else 1

        # Case 5c: the significance asterisk has a legend that states the
        # alpha in use (see #30: some papers use */**/*** for .05/.01/.001).
        total += 1
        report_html = (run_dir / "report.html").read_text()
        ok = "stats-legend" in report_html and "p &lt; 0.05" in report_html
        print(
            f"[{'PASS' if ok else 'FAIL'}] report.html defines what the "
            "significance asterisk means"
        )
        if not ok:
            print(f"  stats-legend present: {'stats-legend' in report_html}")
        failures += 0 if ok else 1

        # Case 5d: alpha is also recorded in report.json.
        total += 1
        ok = report_json.get("alpha") == 0.05
        print(f"[{'PASS' if ok else 'FAIL'}] report.json records the alpha level")
        if not ok:
            print(f"  got: {report_json.get('alpha')!r}")
        failures += 0 if ok else 1

        # Case 5e: the legend follows the alpha in the report data.
        total += 1
        alpha_env = Environment(loader=PackageLoader("iacbench"), autoescape=True)
        rendered_alpha = alpha_env.get_template("report.html.j2").render(
            report={
                "run_directory": "x",
                "n_rows": 1,
                "models": ["m1"],
                "prompt_levels": ["L1"],
                "alpha": 0.01,
                "descriptive": {"cells": []},
                "outcomes": [],
            },
            max_violation_mean=1,
        )
        ok = "p &lt; 0.01" in rendered_alpha
        print(f"[{'PASS' if ok else 'FAIL'}] the legend reflects a non-default alpha")
        if not ok:
            print("  '0.01' not found in the rendered legend")
        failures += 0 if ok else 1

        # Case 6: PDF rendering, only if weasyprint is installed.
        total += 1
        try:
            import weasyprint  # noqa: F401
        except ImportError:
            print("[SKIP] report.pdf rendering (weasyprint not installed)")
            total -= 1
        else:
            written = write_report(run_dir, make_pdf=True)
            ok = (
                "pdf" in written
                and written["pdf"].exists()
                and written["pdf"].stat().st_size > 0
            )
            print(
                f"[{'PASS' if ok else 'FAIL'}] write_report(make_pdf=True) writes a non-empty report.pdf"
            )
            failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
