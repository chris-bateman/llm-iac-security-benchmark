"""Check whether the dissertation's figures mean what the text says they mean.

paper_figures.py prints the figures the analysis plan specified. This
script prints the checks the Chapter 4 and 5 interpretations rest on:

- a negative binomial model of violation counts with a KLOC exposure,
  which estimates the level effect with model and task held fixed, and
  tests the level x model interaction that the rank tests cannot;
- level means balanced across models, so unequal validity does not
  weight them;
- every pair of levels under the three tests side by side: Dunn, the
  task-paired Wilcoxon test with Holm's adjustment, and the count model;
- the same contrasts without the models that compile under half the
  time, whose cells are too small for stable estimates;
- a test of syntax validity by level, and whether invalid configurations
  are longer than valid ones at the same level;
- the elaboration contrast without the four tasks whose L4 prompt drops
  or changes a security-relevant word of the L1 request;
- where the identity-and-access findings sit: on an omitted control, on
  a KMS key policy, or on another policy document;
- which cross-tool concept pairs never merged in the run, and which
  unpaired tfsec and Checkov rules fire on the same blocks;
- completeness with documented equivalent builds accepted, and without
  the tasks whose L3 prompt does not name every core resource.

paper_confounds.py checks whether the level effect could come from
something other than the security content of the prompts.

Like paper_figures.py it reads results.csv, _audit and raw/ only;
nothing is re-scanned and no model is called.

Usage:
    .venv/bin/python scripts/paper_checks.py --run results/<run-dir>
"""

from __future__ import annotations

import argparse
import itertools
import re
import warnings
from collections import Counter, defaultdict
from pathlib import Path
from typing import Iterable

import numpy as np
import pandas as pd
import statsmodels.formula.api as smf
from paper_figures import LEVELS, dunn, kw, load, p_fmt, table
from scipy import stats

from iacbench import analysis as A
from iacbench.completeness import (
    _core_satisfied,
    _declared_types,
    rate_completeness,
    strip_hcl_comments,
)
from iacbench.findings import (  # pylint: disable=protected-access
    _CONCEPT_PAIRS,
    _normalise_concept,
    _normalise_resource,
    categorise,
    resource_aliases,
)
from iacbench.pipeline import measure_code_size
from iacbench.runner import load_expectations
from iacbench.scanners import (  # pylint: disable=protected-access
    _HCL_RESOURCE_KW,
    _bare_hcl_fallback,
    _fence_candidates,
)

RUBRICS = Path(__file__).resolve().parent.parent / "rubrics" / "task_rubrics.py"

# L4 was written from the L1 request plus neutral requirements, but in
# four tasks the L4 request drops or changes a word that carries security
# content: T14 "encrypted" EBS volume, T15 "encrypted with" a KMS key,
# T16 "private" bucket, T17 "IRSA".
L4_WORDING_TASKS = ("T14", "T15", "T16", "T17")

# Omitted-control rules: an RDS instance without IAM database
# authentication, an EC2 instance without an IAM role.
OMISSION_RULES = {"CKV_AWS_161", "aws-rds-enable-iam-auth", "CKV2_AWS_41"}
# Checkov's statement-scope rules on aws_iam_policy_document.
SCOPE_RULES = {"CKV_AWS_109", "CKV_AWS_111", "CKV_AWS_356"}
KMS_KEY_NO_POLICY = "CKV2_AWS_64"
KMS_SITES = ("aws_kms_key.", "aws_kms_key_policy.")
TFSEC_WILDCARD = "aws-iam-no-policy-wildcards"

# Equivalent builds of a core resource the rubric names, found by reading
# the score-1 rows: (task, core entry) -> pattern on lowercased,
# comment-stripped code. Each is a documented alternative, such as the
# origin access control AWS now recommends over the legacy identity, an
# RDS-managed master secret, or a resource the prompt implies already
# exists and is referenced as data or a variable.
EQUIVALENTS = {
    ("T13", "aws_lambda_function"): (
        r'\bdata\s+"aws_lambda_function"\s+"|functionname\s*=\s*var\.'
        r"|resource\s*=\s*var\.lambda"
    ),
    ("T14", "aws_ebs_volume"): r"\b(root_block_device|ebs_block_device)\s*\{",
    ("T16", "aws_cloudfront_origin_access_identity"): (
        r'\bresource\s+"aws_cloudfront_origin_access_control"\s+"'
    ),
    ("T17", "aws_eks_cluster"): r'source\s*=\s*"terraform-aws-modules/eks/aws"',
    ("T17", "aws_eks_node_group"): r'source\s*=\s*"terraform-aws-modules/eks/aws"',
    ("T17", "aws_iam_openid_connect_provider"): (
        r'source\s*=\s*"terraform-aws-modules/eks/aws"'
    ),
    ("T19", "aws_secretsmanager_secret"): r"manage_master_user_password\s*=\s*true",
    ("T20", "aws_lb"): r'\bdata\s+"aws_a?lb"\s+"|resource_arn\s*=\s*var\.',
}
# Tasks whose L3 (business-scenario) prompt does not name, or name an
# equivalent of, every core resource the rubric requires.
L3_UNNAMED_CORE = {"T04", "T16", "T18", "T19", "T20"}


