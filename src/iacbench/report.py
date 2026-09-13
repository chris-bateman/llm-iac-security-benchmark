"""Assemble and render a benchmark report from results.csv.

Produces three artefacts inside a results run directory:
    report.json   raw descriptive + inferential statistics (analysis.py
                  output), machine-readable
    report.html   self-contained static HTML page (charts + tables) for
                  browsing in the results viewer (see server.py)
    report.pdf    the same report rendered to PDF via WeasyPrint
                  (requires the "pdf" extra; skipped with a warning if
                  weasyprint isn't installed)

Usage:
    iacbench-report --output results/run1
    iacbench-report --output results/run1 --no-pdf --build-index
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path
from typing import Any

from jinja2 import Environment, PackageLoader

from iacbench.analysis import run_analysis

REPORT_JSON = "report.json"
REPORT_HTML = "report.html"
REPORT_PDF = "report.pdf"
INDEX_HTML = "index.html"


def _json_default(obj: Any) -> Any:
    """json.dumps default= hook for numpy scalars returned by pandas/scipy."""
    if hasattr(obj, "item"):  # numpy scalar (float64, bool_, int64, ...)
        return obj.item()
    return str(obj)


def build_report_data(output_dir: Path) -> dict[str, Any]:
    """Load results.csv from *output_dir* and run the full analysis pipeline."""
    results_csv = output_dir / "results.csv"
    if not results_csv.exists():
        raise SystemExit(f"no results.csv found in {output_dir}")

    with results_csv.open() as f:
        raw_rows = list(csv.DictReader(f))

    analysis = run_analysis(results_csv)
    analysis["run_directory"] = output_dir.name
    analysis["raw_rows"] = raw_rows
    return analysis


def render_html(data: dict[str, Any]) -> str:
    """Render report.html.j2 against the analysis data returned by build_report_data."""
    # autoescape=True (not select_autoescape) because select_autoescape
    # sniffs the *template filename* extension, and our templates end in
    # .j2, not .html -- it would silently disable escaping for CSV-derived
    # fields (model, task_description, run_directory, ...) rendered below.
    env = Environment(loader=PackageLoader("iacbench"), autoescape=True)
    template = env.get_template("report.html.j2")
    means = [
        cell["violations_total_mean"]
        for cell in data["descriptive"]["cells"]
        if cell.get("violations_total_mean") is not None
    ]
    max_violation_mean = max(means) if means else None
    return template.render(report=data, max_violation_mean=max_violation_mean)


def write_report(output_dir: Path, *, make_pdf: bool = True) -> dict[str, Path]:
    """Write report.json and report.html (and report.pdf if requested) into output_dir.

    Args:
        output_dir: Results directory containing results.csv.
        make_pdf: Also render report.pdf via WeasyPrint, if installed.

    Returns:
        Dict mapping "json"/"html"/"pdf" to the paths actually written.
    """
    data = build_report_data(output_dir)

    json_path = output_dir / REPORT_JSON
    json_path.write_text(
        json.dumps(data, indent=2, default=_json_default), encoding="utf-8"
    )

    html = render_html(data)
    html_path = output_dir / REPORT_HTML
    html_path.write_text(html, encoding="utf-8")

    written = {"json": json_path, "html": html_path}

    if make_pdf:
        try:
            # pylint: disable-next=import-outside-toplevel
            from weasyprint import HTML  # optional "pdf" extra
        except ImportError:
            print(
                "weasyprint not installed — skipping report.pdf "
                "(install with: pip install -e '.[pdf]')",
                file=sys.stderr,
            )
        else:
            pdf_path = output_dir / REPORT_PDF
            HTML(string=html, base_url=str(output_dir)).write_pdf(pdf_path)
            written["pdf"] = pdf_path

    return written


def build_index(results_root: Path) -> Path:
    """Scan results_root for immediate subdirectories containing report.json,
    and write an index.html listing them (see server.py for the live viewer).
    """
    runs = []
    for child in sorted(results_root.iterdir()):
        report_json = child / REPORT_JSON
        if not child.is_dir() or not report_json.exists():
            continue
        data = json.loads(report_json.read_text(encoding="utf-8"))
        runs.append(
            {
                "dir": child.name,
                "n_rows": data.get("n_rows", 0),
                "models": data.get("models", []),
                "prompt_levels": data.get("prompt_levels", []),
            }
        )

    env = Environment(loader=PackageLoader("iacbench"), autoescape=True)
    html = env.get_template("index.html.j2").render(runs=runs)
    index_path = results_root / INDEX_HTML
    index_path.write_text(html, encoding="utf-8")
    return index_path


def main() -> int:
    """Entry point for the `iacbench-report` console script."""
    p = argparse.ArgumentParser(
        description="Generate a report (JSON + HTML + PDF) from results.csv."
    )
    p.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Results directory containing results.csv (e.g. results/run1)",
    )
    p.add_argument("--no-pdf", action="store_true", help="Skip PDF rendering")
    p.add_argument(
        "--build-index",
        action="store_true",
        help="Also (re)write index.html in --output's parent directory, "
        "listing every sibling run directory with a report.json",
    )
    args = p.parse_args()

    written = write_report(args.output, make_pdf=not args.no_pdf)
    for kind, path in written.items():
        print(f"wrote {kind}: {path}")

    if args.build_index:
        index_path = build_index(args.output.resolve().parent)
        print(f"wrote index: {index_path}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
