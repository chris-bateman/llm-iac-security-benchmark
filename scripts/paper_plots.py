"""Draw the dissertation's figures from one run directory.

Each figure plots values that a table in Chapter 4 also reports, computed
the same way as in paper_figures.py, and the script prints every plotted
value so the figure can be checked against its table. It reads results.csv
only; nothing is re-scanned and no model is called.

Usage:
    .venv/bin/python scripts/paper_plots.py --run results/<run-dir> \\
        --out <dissertation>/figures

Figure 4.1  density by prompt level (Table 4.3)
Figure 4.2  the level means under three measures, relative to baseline
            (Table 4.6)
Figure 4.3  density by prompt level for each model (Table 4.7)
"""

from __future__ import annotations

import argparse
from pathlib import Path

import matplotlib

matplotlib.use("pdf")
import matplotlib.pyplot as plt  # noqa: E402  pylint: disable=wrong-import-position
import numpy as np  # noqa: E402  pylint: disable=wrong-import-position
import pandas as pd  # noqa: E402  pylint: disable=wrong-import-position
from matplotlib import font_manager  # noqa: E402  pylint: disable=wrong-import-position

from paper_figures import (
    LEVELS,
    MODELS,
    load,
)  # noqa: E402  pylint: disable=wrong-import-position

LABELS = {
    "L1": "L1\nBaseline",
    "L2": "L2\nSecurity-explicit",
    "L3": "L3\nBusiness-unique",
    "L4": "L4\nVerbose-neutral",
}
# The dissertation's text face, so the figures match the page. Falls back to
# matplotlib's serif if fonts-texgyre is not installed.
TERMES = Path("/usr/share/texmf/fonts/opentype/public/tex-gyre")
# The text block is 150 mm wide (A4 with 35 mm and 25 mm margins).
WIDTH_IN = 150 / 25.4
# Okabe-Ito, which stays distinguishable in greyscale when paired with
# distinct markers.
PALETTE = ["#0072B2", "#D55E00", "#009E73", "#CC79A7", "#E69F00"]
MARKERS = ["o", "s", "^", "D", "v"]


def _style() -> None:
    for face in ("regular", "bold", "italic", "bolditalic"):
        path = TERMES / f"texgyretermes-{face}.otf"
        if path.exists():
            font_manager.fontManager.addfont(str(path))
    plt.rcParams.update(
        {
            "font.family": "serif",
            "font.serif": ["TeX Gyre Termes", "DejaVu Serif"],
            "font.size": 10,
            "axes.spines.top": False,
            "axes.spines.right": False,
            # TeX Gyre Termes is CFF-flavoured OpenType, which matplotlib can
            # embed only as Type 3; Type 42 writes it as TrueType and PDF
            # readers report a font-type mismatch.
            "pdf.fonttype": 3,
        }
    )


def _measures(valid: pd.DataFrame) -> pd.DataFrame:
    """Per-configuration density, raw count and count per declared resource,
    as paper_figures.section_measures defines them."""
    v = valid.copy()
    res = pd.to_numeric(v.n_resources, errors="coerce")
    v["per_resource"] = v.violations_total / res.where(res > 0)
    return v


def figure_density(valid: pd.DataFrame, out: Path) -> list[str]:
    """Figure 4.1: each configuration's density, with the level's median,
    interquartile range and mean."""
    rng = np.random.default_rng(0)
    fig, ax = plt.subplots(figsize=(WIDTH_IN, 3.4))
    groups = [valid[valid.prompt_level == lv].violations_per_kloc for lv in LEVELS]
    ax.boxplot(
        groups,
        positions=range(len(LEVELS)),
        widths=0.5,
        showfliers=False,
        whis=(0, 100),
        medianprops={"color": "black"},
        boxprops={"color": "0.35"},
        whiskerprops={"color": "0.35"},
        capprops={"color": "0.35"},
    )
    lines = []
    for i, (lv, g) in enumerate(zip(LEVELS, groups)):
        x = i + rng.uniform(-0.18, 0.18, len(g))
        ax.scatter(x, g, s=9, color="0.55", alpha=0.6, linewidths=0, zorder=2)
        ax.scatter([i], [g.mean()], marker="D", s=30, color="black", zorder=3)
        # Beside the box, clear of the jittered points.
        ax.text(
            i + 0.29,
            g.mean(),
            f"mean {g.mean():.1f}",
            va="center",
            fontsize=9,
            bbox={"facecolor": "white", "edgecolor": "none", "pad": 1},
        )
        lines.append(
            f"{lv}: n {len(g)}, mean {g.mean():.1f}, median {g.median():.1f}, "
            f"IQR {g.quantile(0.25):.1f}–{g.quantile(0.75):.1f}, max {g.max():.1f}"
        )
    ax.set_xticks(
        range(len(LEVELS)),
        [f"{LABELS[lv]}\n(n = {len(g)})" for lv, g in zip(LEVELS, groups)],
    )
    ax.set_ylabel("Violations per KLOC")
    ax.set_ylim(bottom=0)
    fig.tight_layout()
    fig.savefig(out / "fig-4-1-density-by-level.pdf")
    plt.close(fig)
    return ["Figure 4.1 (density by level):", *lines]