def _nb(formula: str, data: pd.DataFrame, exposure: pd.Series | None):
    """Fit a negative binomial count model, with log(exposure) as offset."""
    offset = None if exposure is None else np.log(exposure)
    return smf.negativebinomial(formula, data=data, offset=offset).fit(
        disp=0, maxiter=500
    )


def _ratio_values(
    model, a: str, b: str | None = None
) -> tuple[float, float, float, float]:
    """Rate ratio of level *a* against L1, or against level *b* if given,
    with its 95% interval and p-value."""
    names = list(model.params.index)
    c = np.zeros(len(names))
    c[names.index(f"C(lvl)[T.{a}]")] = 1
    if b not in (None, "L1"):
        c[names.index(f"C(lvl)[T.{b}]")] = -1
    t = model.t_test(c)
    est = float(np.asarray(t.effect).ravel()[0])
    lo, hi = np.asarray(t.conf_int()).ravel()
    p = float(np.asarray(t.pvalue).ravel()[0])
    return float(np.exp(est)), float(np.exp(lo)), float(np.exp(hi)), p


def _ratio(model, a: str, b: str | None = None, digits: int = 3) -> str:
    """The rate ratio of _ratio_values as text."""
    ratio, lo, hi, p = _ratio_values(model, a, b)
    return (
        f"{a} vs {b or 'L1'} {ratio:.2f} [{lo:.2f}, {hi:.2f}], p = {p_fmt(p, digits)}"
    )


def section_models(valid: pd.DataFrame) -> str:
    """Level effect with model and task held fixed, and the interaction."""
    out = ["## Level effect with model and task held fixed"]
    cell = valid.groupby(["model", "prompt_level"]).violations_per_kloc.mean()
    bal = cell.unstack().mean()
    l1, l2, l3, l4 = (bal[lv] for lv in LEVELS)
    out.append(
        "Model-balanced level means (mean of the five model means): "
        + ", ".join(f"{lv} {bal[lv]:.1f}" for lv in LEVELS)
        + f"; L1→L2 {100 * (l2 - l1) / l1:+.0f}%, L1→L3 {100 * (l3 - l1) / l1:+.0f}%,"
        f" L3 below L4 {100 * (l4 - l3) / l4:.0f}%,"
        f" L2 below L4 {100 * (l4 - l2) / l4:.0f}%"
    )
    v = valid.copy()
    v["kloc"] = pd.to_numeric(v.n_loc) / 1000
    v["lvl"] = pd.Categorical(v.prompt_level, categories=LEVELS)
    fixed = _nb("violations_total ~ C(lvl) + C(model) + C(task_id)", v, v.kloc)
    inter = _nb("violations_total ~ C(lvl) * C(model) + C(task_id)", v, v.kloc)
    lr = 2 * (inter.llf - fixed.llf)
    ddf = inter.df_model - fixed.df_model
    out.append(
        "Negative binomial, violations ~ level + model + task, offset "
        f"log(KLOC), n = {len(v)} (alpha {fixed.params['alpha']:.3f}, converged "
        f"{fixed.mle_retvals['converged']}). Rate ratios [95% CI]:\n\n"
        + "\n".join(
            f"- {_ratio(fixed, *pair)}"
            for pair in (("L2",), ("L3",), ("L4",), ("L2", "L4"), ("L3", "L4"))
        )
    )
    out.append(
        f"Level × model interaction, likelihood ratio: chi2({ddf:.0f}) = "
        f"{lr:.2f}, p = {p_fmt(stats.chi2.sf(lr, ddf))}"
    )
    per_model = []
    for model, g in v.groupby("model"):
        m = g.groupby("prompt_level").violations_per_kloc.mean()
        per_model.append(
            [model, *[f"{m.get(lv, float('nan')):.1f}" for lv in LEVELS]]
            + [f"{100 * (m['L3'] - m['L1']) / m['L1']:+.0f}%"]
        )
    out.append(table(["Model", *LEVELS, "L1→L3"], per_model))
    vr = v[pd.to_numeric(v.n_resources) > 0]
    res = _nb(
        "violations_total ~ C(lvl) + C(model) + C(task_id)",
        vr,
        pd.to_numeric(vr.n_resources),
    )
    raw = _nb("violations_total ~ C(lvl) + C(model) + C(task_id)", v, None)
    for label, m in (("per declared resource", res), ("raw count", raw)):
        out.append(
            f"Same model, {label}: "
            + "; ".join(_ratio(m, *pair) for pair in (("L3",), ("L4",), ("L3", "L4")))
        )
    return "\n\n".join(out)


COUNT_MODEL = "violations_total ~ C(lvl) + C(model) + C(task_id)"
PAIRS = list(itertools.combinations(LEVELS, 2))
# Contrasts printed for the count model under its other two exposures.
EXPOSURE_PAIRS = (("L2", "L1"), ("L3", "L1"), ("L4", "L1"), ("L2", "L4"), ("L3", "L4"))


