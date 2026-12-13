"""Statistical analysis layer over results.csv.

Treats ``model`` and ``prompt_level`` as crossed factors and tests their
effect (main effects + interaction) on each numeric outcome column
produced by the runner (``violations_total`` and the five per-category
violation counts, plus ``task_complete``).

Only ``syntax_valid == true`` rows are analysed for violation outcomes. A
run that failed to compile records zero violations because nothing could
be scanned (see runner.py).

For each outcome:

1. Check ANOVA assumptions per cell (model x prompt_level combination):
   Shapiro-Wilk for normality (skipped for cells with < 3 observations,
   since the test requires at least 3), Levene's test for homogeneity
   of variance across all cells.
2. If both assumptions hold (p >= 0.05), run a two-way ANOVA (Type II
   sum of squares, appropriate for unbalanced designs) via statsmodels,
   and report partial eta-squared as the effect size.
3. Otherwise fall back to Kruskal-Wallis (non-parametric, one-way) run
   separately across model groups and across prompt_level groups, since
   there is no widely-used non-parametric two-way interaction test.
4. For any significant result (p < 0.05), run the matching post-hoc
   pairwise comparison: Tukey's HSD after ANOVA, Dunn's test (Bonferroni
   corrected) after Kruskal-Wallis.

References consulted: scipy.stats (kruskal, shapiro, levene, f_oneway),
statsmodels.stats.anova.anova_lm / stats.multicomp.pairwise_tukeyhsd,
scikit-posthocs.posthoc_dunn.
"""

from __future__ import annotations

import itertools
import warnings
from pathlib import Path
from typing import Any, Sequence

import pandas as pd
from scipy import stats as scipy_stats
from statsmodels.formula.api import ols
from statsmodels.stats.anova import anova_lm
from statsmodels.stats.multicomp import pairwise_tukeyhsd
from statsmodels.tools.sm_exceptions import ValueWarning

import scikit_posthocs as sp

ALPHA = 0.05
MIN_SHAPIRO_N = 3
# Levene needs at least 3 observations in a cell; at n=2 the cell's absolute
# deviations are equal by construction.
MIN_LEVENE_N = 3

CATEGORY_COLUMNS = [
    "violations_ingress",
    "violations_encryption",
    "violations_iam",
    "violations_storage",
    "violations_secrets",
]

# Per-category densities, derived alongside violations_per_kloc: violations
# per KLOC computed per configuration, then averaged over configurations
# (summed violations are not pooled over summed LOC). This matches the
# significance tests, which treat each configuration as one observation.
CATEGORY_DENSITY_COLUMNS = [f"{c}_per_kloc" for c in CATEGORY_COLUMNS]

OUTCOME_COLUMNS = [
    "violations_total",
    *CATEGORY_COLUMNS,
    "violations_per_kloc",
    *CATEGORY_DENSITY_COLUMNS,
    "task_complete",
]

FACTORS = ["model", "prompt_level"]


def load_results(results_csv: Path) -> pd.DataFrame:
    """Load results.csv, coercing outcome columns to numeric.

    ``violations_per_kloc`` is derived here from two recorded columns, so
    older result sets (collected before ``n_loc`` existed) load without it.
    Elaborated prompts produce more code and so more scanner findings, which
    is why density is compared. Rahman et al. report security-smell density
    per KLOC, and Tony et al. (2025) run their significance tests on
    weakness density.
    """
    df = pd.read_csv(results_csv)
    df["syntax_valid"] = df["syntax_valid"].astype(str).str.lower() == "true"
    if "n_loc" in df.columns:
        n_loc = pd.to_numeric(df["n_loc"], errors="coerce")
        # A row with no extractable code has 0 LOC; its density is NaN and
        # it drops out of the analysis.
        kloc = n_loc.where(n_loc > 0) / 1000
        df["violations_per_kloc"] = (
            pd.to_numeric(df["violations_total"], errors="coerce") / kloc
        )
        for col in CATEGORY_COLUMNS:
            if col in df.columns:
                df[f"{col}_per_kloc"] = pd.to_numeric(df[col], errors="coerce") / kloc
    for col in OUTCOME_COLUMNS:
        if col in df.columns:
            df[col] = pd.to_numeric(df[col], errors="coerce")
    return df


def _cell_groups(df: pd.DataFrame, outcome: str) -> list[pd.Series]:
    return [
        g[outcome].dropna()
        for _, g in df.groupby(FACTORS, observed=True)
        if g[outcome].notna().sum() >= 2
    ]