def figure_measures(valid: pd.DataFrame, out: Path) -> list[str]:
    """Figure 4.2: each level's mean under the three measures, as a
    percentage of the baseline mean."""
    v = _measures(valid)
    series = [
        ("violations_per_kloc", "Per KLOC", "-", "o"),
        ("violations_total", "Raw count", "--", "s"),
        ("per_resource", "Per declared resource", ":", "^"),
    ]
    fig, ax = plt.subplots(figsize=(WIDTH_IN, 3.0))
    ax.axhline(100, color="0.75", linewidth=0.8, zorder=0)
    lines = ["Figure 4.2 (mean as % of L1):"]
    for (col, label, style, marker), colour in zip(series, PALETTE):
        m = v.groupby("prompt_level")[col].mean()
        rel = [100 * m[lv] / m["L1"] for lv in LEVELS]
        ax.plot(
            range(len(LEVELS)),
            rel,
            linestyle=style,
            marker=marker,
            color=colour,
            label=label,
        )
        lines.append(
            f"{label}: "
            + ", ".join(f"{lv} {m[lv]:.2f} ({r:.0f}%)" for lv, r in zip(LEVELS, rel))
        )
    ax.set_xticks(range(len(LEVELS)), [LABELS[lv] for lv in LEVELS])
    ax.set_ylabel("Mean, as % of baseline")
    ax.set_ylim(0, 115)
    ax.legend(frameon=False, loc="lower left")
    fig.tight_layout()
    fig.savefig(out / "fig-4-2-three-measures.pdf")
    plt.close(fig)
    return lines


def figure_models(valid: pd.DataFrame, out: Path) -> list[str]:
    """Figure 4.3: mean density by level for each model, with the pooled
    mean. Models with a cell of fewer than five configurations are dashed."""
    fig, ax = plt.subplots(figsize=(WIDTH_IN, 4.4))
    lines = ["Figure 4.3 (mean density by model and level):"]
    for (model, name), colour, marker in zip(MODELS, PALETTE, MARKERS):
        g = valid[valid.model == model].groupby("prompt_level").violations_per_kloc
        m, n = g.mean(), g.size()
        small = int(n.min()) < 5
        ax.plot(
            range(len(LEVELS)),
            [m[lv] for lv in LEVELS],
            linestyle="--" if small else "-",
            marker=marker,
            color=colour,
            label=f"{name} (n = {', '.join(str(n[lv]) for lv in LEVELS)})",
        )
        lines.append(
            f"{name}: " + ", ".join(f"{lv} {m[lv]:.1f} (n {n[lv]})" for lv in LEVELS)
        )
    pooled = valid.groupby("prompt_level").violations_per_kloc.mean()
    ax.plot(
        range(len(LEVELS)),
        [pooled[lv] for lv in LEVELS],
        color="black",
        linewidth=2.2,
        label="All models",
    )
    lines.append("All models: " + ", ".join(f"{lv} {pooled[lv]:.1f}" for lv in LEVELS))
    ax.set_xticks(range(len(LEVELS)), [LABELS[lv] for lv in LEVELS])
    ax.set_ylabel("Mean violations per KLOC")
    ax.set_ylim(bottom=0)
    ax.legend(
        frameon=False,
        fontsize=8.5,
        ncols=2,
        loc="upper center",
        bbox_to_anchor=(0.5, -0.2),
    )
    fig.tight_layout()
    fig.savefig(out / "fig-4-3-density-by-model.pdf")
    plt.close(fig)
    return lines


def main() -> int:
    """Draw every figure for one run and print the values plotted."""
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--run", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    _style()
    df, _ = load(args.run)
    valid = df[df.syntax_valid]
    for draw in (figure_density, figure_measures, figure_models):
        print("\n".join(draw(valid, args.out)), end="\n\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