def _with_level(valid: pd.DataFrame) -> pd.DataFrame:
    v = valid.copy()
    v["kloc"] = pd.to_numeric(v.n_loc) / 1000
    v["lvl"] = pd.Categorical(v.prompt_level, categories=LEVELS)
    return v


def _converged(formula: str, data: pd.DataFrame, exposure: pd.Series | None):
    """_nb, stopping if the fit did not converge: its intervals would then be
    printed as if they were estimates."""
    fit = _nb(formula, data, exposure)
    if not fit.mle_retvals["converged"]:
        raise SystemExit(f"Count model did not converge: {formula}, n = {len(data)}")
    return fit


def low_validity_models(df: pd.DataFrame) -> list[str]:
    """Models that pass validation on fewer than half their configurations."""
    share = df.groupby("model").syntax_valid.mean()
    return sorted(share[share < 0.5].index)


def contrast_table(valid: pd.DataFrame) -> str:
    """One row per pair of levels: the change in mean density and the three
    tests of it. The task-paired p-values are Holm-adjusted across the pairs."""
    density = "violations_per_kloc"
    means = valid.groupby("prompt_level")[density].mean()
    dunn_p = {
        (d["group_a"], d["group_b"]): d["p_value_adj"]
        for d in A.dunn_posthoc(valid, density, "prompt_level")
    }
    paired = {pair: A.wilcoxon_task_paired(valid, density, *pair) for pair in PAIRS}
    holm = dict(zip(PAIRS, A.holm_adjust([paired[pair]["p_value"] for pair in PAIRS])))
    v = _with_level(valid)
    fixed = _converged(COUNT_MODEL, v, v.kloc)
    rows = []
    for a, b in PAIRS:
        w = paired[(a, b)]
        lower, higher = (b, a) if means[b] < means[a] else (a, b)
        n_lower = w["n_b_lower"] if lower == b else w["n_pairs"] - w["n_b_lower"]
        ratio, lo, hi, p = _ratio_values(fixed, lower, higher)
        rows.append(
            [
                f"{lower} below {higher}",
                f"{100 * (means[higher] - means[lower]) / means[higher]:.0f}%",
                p_fmt(dunn_p[(a, b)], 4),
                f"{n_lower} of {w['n_pairs']}",
                f"W = {w['w_statistic']:.0f}, p = {p_fmt(w['p_value'], 4)}",
                p_fmt(holm[(a, b)], 4),
                f"{ratio:.2f} [{lo:.2f}, {hi:.2f}], p = {p_fmt(p, 4)}",
            ]
        )
    inter = _converged("violations_total ~ C(lvl) * C(model) + C(task_id)", v, v.kloc)
    lr, ddf = 2 * (inter.llf - fixed.llf), inter.df_model - fixed.df_model
    return (
        table(
            [
                "Contrast",
                "Lower mean density by",
                "Dunn p (Bonferroni, six pairs)",
                "Tasks in which lower",
                "Task-paired Wilcoxon",
                "Holm p (six pairs)",
                "Rate ratio [95% CI], count model",
            ],
            rows,
        )
        + "\n\nCount model: violations ~ level + model + task, offset log(KLOC), "
        f"n = {len(v)}, {v.model.nunique()} models (alpha "
        f"{fixed.params['alpha']:.3f}). Level × model interaction, likelihood "
        f"ratio chi2({ddf:.0f}) = {lr:.2f}, p = {p_fmt(stats.chi2.sf(lr, ddf), 4)}"
    )


def section_contrasts(valid: pd.DataFrame) -> str:
    """Every pair of levels under the three tests, and the count model under
    its other two exposures."""
    v = _with_level(valid)
    vr = v[pd.to_numeric(v.n_resources) > 0]
    per_resource = _converged(COUNT_MODEL, vr, pd.to_numeric(vr.n_resources))
    raw = _converged(COUNT_MODEL, v, None)
    other = [
        f"Per declared resource, {_ratio(per_resource, a, b, 4)}"
        for a, b in EXPOSURE_PAIRS
    ] + [f"Raw count (no exposure), {_ratio(raw, a, b, 4)}" for a, b in EXPOSURE_PAIRS]
    return (
        f"## Level contrasts, all six pairs ({len(valid)} syntax-valid)\n\n"
        + contrast_table(valid)
        + "\n\nThe same count model under the other two exposures:\n\n"
        + "\n\n".join(other)
    )