# de Oliveira Neto et al.'s survey of 5,196 empirical software engineering
# papers reports that parametric tests are "surprisingly robust against lack
# of normality and equal variances ... with two important exceptions: one-
# tailed tests and tests with considerably different sample sizes for the
# different groups". Weaker models yield far fewer syntactically valid runs
# than stronger ones, so cell sizes differ. The max/min cell ratio is
# recorded with the assumption tests and named as the fallback reason when
# it applies (issue #48).
IMBALANCE_RATIO = 2.0


def cell_balance(df: pd.DataFrame, outcome: str) -> dict[str, Any]:
    """Per-cell usable-observation counts and how unequal they are.

    Used for the fallback reason; it does not gate the parametric branch.
    """
    clean = df[["model", "prompt_level", outcome]].dropna()
    counts = [
        {"model": model, "prompt_level": level, "n": int(len(g))}
        for (model, level), g in clean.groupby(FACTORS, observed=True)
    ]
    missing = empty_cells(df, outcome)
    sizes = [c["n"] for c in counts]
    smallest = min(sizes) if sizes else 0
    largest = max(sizes) if sizes else 0
    # An empty cell is infinite imbalance, so there is no ratio.
    ratio = None if not smallest or missing else largest / smallest
    return {
        "per_cell_n": sorted(counts, key=lambda c: (c["model"], c["prompt_level"])),
        "empty_cells": [{"model": m, "prompt_level": lvl} for m, lvl in missing],
        "smallest_cell": smallest,
        "largest_cell": largest,
        "max_min_ratio": ratio,
        "imbalanced": bool(missing) or (ratio is not None and ratio >= IMBALANCE_RATIO),
    }


def _fallback_reason(
    normal: bool, equal_variance: bool, balance: dict[str, Any]
) -> str | None:
    """Why the non-parametric branch was taken.

    Imbalance is named first when present, since ANOVA is robust to modest
    non-normality but not to unequal cell sizes (issue #48).
    """
    if normal and equal_variance:
        return None
    if balance["imbalanced"]:
        if balance["empty_cells"]:
            return (
                f"cell imbalance: {len(balance['empty_cells'])} empty "
                f"(model, prompt_level) cell(s); the crossed design is "
                "incomplete"
            )
        return (
            f"cell imbalance: largest cell n={balance['largest_cell']} vs "
            f"smallest n={balance['smallest_cell']} "
            f"(ratio {balance['max_min_ratio']:.1f})"
        )
    if not equal_variance:
        return "unequal variance across cells (Levene p < 0.05)"
    return "non-normal residuals in at least one cell (Shapiro-Wilk p < 0.05)"


def check_assumptions(df: pd.DataFrame, outcome: str) -> dict[str, Any]:
    """Per-cell Shapiro-Wilk + Levene across cells for one outcome column."""
    cells = _cell_groups(df, outcome)
    shapiro_results = []
    for (model, level), g in df.groupby(FACTORS, observed=True):
        vals = g[outcome].dropna()
        if len(vals) < MIN_SHAPIRO_N:
            continue
        if vals.nunique() < 2:
            # Constant data: Shapiro-Wilk is undefined/degenerate.
            continue
        with warnings.catch_warnings():
            warnings.simplefilter("error", RuntimeWarning)
            try:
                stat, p = scipy_stats.shapiro(vals)
            except RuntimeWarning:
                continue
        shapiro_results.append(
            {
                "model": model,
                "prompt_level": level,
                "n": int(len(vals)),
                "statistic": float(stat),
                "p_value": float(p),
            }
        )

    normal = (
        all(r["p_value"] >= ALPHA for r in shapiro_results)
        if shapiro_results
        else False
    )

    levene_p = None
    equal_variance = False
    # Levene's test is an ANOVA on each observation's absolute deviation
    # from its cell centre. At n=2 both deviations equal half the cell's
    # range, the within-cell variance is zero, and the statistic reaches
    # ~1e34 (p ~1e-256). scipy neither warns nor raises, so cells below
    # MIN_LEVENE_N are filtered out first. Seen on validate_pinned_20260913,
    # where every cell held 2 observations.
    usable = [c for c in cells if len(c) >= MIN_LEVENE_N]
    if len(usable) >= 2:
        with warnings.catch_warnings():
            warnings.simplefilter("error", RuntimeWarning)
            try:
                stat, p = scipy_stats.levene(*usable, center="median")
                levene_p = float(p)
                equal_variance = p >= ALPHA
            except RuntimeWarning:
                levene_p = None
                equal_variance = False

    balance = cell_balance(df, outcome)
    return {
        "shapiro_per_cell": shapiro_results,
        "shapiro_all_normal": normal,
        "levene_p_value": levene_p,
        "levene_equal_variance": equal_variance,
        "parametric_ok": normal and equal_variance,
        "cell_balance": balance,
        "fallback_reason": _fallback_reason(normal, equal_variance, balance),
    }


