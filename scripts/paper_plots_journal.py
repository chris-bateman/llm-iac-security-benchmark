"""Draw the journal paper's three figures, Fig1 to Fig3, from one run directory.

The figures are the ones paper_plots.py draws, from the same results.csv,
restyled for the journal:

- a sans-serif face (Liberation Sans, metrically identical to Arial), since
  the journal asks for Helvetica or Arial in artwork;
- TrueType (Type 42) embedding, so the font is embedded whole;
- drawn at the journal's text width (372 pt), so the lettering prints at
  its stated size;
- named Fig1.pdf to Fig3.pdf.

The plotted values are printed, exactly as paper_plots.py prints them, so
they can be checked against the paper's tables. Nothing is re-scanned.

Usage:
    .venv/bin/python scripts/paper_plots_journal.py --run results/<run-dir> \\
        --out <dir> [--font-dir /usr/share/fonts/truetype/liberation]
"""

from __future__ import annotations

import argparse
import shutil
import tempfile
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib import font_manager

import paper_plots
from paper_figures import load

# The file paper_plots.py writes for each figure, in the order the paper
# cites them.
NAMES = {
    "fig-4-1-density-by-level.pdf": "Fig1.pdf",
    "fig-4-2-three-measures.pdf": "Fig2.pdf",
    "fig-4-3-density-by-model.pdf": "Fig3.pdf",
}


def style(font_dir: Path) -> None:
    for face in ("Regular", "Bold", "Italic", "BoldItalic"):
        font_manager.fontManager.addfont(str(font_dir / f"LiberationSans-{face}.ttf"))
    plt.rcParams.update(
        {
            "font.family": "sans-serif",
            "font.sans-serif": ["Liberation Sans"],
            "font.size": 9,
            "axes.spines.top": False,
            "axes.spines.right": False,
            "pdf.fonttype": 42,
        }
    )


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--run", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument(
        "--font-dir", type=Path, default=Path("/usr/share/fonts/truetype/liberation")
    )
    args = p.parse_args()

    style(args.font_dir)
    paper_plots.WIDTH_IN = 372 / 72.27  # the journal class's \textwidth, in inches
    df, _ = load(args.run)
    valid = df[df.syntax_valid]
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for draw in (
            paper_plots.figure_density,
            paper_plots.figure_measures,
            paper_plots.figure_models,
        ):
            print("\n".join(draw(valid, Path(tmp))), end="\n\n")
        for src, dst in NAMES.items():
            shutil.copy(Path(tmp) / src, args.out / dst)
    print(f"wrote {', '.join(NAMES.values())} to {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