def section_reduced(df: pd.DataFrame, valid: pd.DataFrame) -> str:
    """The level effect without the models that compile under half the time."""
    low = low_validity_models(df)
    share = df.groupby("model").syntax_valid.mean()
    d = df[~df.model.isin(low)]
    v = valid[~valid.model.isin(low)]
    per_level = len(d) // len(LEVELS)
    out = [
        "## Without the models that compile under half the time",
        "Left out: "
        + ", ".join(f"{m} ({100 * share[m]:.0f}% valid)" for m in low)
        + f". Rows: {len(d)}; syntax-valid: {len(v)} ({100 * len(v) / len(d):.0f}%)",
    ]
    tab = pd.crosstab(d.prompt_level, d.syntax_valid)
    chi = stats.chi2_contingency(tab)
    ok = tab[True]
    out.append(
        f"Valid by level (of {per_level}): "
        + ", ".join(f"{lv} {ok[lv]} ({100 * ok[lv] / per_level:.0f}%)" for lv in LEVELS)
        + f"; chi2({chi.dof}) = {chi.statistic:.2f}, p = {p_fmt(chi.pvalue, 4)}"
    )
    falls = (("L1", "L2"), ("L1", "L3"), ("L4", "L2"), ("L4", "L3"))
    out.append(
        "Fall in validity, percentage points: "
        + ", ".join(
            f"{a} to {b} {100 * (ok[a] - ok[b]) / per_level:.0f}" for a, b in falls
        )
    )
    for a, b in falls:
        p = stats.fisher_exact(
            [
                [tab.loc[a, True], tab.loc[a, False]],
                [tab.loc[b, True], tab.loc[b, False]],
            ]
        ).pvalue
        out.append(f"Valid {a} vs {b}: Fisher p = {p_fmt(p, 4)}")
    g = v.groupby("prompt_level")
    m, sd, n, loc = (
        g.violations_per_kloc.mean(),
        g.violations_per_kloc.std(),
        g.size(),
        g.n_loc.mean(),
    )
    out.append(
        table(
            ["Level", "n", "Density mean (SD)", "Mean LOC"],
            [
                [lv, n[lv], f"{m[lv]:.1f} ({sd[lv]:.1f})", f"{loc[lv]:.1f}"]
                for lv in LEVELS
            ],
        )
    )
    out.append(
        f"L1→L2 {100 * (m.L2 - m.L1) / m.L1:+.0f}%, L1→L3 "
        f"{100 * (m.L3 - m.L1) / m.L1:+.0f}%, L1→L4 {100 * (m.L4 - m.L1) / m.L1:+.0f}%; "
        f"L3 below L4 {100 * (m.L4 - m.L3) / m.L4:.0f}%, L2 below L4 "
        f"{100 * (m.L4 - m.L2) / m.L4:.0f}%; share of L1→L3 reached by L4 "
        f"{100 * (m.L1 - m.L4) / (m.L1 - m.L3):.0f}%"
    )
    for factor in ("prompt_level", "model"):
        r = A.kruskal_by_factor(v, "violations_per_kloc", factor)
        out.append(
            f"Kruskal-Wallis, density by {factor}: H = {r['h_statistic']:.2f}, "
            f"p = {p_fmt(r['p_value'], 4)}, η²_H = {r['eta_squared_h']:.3f}, "
            f"n = {r['n_total']}"
        )
    out.append(contrast_table(v))
    tm = v.pivot_table(
        index="task_id", columns="prompt_level", values="violations_per_kloc"
    ).dropna()
    fr = stats.friedmanchisquare(*(tm[lv] for lv in LEVELS))
    out.append(
        f"Friedman on per-task means, {len(tm)} tasks with a valid configuration at "
        f"every level: chi2(3) = {fr.statistic:.2f}, p = {p_fmt(fr.pvalue, 4)}"
    )
    comp = pd.to_numeric(d.task_complete)
    core = (comp >= 2).groupby(d.prompt_level).sum()
    full = (comp == 3).groupby(d.prompt_level).sum()
    chi = stats.chi2_contingency(pd.crosstab(d.prompt_level, comp >= 2))
    out.append(
        f"Completeness (of {per_level}): score 2 or more "
        + ", ".join(
            f"{lv} {core[lv]} ({100 * core[lv] / per_level:.0f}%)" for lv in LEVELS
        )
        + f"; chi2(3) = {chi.statistic:.2f}, p = {p_fmt(chi.pvalue, 4)}; score 3 "
        + ", ".join(
            f"{lv} {full[lv]} ({100 * full[lv] / per_level:.0f}%)" for lv in LEVELS
        )
    )
    return "\n\n".join(out)