def empty_cells(df: pd.DataFrame, outcome: str) -> list[tuple[str, str]]:
    """(model, prompt_level) combinations with no usable observations.

    A crossed design missing a cell cannot estimate the full interaction:
    the design matrix is rank-deficient, statsmodels drops a column, and
    anova_lm still reports the nominal degrees of freedom, so the F
    statistic is referenced against the wrong distribution.
    """
    clean = df[["model", "prompt_level", outcome]].dropna()
    present = set(
        map(tuple, clean[["model", "prompt_level"]].drop_duplicates().to_numpy())
    )
    return sorted(
        (m, lvl)
        for m in df["model"].unique()
        for lvl in df["prompt_level"].unique()
        if (m, lvl) not in present
    )


def two_way_anova(df: pd.DataFrame, outcome: str) -> dict[str, Any]:
    """Two-way ANOVA (Type II SS) with partial eta-squared effect sizes.

    ``model`` and ``prompt_level`` are crossed; ``task_id`` enters as an
    additive blocking term when the frame carries it and has at least two
    tasks. The same tasks are generated under every (model, prompt)
    condition, and leaving task variance in the residual inflates the error
    term. On the 12-task pilot, adding the block moved R^2 from 0.106 to
    0.659 and the model effect from p=0.855 to p=0.023.

    When a (model, prompt_level) cell is empty the interaction is only
    partially estimable. The fit still runs, the returned dict carries
    ``rank_deficient`` and the interaction term is marked
    ``estimable: False``.
    """
    cols = ["model", "prompt_level", outcome]
    blocked = "task_id" in df.columns and df["task_id"].nunique() >= 2
    if blocked:
        cols.append("task_id")
    clean = df[cols].dropna()
    missing = empty_cells(df, outcome)

    with warnings.catch_warnings():
        # statsmodels emits ValueWarning for the rank deficiency an empty
        # cell causes; it is reported structurally below instead.
        warnings.simplefilter("ignore", ValueWarning)
        formula = f"{outcome} ~ C(model) * C(prompt_level)"
        if blocked:
            formula += " + C(task_id)"
        model = ols(formula, data=clean).fit()
        table = anova_lm(model, typ=2)

    ss_resid = float(table.loc["Residual", "sum_sq"])
    terms = []
    for term in table.index:
        if term == "Residual":
            continue
        ss_effect = float(table.loc[term, "sum_sq"])
        partial_eta_sq = (
            ss_effect / (ss_effect + ss_resid) if (ss_effect + ss_resid) else 0.0
        )
        is_interaction = ":" in term
        terms.append(
            {
                "term": term,
                "estimable": not (is_interaction and bool(missing)),
                "sum_sq": ss_effect,
                "df": float(table.loc[term, "df"]),
                "f_statistic": float(table.loc[term, "F"]),
                "p_value": float(table.loc[term, "PR(>F)"]),
                "partial_eta_squared": partial_eta_sq,
            }
        )

    result: dict[str, Any] = {
        "method": "two_way_anova",
        "task_blocked": blocked,
        "terms": terms,
    }
    if missing:
        result["rank_deficient"] = True
        result["empty_cells"] = [
            {"model": m, "prompt_level": lvl} for m, lvl in missing
        ]
        result["note"] = (
            f"{len(missing)} (model, prompt_level) cell(s) had no usable "
            "observations, so the interaction term is only partially "
            "estimable and its degrees of freedom overstate the estimable "
            "rank. Main effects are unaffected."
        )
    return result


def tukey_posthoc(df: pd.DataFrame, outcome: str, factor: str) -> list[dict[str, Any]]:
    """Tukey's HSD pairwise comparison of *outcome* across levels of *factor*."""
    clean = df[[factor, outcome]].dropna()
    result = pairwise_tukeyhsd(endog=clean[outcome], groups=clean[factor], alpha=ALPHA)
    header, *rows = result.summary().data
    return [dict(zip(header, row)) for row in rows]


def kruskal_by_factor(
    df: pd.DataFrame, outcome: str, factor: str
) -> dict[str, Any] | None:
    """Kruskal-Wallis test of *outcome* across levels of *factor*.

    Returns None if fewer than two non-empty groups are present.
    """
    groups = [
        g[outcome].dropna()
        for _, g in df.groupby(factor, observed=True)
        if g[outcome].notna().sum() >= 1
    ]
    groups = [g for g in groups if len(g) >= 1]
    if len(groups) < 2:
        return None
    with warnings.catch_warnings():
        warnings.simplefilter("error", RuntimeWarning)
        try:
            stat, p = scipy_stats.kruskal(*groups)
        except RuntimeWarning:
            # All pooled values tie (e.g. every group is the same constant).
            return None
    n_total = sum(len(g) for g in groups)
    # Bias-corrected eta-squared for Kruskal-Wallis: eta2[H] = (H - k + 1)/(n - k).
    # Epsilon-squared is H/(N - 1) and has no bias correction. Tomczak and
    # Tomczak (2014) give both.
    eta_sq_h = (
        (stat - len(groups) + 1) / (n_total - len(groups))
        if n_total > len(groups)
        else 0.0
    )
    return {
        "method": "kruskal_wallis",
        "factor": factor,
        "h_statistic": float(stat),
        "p_value": float(p),
        # Clamped at zero: the correction is negative when H < k - 1.
        "eta_squared_h": float(max(eta_sq_h, 0.0)),
        "n_groups": len(groups),
        "n_total": int(n_total),
    }


def dunn_posthoc(
    df: pd.DataFrame, outcome: str, factor: str
) -> list[dict[str, Any]] | None:
    """Dunn's test (Bonferroni-corrected) pairwise comparison across *factor*."""
    clean = df[[factor, outcome]].dropna()
    if clean[factor].nunique() < 2:
        return None
    result = sp.posthoc_dunn(
        clean, val_col=outcome, group_col=factor, p_adjust="bonferroni"
    )
    pairs = []
    groups = list(result.columns)
    for i, a in enumerate(groups):
        for b in groups[i + 1 :]:
            pairs.append(
                {"group_a": a, "group_b": b, "p_value_adj": float(result.loc[a, b])}
            )
    return pairs


def analyse_outcome(df: pd.DataFrame, outcome: str) -> dict[str, Any]:
    """Full analysis pipeline for one outcome column."""
    valid_only = outcome != "task_complete"
    valid_rows = df[df["syntax_valid"]] if valid_only else df
    n = int(valid_rows[outcome].notna().sum())

    # Invalid runs record violations_total=0 because nothing could be
    # scanned. Averaging them in made qwen3-coder-next look like the
    # second-safest model on the pilot (2.44 mean) when 78% of its output
    # did not compile; on code that compiles it scores 11.00, level with GPT.
    # The row basis is recorded with every result (#36).
    result: dict[str, Any] = {
        "outcome": outcome,
        "n": n,
        "basis": "syntax_valid rows only" if valid_only else "all rows",
        "n_total_rows": int(len(df)),
        "n_excluded_invalid": int(len(df) - len(valid_rows)),
    }

    if (
        n < 4
        or valid_rows["model"].nunique() < 2
        or valid_rows["prompt_level"].nunique() < 2
    ):
        result["skipped"] = (
            "insufficient data for a two-factor comparison "
            "(need >= 2 levels of model and prompt_level, n >= 4)"
        )
        return result

    if valid_rows[outcome].dropna().nunique() < 2:
        # Every run scored identically (often 0). scipy's ANOVA, Kruskal and
        # Levene emit a RuntimeWarning on degenerate input.
        constant_value = valid_rows[outcome].iloc[0]
        if hasattr(constant_value, "item"):  # numpy scalar -> plain Python
            constant_value = constant_value.item()
        result["skipped"] = (
            f"no variance in {outcome} (every value is {constant_value!r})"
        )
        return result

    assumptions = check_assumptions(valid_rows, outcome)
    result["assumptions"] = assumptions

    if assumptions["parametric_ok"]:
        anova = two_way_anova(valid_rows, outcome)
        result["primary_test"] = anova
        posthoc: dict[str, Any] = {}
        for term in anova["terms"]:
            if term["p_value"] < ALPHA and term["term"] in (
                "C(model)",
                "C(prompt_level)",
            ):
                factor = "model" if term["term"] == "C(model)" else "prompt_level"
                posthoc[factor] = {
                    "method": "tukey_hsd",
                    "pairs": tukey_posthoc(valid_rows, outcome, factor),
                }
        result["posthoc"] = posthoc
    else:
        kw_model = kruskal_by_factor(valid_rows, outcome, "model")
        kw_level = kruskal_by_factor(valid_rows, outcome, "prompt_level")
        result["primary_test"] = {
            "method": "kruskal_wallis_per_factor",
            "fallback_reason": assumptions["fallback_reason"],
            "note": "no widely-adopted non-parametric two-way interaction test; "
            "each factor tested independently",
            "model": kw_model,
            "prompt_level": kw_level,
        }
        posthoc = {}
        if kw_model and kw_model["p_value"] < ALPHA:
            posthoc["model"] = {
                "method": "dunn_bonferroni",
                "pairs": dunn_posthoc(valid_rows, outcome, "model"),
            }
        if kw_level and kw_level["p_value"] < ALPHA:
            posthoc["prompt_level"] = {
                "method": "dunn_bonferroni",
                "pairs": dunn_posthoc(valid_rows, outcome, "prompt_level"),
            }
        result["posthoc"] = posthoc

    return result