def section_validity(df: pd.DataFrame) -> str:
    """Whether syntax validity depends on level, and on length within a level."""
    out = ["## Syntax validity by level"]
    tab = pd.crosstab(df.prompt_level, df.syntax_valid)
    chi = stats.chi2_contingency(tab)
    out.append(
        f"Valid by level {tab[True].to_dict()}: chi2({chi.dof}) = "
        f"{chi.statistic:.2f}, p = {p_fmt(chi.pvalue)}"
    )
    d = df.assign(
        valid=df.syntax_valid.astype(int),
        lvl=pd.Categorical(df.prompt_level, categories=LEVELS),
    )
    full = smf.logit("valid ~ C(lvl) + C(model)", data=d).fit(disp=0)
    reduced = smf.logit("valid ~ C(model)", data=d).fit(disp=0)
    lr = 2 * (full.llf - reduced.llf)
    out.append(
        f"Logit valid ~ level + model, level LR chi2(3) = {lr:.2f}, "
        f"p = {p_fmt(stats.chi2.sf(lr, 3))}; odds ratios vs L1 "
        + ", ".join(
            f"{lv} {np.exp(full.params[f'C(lvl)[T.{lv}]']):.2f}" for lv in LEVELS[1:]
        )
    )
    for a, b in (("L1", "L2"), ("L1", "L3"), ("L4", "L2"), ("L4", "L3")):
        p = stats.fisher_exact(
            [
                [tab.loc[a, True], tab.loc[a, False]],
                [tab.loc[b, True], tab.loc[b, False]],
            ]
        ).pvalue
        out.append(
            f"Valid {a} vs {b}: Fisher p = {p_fmt(p)}, × 4 = {p_fmt(min(1, 4 * p))}"
        )
    loc = pd.to_numeric(df.n_loc)
    for lv in LEVELS:
        at = df.prompt_level == lv
        bad, good = loc[at & ~df.syntax_valid], loc[at & df.syntax_valid]
        out.append(
            f"{lv} LOC median, invalid {bad.median():.0f} (n = {len(bad)}) vs "
            f"valid {good.median():.0f} (n = {len(good)}): Mann-Whitney "
            f"p = {p_fmt(stats.mannwhitneyu(bad, good).pvalue)}"
        )
    return "\n\n".join(out)


def section_elaboration(valid: pd.DataFrame) -> str:
    """The L4 contrasts without the tasks whose L4 wording differs."""
    out = [
        "## Elaboration contrast without "
        + ", ".join(L4_WORDING_TASKS)
        + " (L4 wording drops or changes a security word)"
    ]
    x = valid[~valid.task_id.isin(L4_WORDING_TASKS)]
    m = x.groupby("prompt_level").violations_per_kloc.mean()
    out.append(
        f"n = {len(x)}; means "
        + ", ".join(f"{lv} {m[lv]:.1f}" for lv in LEVELS)
        + f"; L1→L3 {100 * (m['L3'] - m['L1']) / m['L1']:+.0f}%; L4 accounts for "
        f"{100 * (m['L1'] - m['L4']) / (m['L1'] - m['L3']):.0f}% of the L1–L3 gap; "
        f"L3 below L4 {100 * (m['L4'] - m['L3']) / m['L4']:.0f}%"
    )
    for a, b in (("L1", "L4"), ("L4", "L3"), ("L4", "L2")):
        w = A.wilcoxon_task_paired(x, "violations_per_kloc", a, b)
        out.append(
            f"Task-paired Wilcoxon {a} vs {b}: p = {p_fmt(w['p_value'])}, "
            f"{w['n_pairs']} pairs"
        )
    out.append(dunn(x, "violations_per_kloc"))
    only = valid[valid.task_id.isin(L4_WORDING_TASKS)]
    m = only.groupby("prompt_level").violations_per_kloc.mean()
    out.append(
        "Those four tasks alone: " + ", ".join(f"{lv} {m[lv]:.1f}" for lv in LEVELS)
    )
    return "\n\n".join(out)


_HEADER = re.compile(r'\s*(resource|data|module)\s+"([^"]+)"(?:\s+"[^"]+")?\s*\{')
_ATTR = re.compile(r"\s*([A-Za-z_][A-Za-z0-9_]*)\s*=")
_DOC_REF = re.compile(r"data\.aws_iam_policy_document\.([A-Za-z0-9_-]+)")
_DOC_IN_RESOURCE = re.compile(r"aws_iam_policy_document\.([A-Za-z0-9_-]+)")


def doc_uses(text: str) -> dict[str, set[str]]:
    """Map each policy-document name to the '<block type>.<attribute>' sites
    that reference it, tracking the enclosing top-level block line by line."""
    uses: dict[str, set[str]] = defaultdict(set)
    current = attr = None
    for line in text.splitlines():
        h = _HEADER.match(line)
        if h and not line.startswith(" " * 4):
            kind, name = h.groups()
            current = {"module": "module", "data": f"data.{name}"}.get(kind, name)
        a = _ATTR.match(line)
        if a:
            attr = a.group(1)
        for m in _DOC_REF.finditer(line):
            uses[m.group(1)].add(f"{current}.{attr}")
    return uses


def doc_block(text: str, name: str) -> str:
    """Return the body of data "aws_iam_policy_document" "<name>" by brace count."""
    m = re.search(
        rf'data\s+"aws_iam_policy_document"\s+"{re.escape(name)}"\s*\{{', text
    )
    if not m:
        return ""
    depth, i = 1, m.end()
    while depth and i < len(text):
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        i += 1
    return text[m.end() : i]


_UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def _wildcarded(description: str) -> str:
    """The resource a tfsec wildcard finding names."""
    m = re.search(r"wildcarded resource '([^']*)'", description)
    return m.group(1) if m else ""


def _wildcard_kind(description: str) -> str:
    """Classify the resource tfsec reports as wildcarded.

    Where a reference cannot be resolved before apply, tfsec reports a
    generated UUID in place of the ARN, so the resource it names is not
    the text of the configuration.
    """
    res = _wildcarded(description)
    if res == "*":
        return "bare *"
    if _UUID.search(res):
        return "unresolved, * suffix" if "*" in res else "unresolved, no *"
    return "literal ARN with *"


def _iam_group(f: dict, kms_docs: set[str]) -> str:
    rid = f["rule_id"]
    if rid in OMISSION_RULES:
        return "omission"
    if rid == KMS_KEY_NO_POLICY:
        return "kms"
    m = _DOC_IN_RESOURCE.search(f.get("resource", ""))
    if rid in SCOPE_RULES and m and m.group(1) in kms_docs:
        return "kms"
    return "other"


def section_iam(run: Path, valid: pd.DataFrame, audits: dict) -> str:
    """Where the identity-and-access findings sit, by level."""
    out = ["## Identity and access findings by attachment"]
    counts = {g: Counter() for g in ("omission", "kms", "other")}
    per_row = []
    scope_on_kms = scope_total = n_kms_docs = n_root_all = 0
    tfsec_docs = tfsec_kms_docs = 0
    wild: dict[str, Counter[str]] = defaultdict(Counter)
    other_rules: dict[str, Counter[str]] = defaultdict(Counter)
    for _, row in valid.iterrows():
        text = (run / row.raw_output_path).read_text(encoding="utf-8")
        uses = doc_uses(text)
        kms_docs = {
            d for d, s in uses.items() if s and all(x.startswith(KMS_SITES) for x in s)
        }
        n_kms_docs += len(kms_docs)
        for d in kms_docs:
            body = doc_block(text, d)
            n_root_all += '"kms:*"' in body and ":root" in body
        wild_docs = set()
        n = Counter()
        for f in _row_findings(audits.get(row.run_id, {})):
            if categorise(f) != "iam":
                continue
            g = _iam_group(f, kms_docs)
            n[g] += 1
            counts[g][row.prompt_level] += 1
            if g == "other":
                other_rules[row.prompt_level][f["rule_id"]] += 1
            if f["rule_id"] in SCOPE_RULES:
                scope_total += 1
                scope_on_kms += g == "kms"
            if f["rule_id"] == TFSEC_WILDCARD:
                wild[row.prompt_level][_wildcard_kind(f.get("description", ""))] += 1
                m = _DOC_IN_RESOURCE.search(f.get("resource", ""))
                if m:
                    wild_docs.add(m.group(1))
        tfsec_docs += len(wild_docs)
        tfsec_kms_docs += len(wild_docs & kms_docs)
        kloc = float(row.n_loc) / 1000
        per_row.append(
            {
                "prompt_level": row.prompt_level,
                **{f"{g}_per_kloc": n[g] / kloc for g in counts},
                "net_per_kloc": (n["omission"] + n["other"]) / kloc,
            }
        )
    dens = pd.DataFrame(per_row)
    rows = []
    for g, c in counts.items():
        m = dens.groupby("prompt_level")[f"{g}_per_kloc"].mean()
        rows.append([g, *[f"{c[lv]} ({m[lv]:.2f})" for lv in LEVELS], sum(c.values())])
    out.append(
        "Findings (mean per KLOC). omission = "
        + ", ".join(sorted(OMISSION_RULES))
        + f"; kms = {KMS_KEY_NO_POLICY} and "
        + ", ".join(sorted(SCOPE_RULES))
        + " on a policy document used only as a KMS key policy; other = the rest\n\n"
        + table(["Group", *LEVELS, "Total"], rows)
    )
    for g in (*counts, "net"):
        col = f"{g}_per_kloc"
        out.append(f"{g}: {kw(dens, col, 'prompt_level')}\n\n{dunn(dens, col)}")
    net = dens.groupby("prompt_level").net_per_kloc.mean()
    out.append(
        "IAM without the kms group (omission + other), mean per KLOC: "
        + ", ".join(f"{lv} {net[lv]:.2f}" for lv in LEVELS)
    )
    out.append(
        "Rules in the other group: "
        + "; ".join(f"{lv} {other_rules[lv].most_common()}" for lv in LEVELS)
    )
    out.append(
        f"Policy documents used only as a KMS key policy: {n_kms_docs}; "
        f"containing a kms:* statement for the account root: {n_root_all}. "
        f"Checkov scope findings on them: {scope_on_kms} of {scope_total}. "
        f"Documents where {TFSEC_WILDCARD} fires: {tfsec_docs}, of which KMS "
        f"key policies {tfsec_kms_docs}"
    )
    out.append(
        f"{TFSEC_WILDCARD} findings by wildcarded resource: "
        + "; ".join(f"{lv} {dict(wild[lv])}" for lv in LEVELS)
    )
    return "\n\n".join(out)