def descriptive_summary(df: pd.DataFrame) -> dict[str, Any]:
    """Per (model, prompt_level) cell means/std for each outcome, plus valid rate."""
    cells = []
    for (model, level), g in df.groupby(FACTORS, observed=True):
        cell: dict[str, Any] = {
            "model": model,
            "prompt_level": level,
            "n_runs": int(len(g)),
            "syntax_valid_rate": float(g["syntax_valid"].mean()),
        }
        valid = g[g["syntax_valid"]]
        for col in OUTCOME_COLUMNS:
            if col not in g.columns:
                continue
            vals = valid[col] if col != "task_complete" else g[col]
            cell[f"{col}_mean"] = float(vals.mean()) if len(vals) else None
            cell[f"{col}_std"] = float(vals.std()) if len(vals) > 1 else None
        cells.append(cell)
    return {"cells": cells}


def wilcoxon_task_paired(
    df: pd.DataFrame,
    outcome: str = "violations_per_kloc",
    level_a: str = "L1",
    level_b: str = "L3",
) -> dict[str, Any] | None:
    """Wilcoxon signed-rank test on per-task means of *outcome*, level_a vs level_b.

    Kruskal-Wallis treats the configurations as independent, but each task
    contributes one configuration per cell, and task-mean densities span
    more than an order of magnitude (a Kruskal-Wallis test of density on
    task_id is strongly significant on the collected data). The parametric
    branch blocks on task with C(task_id); the non-parametric fallback
    cannot.

    Each task supplies one mean per level and the test runs over the 20
    within-task differences. It is a robustness check on the prompt-level
    result: it compares two levels at a time and discards within-cell
    variance.

    Returns None if fewer than two tasks carry a mean for both levels.
    """
    needed = {"task_id", "prompt_level", outcome}
    if not needed.issubset(df.columns):
        return None
    wide = df.pivot_table(
        index="task_id", columns="prompt_level", values=outcome, aggfunc="mean"
    )
    if level_a not in wide.columns or level_b not in wide.columns:
        return None
    paired = wide[[level_a, level_b]].dropna()
    if len(paired) < 2:
        return None
    a, b = paired[level_a], paired[level_b]
    # scipy defaults: two-sided, zero_method="wilcox" (zero differences
    # discarded), and the statistic is the smaller of the two rank sums.
    result = scipy_stats.wilcoxon(a, b)
    return {
        "method": "wilcoxon_signed_rank",
        "outcome": outcome,
        "pairing": "task_id",
        "level_a": level_a,
        "level_b": level_b,
        "w_statistic": float(result.statistic),
        "p_value": float(result.pvalue),
        "n_pairs": int(len(paired)),
        "n_b_lower": int((b < a).sum()),
        "median_a": float(a.median()),
        "median_b": float(b.median()),
    }


def holm_adjust(p_values: Sequence[float]) -> list[float]:
    """Holm's step-down adjustment of a family of p-values.

    The smallest p-value is multiplied by the family size, the next by one
    fewer, and so on; each adjusted value is at least as large as the one
    before it and none exceeds 1. The result is in the order given.
    """
    order = sorted(range(len(p_values)), key=lambda i: p_values[i])
    adjusted = [0.0] * len(p_values)
    running = 0.0
    for position, index in enumerate(order):
        running = max(running, (len(p_values) - position) * p_values[index])
        adjusted[index] = min(1.0, running)
    return adjusted