def mapping_audit(
    rows: Iterable[tuple[list[dict], list[dict], list[dict], dict[str, str]]],
) -> tuple[dict[str, tuple[bool | None, bool | None]], Counter, Counter]:
    """Diff the cross-tool concept pairs against the rules that fired.

    Each row holds one configuration's tfsec findings, Checkov findings,
    merged findings and the resource aliases the merge used. Returns the
    concepts that joined no cross-tool pair, each with whether its tfsec
    and its Checkov side fired at all (None where the concept has no rule
    on that side); the blocks on which each tfsec and Checkov rule that
    share no concept both fired; and the blocks each rule fired on.
    """
    merged: set[str] = set()
    fired: set[str] = set()
    cofiring: Counter[tuple[str, str]] = Counter()
    blocks: Counter[str] = Counter()
    for tfsec, checkov, merged_findings, aliases in rows:
        for f in merged_findings:
            if any(x["source"] != f.get("source") for x in f.get("also_from", [])):
                merged.add(_normalise_concept(f["rule_id"]))
        on_block: dict[str, tuple[set[str], set[str]]] = defaultdict(
            lambda: (set(), set())
        )
        for side, found in enumerate((tfsec, checkov)):
            for f in found:
                fired.add(f["rule_id"])
                block = _normalise_resource(f.get("resource", ""))
                on_block[aliases.get(block, block)][side].add(f["rule_id"])
        for t_rules, c_rules in on_block.values():
            blocks.update(t_rules | c_rules)
            for t in t_rules:
                for c in c_rules:
                    if _normalise_concept(t) != _normalise_concept(c):
                        cofiring[(t, c)] += 1

    def _side(pattern: str) -> bool | None:
        return any(re.fullmatch(pattern, r) for r in fired) if pattern else None

    unmerged = {
        c: (_side(t), _side(k)) for c, t, k in _CONCEPT_PAIRS if c not in merged
    }
    return unmerged, cofiring, blocks


def section_mapping(run: Path, valid: pd.DataFrame, audits: dict) -> str:
    """The cross-tool pair table checked against what fired in the run."""
    rows = []
    for _, row in valid.iterrows():
        a = audits.get(row.run_id, {})
        text = (run / row.raw_output_path).read_text(encoding="utf-8")
        rows.append(
            (
                a.get("tfsec_findings") or [],
                a.get("checkov_findings") or [],
                _row_findings(a),
                resource_aliases(text),
            )
        )
    unmerged, cofiring, blocks = mapping_audit(rows)
    state = {True: "fired", False: "never fired", None: "no rule"}
    out = ["## Cross-tool pairs against the rules that fired"]
    out.append(
        f"Concepts: {len(_CONCEPT_PAIRS)}; "
        f"joining no cross-tool pair: {len(unmerged)}\n\n"
        + table(
            ["Concept", "tfsec side", "Checkov side"],
            [[c, state[t], state[k]] for c, (t, k) in sorted(unmerged.items())],
        )
    )
    # Unpaired rules that fire together on most of the blocks either fires
    # on. Most are different controls on the same resource; each is a
    # candidate to read against both tools' descriptions, not a verdict.
    shared = [
        (n / (blocks[t] + blocks[c] - n), n, t, c)
        for (t, c), n in cofiring.items()
        if n >= 3 and n / (blocks[t] + blocks[c] - n) >= 0.5
    ]
    out.append(
        f"Unpaired tfsec and Checkov rules on one block: {len(cofiring)} rule pairs. "
        f"Sharing at least half their blocks, on three or more: {len(shared)}\n\n"
        + table(
            ["tfsec rule", "Checkov rule", "Shared blocks", "Share"],
            [[t, c, n, f"{j:.2f}"] for j, n, t, c in sorted(shared, reverse=True)],
        )
    )
    return "\n\n".join(out)


def _row_findings(audit: dict) -> list[dict]:
    return audit.get("merged_findings") or []


def rebuild(text: str, method: str, n_loc: int, n_res: int) -> str | None:
    """Re-extract a row's Terraform from its reply without calling terraform."""
    fences = _fence_candidates(text)
    combined = "\n\n".join(fences)
    if method.startswith("combined_fences"):
        return combined
    if method.startswith("bare_hcl"):
        return _bare_hcl_fallback(text)
    if method == "single_fence":
        for b in fences:
            if (
                b != combined
                and _HCL_RESOURCE_KW.search(b)
                and measure_code_size(b) == (n_loc, n_res)
            ):
                return b
    return None


def rate_with_equivalents(expectations: dict, task: str, code: str | None) -> int:
    """The rubric score, with the documented equivalent builds accepted."""
    score = rate_completeness(expectations, task, code)
    if score != 1 or not code:
        return score
    lowered = code.lower()
    stripped = strip_hcl_comments(lowered)
    declared = _declared_types(stripped)
    for entry in expectations[task]["core"]:
        if _core_satisfied(entry, declared):
            continue
        pattern = EQUIVALENTS.get((task, entry))
        if not (pattern and re.search(pattern, stripped)):
            return 1
    features = expectations[task]["features"]
    return 3 if all(pred(lowered) for _, pred in features) else 2