def _sign_test(n_first: int, n_second: int) -> float:
    """Two-sided sign test on the blocks in which two levels differ.

    The p-value is 1 when no block differs.
    """
    if n_first + n_second == 0:
        return 1.0
    return float(
        scipy_stats.binomtest(min(n_first, n_second), n_first + n_second, 0.5).pvalue
    )


def rank_with_failures_last(
    df: pd.DataFrame,
    outcome: str = "violations_per_kloc",
    levels: Sequence[str] | None = None,
) -> dict[str, Any] | None:
    """Compare prompt levels on every configuration, valid or not.

    The other tests use only configurations that pass ``terraform
    validate``. Here each (model, task) pair is a block holding one
    configuration per level. Within a block the configurations are ordered
    by *outcome*, and one that fails validation is placed below every one
    that passes; two that fail are tied.

    Friedman's test compares the mean within-block ranks. Each pair of
    levels is then compared with a sign test on the blocks in which the two
    differ, which uses only the order within a block, and with a Wilcoxon
    signed-rank test, which also uses the size of each difference. For a
    failed configuration that size depends on the value assigned to it (one
    more than the highest observed *outcome*), so the sign test is the one
    to report. Both sets of p-values are Holm-adjusted across the pairs.

    Returns None unless every block holds one configuration at every level.
    """
    needed = {"model", "task_id", "prompt_level", "syntax_valid", outcome}
    if not needed.issubset(df.columns):
        return None
    levels = list(levels) if levels else sorted(df["prompt_level"].unique())
    worst = df[outcome].max() + 1
    scored = df.assign(_score=df[outcome].where(df["syntax_valid"], worst))
    index = ["model", "task_id"]
    wide = scored.pivot_table(index=index, columns="prompt_level", values="_score")
    passed = scored.pivot_table(
        index=index, columns="prompt_level", values="syntax_valid"
    )
    if set(levels) - set(wide.columns) or wide[levels].isna().any().any():
        return None
    wide, passed = wide[levels], passed[levels].astype(bool)

    friedman = scipy_stats.friedmanchisquare(*(wide[lv] for lv in levels))
    mean_ranks = wide.rank(axis=1).mean()
    pairs = []
    for a, b in itertools.combinations(levels, 2):
        a_better = int((wide[a] < wide[b]).sum())
        b_better = int((wide[b] < wide[a]).sum())
        both = passed[a] & passed[b]
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            wilcoxon_p = float(scipy_stats.wilcoxon(wide[a], wide[b]).pvalue)
        pairs.append(
            {
                "level_a": a,
                "level_b": b,
                "both_valid": int(both.sum()),
                "b_lower_both_valid": int((both & (wide[b] < wide[a])).sum()),
                "only_a_valid": int((passed[a] & ~passed[b]).sum()),
                "only_b_valid": int((~passed[a] & passed[b]).sum()),
                "neither_valid": int((~passed[a] & ~passed[b]).sum()),
                "a_better": a_better,
                "b_better": b_better,
                "sign_p": _sign_test(a_better, b_better),
                "wilcoxon_p": wilcoxon_p,
            }
        )
    for key in ("sign_p", "wilcoxon_p"):
        for pair, adjusted in zip(pairs, holm_adjust([pr[key] for pr in pairs])):
            pair[f"{key}_holm"] = adjusted
    return {
        "method": "friedman_failures_last",
        "outcome": outcome,
        "levels": levels,
        "n_blocks": int(len(wide)),
        "n_rows": int(len(df)),
        "chi2": float(friedman.statistic),
        "dof": len(levels) - 1,
        "p_value": float(friedman.pvalue),
        "mean_ranks": {lv: float(mean_ranks[lv]) for lv in levels},
        "pairs": pairs,
    }


def run_analysis(results_csv: Path) -> dict[str, Any]:
    """Entry point: load results.csv and analyse every outcome column present."""
    df = load_results(results_csv)
    available = [c for c in OUTCOME_COLUMNS if c in df.columns]
    return {
        "source": str(results_csv),
        "n_rows": int(len(df)),
        "models": sorted(df["model"].dropna().unique().tolist()),
        "prompt_levels": sorted(df["prompt_level"].dropna().unique().tolist()),
        # Written to report.json; the HTML legend reads the threshold from it.
        "alpha": ALPHA,
        "descriptive": descriptive_summary(df),
        "outcomes": [analyse_outcome(df, outcome) for outcome in available],
        # Task-paired robustness check on the prompt-level result, computed
        # on syntax-valid rows like the density outcomes.
        "task_paired_check": wilcoxon_task_paired(df[df["syntax_valid"]]),
    }