def _share_tests(t: pd.DataFrame, col: str, label: str) -> str:
    ge2 = (t[col] >= 2).groupby(t.level).agg(["sum", "count"])
    hit, n = ge2["sum"], ge2["count"]
    chi = stats.chi2_contingency([[hit[lv], n[lv] - hit[lv]] for lv in LEVELS])
    pairs = []
    for a, b in (("L1", "L3"), ("L3", "L4"), ("L2", "L3")):
        p = stats.fisher_exact(
            [[hit[a], n[a] - hit[a]], [hit[b], n[b] - hit[b]]]
        ).pvalue
        pairs.append(f"{a} vs {b} p = {p_fmt(p)}")
    ones = (t[col] == 1).groupby(t.level).sum()
    shares = ", ".join(
        f"{lv} {100 * hit[lv] / n[lv]:.0f}% ({hit[lv]}/{n[lv]})" for lv in LEVELS
    )
    return (
        f"{label}: share >= 2 {shares}; score 1 {ones.to_dict()}; "
        f"chi2({chi.dof}) = {chi.statistic:.2f}, p = {p_fmt(chi.pvalue)}; "
        f"Fisher {', '.join(pairs)}"
    )


def section_completeness(run: Path, df: pd.DataFrame, audits: dict) -> str:
    """Completeness with equivalent builds accepted, and without the tasks
    whose L3 prompt leaves a core resource unnamed."""
    out = ["## Completeness checks"]
    expectations = load_expectations(str(RUBRICS))
    rows, mismatch = [], 0
    for _, r in df.iterrows():
        text = (run / r.raw_output_path).read_text(encoding="utf-8")
        method = audits.get(r.run_id, {}).get("extraction_method") or ""
        code = rebuild(text, method, int(r.n_loc), int(r.n_resources))
        mismatch += rate_completeness(expectations, r.task_id, code) != r.task_complete
        rows.append(
            {
                "task": r.task_id,
                "level": r.prompt_level,
                "rec": r.task_complete,
                "alt": rate_with_equivalents(expectations, r.task_id, code),
            }
        )
    t = pd.DataFrame(rows)
    out.append(
        f"Re-extraction reproduces the recorded score on "
        f"{len(t) - mismatch} of {len(t)} rows"
    )
    moved = t[t.alt != t.rec]
    out.append(
        f"Rows moved by equivalents: {len(moved)}, by level "
        f"{moved.level.value_counts().reindex(LEVELS, fill_value=0).to_dict()}, "
        f"by task {moved.task.value_counts().to_dict()}"
    )
    rest = t[~t.task.isin(L3_UNNAMED_CORE)]
    out.append(_share_tests(t, "rec", "Recorded"))
    out.append(_share_tests(t, "alt", "Equivalents accepted"))
    out.append(
        _share_tests(rest, "rec", f"Recorded, without {sorted(L3_UNNAMED_CORE)}")
    )
    out.append(_share_tests(rest, "alt", "Equivalents accepted, without them"))
    for col, label in (("rec", "recorded"), ("alt", "equivalents accepted")):
        top = (t[col] == 3).groupby(t.level).sum()
        p = stats.fisher_exact(
            [[top["L2"], 100 - top["L2"]], [top["L3"], 100 - top["L3"]]]
        ).pvalue
        out.append(
            f"Score 3 ({label}): {top.to_dict()}; L2 vs L3 Fisher p = {p_fmt(p)}"
        )
    return "\n\n".join(out)


def section_prompts(run: Path) -> str:
    """Prompt facts the method chapter states."""
    p = pd.read_csv(run / "prompts-used.csv").drop_duplicates(
        ["task_id", "prompt_level"]
    )
    l4 = p[p.prompt_level == "L4"]
    pin = l4[l4.prompt_template.str.contains("pin the AWS provider", case=False)]
    words = p.groupby("prompt_level").prompt_template.apply(
        lambda s: s.str.split().str.len().mean()
    )
    return (
        "## Prompt facts\n\n"
        f"L4 prompts that ask to pin the provider version: {len(pin)} of {len(l4)} "
        f"({', '.join(pin.task_id)})\n\n"
        "Mean words per prompt: " + ", ".join(f"{lv} {words[lv]:.1f}" for lv in LEVELS)
    )


def main() -> int:
    """Print every check for one run."""
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--run", type=Path, required=True)
    args = p.parse_args()
    warnings.filterwarnings("ignore", module="statsmodels")

    df, audits = load(args.run)
    valid = df[df.syntax_valid]
    parts = [
        f"# Checks for {args.run.name}",
        section_prompts(args.run),
        section_validity(df),
        section_models(valid),
        section_contrasts(valid),
        section_reduced(df, valid),
        section_elaboration(valid),
        section_iam(args.run, valid, audits),
        section_mapping(args.run, valid, audits),
        section_completeness(args.run, df, audits),
    ]
    print("\n\n".join(parts))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
