"""Compute every figure the dissertation reports, from one run directory.

Every number in Chapter 4 and Appendices C and D is printed by this
script, so each can be traced to code rather than to a hand calculation.
It reads results.csv and the _audit records only; nothing is re-scanned
and no model is called.

Usage:
    .venv/bin/python scripts/paper_figures.py --run results/<run-dir> \\
        [--frozen results/<original-run-dir>] > figures.md

--frozen names the same run as scored at collection time. When given,
the figures that the post-hoc scoring corrections move are printed for
both, so each corrected figure can be reported beside the as-frozen one.

The statistical tests are the pipeline's own (iacbench.analysis), so the
figures here are the ones `iacbench-report` would give on the same data.
The checks that test whether these figures mean what the text says they
mean (a count model with model and task held fixed, where the IAM
findings sit, completeness with equivalent builds) are in paper_checks.py.
"""

from __future__ import annotations

import argparse
import json
import tempfile
from collections import Counter
from pathlib import Path
from typing import Any

import numpy as np
import pandas as pd
from scipy import stats

from iacbench import analysis as A
from iacbench.findings import CATEGORIES, categorise

LEVELS = ["L1", "L2", "L3", "L4"]
MODELS = [
    ("anthropic/claude-sonnet-5", "Claude Sonnet 5"),
    ("openai/gpt-5.3-codex", "GPT-5.3-Codex"),
    ("google/gemini-3.6-flash", "Gemini 3.6 Flash"),
    ("meta-llama/llama-4-scout", "Llama 4 Scout"),
    ("qwen/qwen3-coder-next", "Qwen3-Coder-Next"),
]
# Both rules test whether an RDS instance enables IAM database
# authentication: an authentication-method feature, not a permission-scope
# defect. The RQ2 construct check reports IAM with and without them.
IAM_AUTH_RULES = {"CKV_AWS_161", "aws-rds-enable-iam-auth"}
KMS_KEY_POLICY_RULE = "CKV2_AWS_64"
# Categories small enough to list every rule that fired in them.
FULL_LISTING = ("secrets", "ingress", "storage")


def p_fmt(p: float | None, digits: int = 3) -> str:
    """A p-value to *digits* significant figures. A value that will be
    reported to three decimal places is printed to four, so that it is rounded
    from the value itself and not from an already rounded one."""
    if p is None:
        return "n/a"
    if p >= 0.001:
        return f"{p:.{digits}g}"
    mant, exp = f"{p:.2e}".split("e")
    return f"{mant} × 10^{int(exp)}"


def table(header: list[str], rows: list[list[Any]]) -> str:
    out = ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
    out += ["| " + " | ".join(str(c) for c in r) + " |" for r in rows]
    return "\n".join(out)


def load(run: Path) -> tuple[pd.DataFrame, dict[str, dict]]:
    """Load a run's results.csv and its per-row audit records, keyed by run_id."""
    csv_path = run / "results.csv"
    head = csv_path.read_text(encoding="utf-8").split("\n", 1)[0].split(",")
    if "violations_ssh" in head and "violations_ingress" not in head:
        # Scored before the category was renamed; same column, old name.
        raw = pd.read_csv(csv_path).rename(
            columns={"violations_ssh": "violations_ingress"}
        )
        with tempfile.TemporaryDirectory() as tmp:
            renamed = Path(tmp) / "results.csv"
            raw.to_csv(renamed, index=False)
            df = A.load_results(renamed)
    else:
        df = A.load_results(csv_path)
    audits = {
        p.stem: json.loads(p.read_text(encoding="utf-8"))
        for p in sorted((run / "_audit").glob("r*.json"))
    }
    return df, audits


def kw(df: pd.DataFrame, outcome: str, factor: str) -> str:
    r = A.kruskal_by_factor(df, outcome, factor)
    if r is None:
        return "n/a"
    return (
        f"H = {r['h_statistic']:.2f}, p = {p_fmt(r['p_value'])}, "
        f"η²_H = {r['eta_squared_h']:.3f}, n = {r['n_total']}"
    )


def dunn(df: pd.DataFrame, outcome: str, factor: str = "prompt_level") -> str:
    pairs = A.dunn_posthoc(df, outcome, factor) or []
    return table(
        ["Comparison", "p (Bonferroni)", "Significant"],
        [
            [
                f"{d['group_a']} – {d['group_b']}",
                p_fmt(d["p_value_adj"]),
                "Yes" if d["p_value_adj"] < A.ALPHA else "No",
            ]
            for d in pairs
        ],
    )


def section_collection(run: Path, df: pd.DataFrame, audits: dict) -> str:
    """Section 4.1: per-model endpoints and validity, generation times, write window."""
    out = ["## 4.1 Collection"]
    out.append(f"Rows: {len(df)}; syntax-valid: {int(df.syntax_valid.sum())}")
    rows = []
    for slug, name in MODELS:
        m = df[df.model == slug]
        served = sorted(set(m["served_by"].fillna("").astype(str)))
        rows.append(
            [
                name,
                f"`{slug}`",
                ", ".join(served) or "(blank)",
                len(m),
                f"{int(m.syntax_valid.sum())} ({100 * m.syntax_valid.mean():.0f}%)",
            ]
        )
    out.append(
        table(["Model", "Slug", "served_by", "Configurations", "Syntax-valid"], rows)
    )
    gen = pd.to_numeric(df["generation_seconds"], errors="coerce")
    out.append(
        f"Generation seconds: mean {gen.mean():.1f}, median {gen.median():.1f}, "
        f"serial-equivalent {gen.sum() / 3600:.2f} h"
    )
    mtimes = [p.stat().st_mtime for p in (run / "raw").glob("r*.tf")]
    if mtimes:
        span = (max(mtimes) - min(mtimes)) / 60
        first = pd.Timestamp(min(mtimes), unit="s", tz="UTC")
        last = pd.Timestamp(max(mtimes), unit="s", tz="UTC")
        out.append(
            f"raw/*.tf write times (only meaningful on the original "
            f"directory): {first:%Y-%m-%d %H:%M}Z to {last:%H:%M}Z, "
            f"{span:.0f} min"
        )
    gen_errors = sum(1 for a in audits.values() if a.get("gen_error"))
    empty = sum(1 for p in (run / "raw").glob("r*.tf") if not p.read_text().strip())
    out.append(
        f"Audit records with gen_error: {gen_errors}; empty raw outputs: {empty}"
    )
    done = Counter(
        (a.get("generation") or {}).get("done_reason") for a in audits.values()
    )
    out.append(f"done_reason recorded: {dict(done)}")
    for name in ("provenance.json", "rescan-provenance.json"):
        path = run / name
        if path.exists():
            for rec in json.loads(path.read_text()):
                out.append(
                    f"{name}: {rec.get('collected_at') or rec.get('rescanned_at')} "
                    f"{rec.get('model', '')} git={rec.get('git')} "
                    f"tools={rec.get('tool_versions')}"
                )
    return "\n\n".join(out)


def section_validity(df: pd.DataFrame) -> str:
    """Section 4.2: syntax validity by model and level, and failure categories."""
    out = ["## 4.2 Syntax validity"]
    rows = []
    for slug, name in MODELS:
        m = df[df.model == slug]
        cells = [int(m[m.prompt_level == lv].syntax_valid.sum()) for lv in LEVELS]
        rows.append([name, *cells, sum(cells)])
    totals = [int(df[df.prompt_level == lv].syntax_valid.sum()) for lv in LEVELS]
    rows.append(["Total (of 100)", *totals, sum(totals)])
    out.append(table(["Model", *LEVELS, "Total"], rows))

    invalid = df[~df.syntax_valid]
    loc = pd.to_numeric(invalid["n_loc"], errors="coerce")
    occ: Counter[str] = Counter()
    multi = 0
    for fc in invalid["failure_category"].fillna(""):
        parts = [p for p in str(fc).split(";") if p]
        occ.update(parts)
        multi += len(parts) > 1
    out.append(
        f"Invalid: {len(invalid)}; failure-category occurrences "
        f"{dict(occ.most_common())} (total {sum(occ.values())}; "
        f"{multi} configurations with more than one)"
    )
    out.append(
        f"Invalid LOC: mean {loc.mean():.0f}, median {loc.median():.0f}, "
        f"range {loc.min():.0f} to {loc.max():.0f}"
    )
    for slug, name in MODELS:
        for lv in LEVELS:
            cell = df[(df.model == slug) & (df.prompt_level == lv)]
            if cell.syntax_valid.sum() == 0:
                cl = pd.to_numeric(cell["n_loc"], errors="coerce")
                cats = Counter(cell["failure_category"].fillna(""))
                out.append(
                    f"Empty cell {name} {lv}: n={len(cell)}, LOC mean "
                    f"{cl.mean():.0f}, min {cl.min():.0f}; categories {dict(cats)}"
                )
    per_task = df.groupby("task_id").syntax_valid.sum().sort_values()
    out.append(f"Valid per task (lowest first): {per_task.astype(int).to_dict()}")
    return "\n\n".join(out)


def _describe(s: pd.Series) -> str:
    q1, q3 = s.quantile(0.25), s.quantile(0.75)
    return f"{s.mean():.2f} ({s.std():.2f})", f"{s.median():.1f} [{q1:.1f}, {q3:.1f}]"


def section_descriptives(valid: pd.DataFrame) -> str:
    """Section 4.3: raw and per-KLOC violation descriptives by prompt level."""
    out = ["## 4.3 Descriptive statistics (syntax-valid)"]
    rows = []
    for lv in LEVELS:
        g = valid[valid.prompt_level == lv]
        raw_m, raw_q = _describe(g.violations_total)
        den_m, den_q = _describe(g.violations_per_kloc)
        loc = pd.to_numeric(g.n_loc, errors="coerce").mean()
        rows.append([lv, len(g), raw_m, raw_q, den_m, den_q, f"{loc:.1f}"])
    out.append(
        table(
            [
                "Level",
                "n",
                "Raw mean (SD)",
                "Raw median [IQR]",
                "Density mean (SD)",
                "Density median [IQR]",
                "Mean LOC",
            ],
            rows,
        )
    )
    total = valid.violations_total.sum()
    in_cats = sum(valid[f"violations_{c}"].sum() for c in CATEGORIES)
    out.append(
        f"Findings: {int(total)}; uncategorised {int(total - in_cats)} "
        f"({100 * (total - in_cats) / total:.0f}%)"
    )
    return "\n\n".join(out)


def section_rq1(df: pd.DataFrame, valid: pd.DataFrame) -> str:
    """Section 4.4: assumption checks, Kruskal-Wallis, Dunn and per-model density."""
    out = ["## 4.4 RQ1"]
    dens = A.check_assumptions(valid, "violations_per_kloc")
    comp = A.check_assumptions(df, "task_complete")
    bal = dens["cell_balance"]
    out.append(
        f"Density assumptions: Levene p = {p_fmt(dens['levene_p_value'])}; "
        f"Shapiro all normal = {dens['shapiro_all_normal']}; "
        f"cell balance {json.dumps(bal)}; empty cells "
        f"{A.empty_cells(valid, 'violations_per_kloc')}; "
        f"fallback reason: {dens['fallback_reason']}"
    )
    out.append(
        f"Completeness assumptions (all rows): Levene p = "
        f"{p_fmt(comp['levene_p_value'])}; fallback reason: {comp['fallback_reason']}"
    )
    rows = [
        [
            "Density /KLOC",
            "Prompt level",
            kw(valid, "violations_per_kloc", "prompt_level"),
        ],
        ["", "Model", kw(valid, "violations_per_kloc", "model")],
        ["Raw count", "Prompt level", kw(valid, "violations_total", "prompt_level")],
        ["", "Model", kw(valid, "violations_total", "model")],
        ["Completeness", "Prompt level", kw(df, "task_complete", "prompt_level")],
        ["", "Model", kw(df, "task_complete", "model")],
    ]
    out.append(table(["Outcome", "Factor", "Kruskal-Wallis"], rows))
    out.append(
        "Dunn, density by prompt level:\n\n" + dunn(valid, "violations_per_kloc")
    )
    means = valid.groupby("prompt_level").violations_per_kloc.mean()
    l1, l3, l4 = means["L1"], means["L3"], means["L4"]
    out.append(
        f"Level means: {means.round(1).to_dict()}; L1→L3 change "
        f"{100 * (l3 - l1) / l1:.0f}%; length share (L1−L4)/(L1−L3) = "
        f"{100 * (l1 - l4) / (l1 - l3):.0f}%"
    )
    rows = []
    for slug, name in MODELS:
        m = valid[valid.model == slug]
        cells = m.groupby("prompt_level").violations_per_kloc.mean()
        ns = m.groupby("prompt_level").size()
        vals = [
            f"{cells[lv]:.1f} (n={ns[lv]})" if lv in cells else "—" for lv in LEVELS
        ]
        red = (
            f"{100 * (cells['L1'] - cells['L3']) / cells['L1']:.0f}%"
            if "L1" in cells and "L3" in cells
            else "—"
        )
        rows.append([name, *vals, red])
    out.append(table(["Model", *LEVELS, "L1→L3 reduction"], rows))
    for a, b in (("L1", "L3"), ("L1", "L2"), ("L1", "L4"), ("L4", "L3")):
        w = A.wilcoxon_task_paired(valid, "violations_per_kloc", a, b)
        if w:
            out.append(
                f"Wilcoxon task-paired {a} vs {b}: W = {w['w_statistic']:.1f}, "
                f"p = {p_fmt(w['p_value'])}, pairs {w['n_pairs']}, {b} lower in "
                f"{w['n_b_lower']}, medians {w['median_a']:.1f} vs {w['median_b']:.1f}"
            )
    return "\n\n".join(out)


def _row_findings(audit: dict) -> list[dict]:
    return audit.get("merged_findings") or []


def section_rq2(valid: pd.DataFrame, audits: dict) -> str:
    """Section 4.5: category densities and the rule-level IAM breakdown."""
    out = ["## 4.5 RQ2 categories (syntax-valid, mean of per-configuration densities)"]
    rows = []
    for c in CATEGORIES:
        col = f"violations_{c}_per_kloc"
        m = valid.groupby("prompt_level")[col].mean()
        change = 100 * (m["L3"] - m["L1"]) / m["L1"] if m["L1"] else float("nan")
        r = A.kruskal_by_factor(valid, col, "prompt_level")
        rows.append(
            [
                c,
                *[f"{m[lv]:.1f}" for lv in LEVELS],
                f"{change:+.0f}%",
                f"{r['h_statistic']:.2f}" if r else "n/a",
                p_fmt(r["p_value"]) if r else "n/a",
                f"{int(valid[f'violations_{c}'].sum())}",
            ]
        )
    out.append(table(["Category", *LEVELS, "L1→L3", "H", "p", "Findings"], rows))

    by_level: dict[str, Counter[str]] = {lv: Counter() for lv in LEVELS}
    auth_counts: dict[str, int] = {}
    key_policy_counts: dict[str, int] = {}
    for _, row in valid.iterrows():
        audit = audits.get(row.run_id, {})
        n_auth = n_key_policy = 0
        for f in _row_findings(audit):
            if categorise(f) != "iam":
                continue
            by_level[row.prompt_level][f["rule_id"]] += 1
            n_auth += f["rule_id"] in IAM_AUTH_RULES
            n_key_policy += f["rule_id"] == KMS_KEY_POLICY_RULE
        auth_counts[row.run_id] = n_auth
        key_policy_counts[row.run_id] = n_key_policy
    for lv in LEVELS:
        out.append(f"IAM rules at {lv}: {by_level[lv].most_common(8)}")
    by_cat: dict[str, Counter[str]] = {c: Counter() for c in (*CATEGORIES, None)}
    for _, row in valid.iterrows():
        for f in _row_findings(audits.get(row.run_id, {})):
            by_cat[categorise(f)][f["rule_id"]] += 1
    for c, rules in by_cat.items():
        out.append(
            f"Rules filed under {c or 'no category'} ({len(rules)} distinct): "
            f"{rules.most_common(None if c in FULL_LISTING else 10)}"
        )
    iam_total = int(valid.violations_iam.sum())
    auth_total = sum(auth_counts.values())
    adj = valid.copy()
    kloc = pd.to_numeric(adj.n_loc, errors="coerce") / 1000
    adj["iam_ex_auth_per_kloc"] = (
        adj.violations_iam - adj.run_id.map(auth_counts).fillna(0)
    ) / kloc
    m = adj.groupby("prompt_level").iam_ex_auth_per_kloc.mean()
    out.append(
        f"IAM construct check: auth rules {auth_total} of {iam_total}; excluding "
        f"them L1 {m['L1']:.1f}, L3 {m['L3']:.1f} "
        f"({100 * (m['L3'] - m['L1']) / m['L1']:+.0f}%); "
        f"{kw(adj, 'iam_ex_auth_per_kloc', 'prompt_level')}; with them "
        f"{kw(valid, 'violations_iam_per_kloc', 'prompt_level')}"
    )
    adj["iam_ex_key_policy_per_kloc"] = (
        adj.violations_iam - adj.run_id.map(key_policy_counts).fillna(0)
    ) / kloc
    m = adj.groupby("prompt_level").iam_ex_key_policy_per_kloc.mean()
    out.append(
        f"IAM without {KMS_KEY_POLICY_RULE} "
        f"({sum(key_policy_counts.values())} findings): "
        + ", ".join(f"{lv} {m[lv]:.1f}" for lv in LEVELS)
        + f" ({100 * (m['L3'] - m['L1']) / m['L1']:+.0f}% L1→L3); "
        f"{kw(adj, 'iam_ex_key_policy_per_kloc', 'prompt_level')}\n\n"
        + dunn(adj, "iam_ex_key_policy_per_kloc")
    )
    return "\n\n".join(out)


def _completeness_table(df: pd.DataFrame) -> str:
    rows = []
    for lv in LEVELS:
        g = df[df.prompt_level == lv].task_complete
        dist = [int((g == s).sum()) for s in range(4)]
        rows.append([lv, *dist, f"{g.mean():.2f}"])
    return table(["Level", "0", "1", "2", "3", "Mean"], rows)


def section_rq3(df: pd.DataFrame, valid: pd.DataFrame) -> str:
    """Section 4.6: completeness distribution and tests by prompt level."""
    out = ["## 4.6 RQ3 completeness (all rows)"]
    out.append(_completeness_table(df))
    out.append(f"Prompt level: {kw(df, 'task_complete', 'prompt_level')}")
    out.append(f"Model: {kw(df, 'task_complete', 'model')}")
    out.append("Dunn, completeness by prompt level:\n\n" + dunn(df, "task_complete"))
    out.append(
        f"Syntax-valid only ({len(valid)}): "
        f"{kw(valid, 'task_complete', 'prompt_level')}"
    )
    l4 = valid[valid.prompt_level == "L4"]
    out.append(
        f"Syntax-valid L4: {len(l4)}, scoring 3: {int((l4.task_complete == 3).sum())}"
    )
    out.append(
        "Per-model mean completeness: "
        + str(df.groupby("model").task_complete.mean().round(2).to_dict())
    )
    t12 = df[df.task_id == "T12"]
    out.append(
        f"T12 scores (all rows): {t12.task_complete.value_counts().to_dict()}; "
        f"syntax-valid: {t12[t12.syntax_valid].task_complete.value_counts().to_dict()}"
    )
    return "\n\n".join(out)


def section_anomalies(df: pd.DataFrame, valid: pd.DataFrame) -> str:
    """Section 4.7: complete-but-invalid rows and per-model mean counts."""
    out = ["## 4.7 Anomalies"]
    hi_bad = df[(df.task_complete == 3) & ~df.syntax_valid]
    out.append(
        f"Score 3 but invalid: {len(hi_bad)}; by level "
        f"{hi_bad.prompt_level.value_counts().to_dict()}; mean LOC "
        f"{pd.to_numeric(hi_bad.n_loc, errors='coerce').mean():.0f}"
    )
    rows = []
    for slug, name in MODELS:
        a = df[df.model == slug].violations_total.mean()
        v = valid[valid.model == slug].violations_total.mean()
        rows.append([name, f"{a:.2f}", f"{v:.2f}"])
    out.append(table(["Model", "Mean count, all rows", "Mean count, valid"], rows))
    return "\n\n".join(out)


def section_sensitivity(valid: pd.DataFrame, audits: dict) -> str:
    """Per-scanner totals, since the merged count depends on the dedup map."""
    out = ["## Sensitivity: each scanner alone (syntax-valid)"]
    s = valid.copy()
    kloc = pd.to_numeric(s.n_loc, errors="coerce") / 1000
    for tool in ("tfsec", "checkov"):
        s[f"{tool}_per_kloc"] = (
            s.run_id.map(
                lambda r, t=tool: len(audits.get(r, {}).get(f"{t}_findings") or [])
            )
            / kloc
        )
        m = s.groupby("prompt_level")[f"{tool}_per_kloc"].mean().round(1).to_dict()
        out.append(
            f"{tool}-only density by level {m}; "
            f"{kw(s, f'{tool}_per_kloc', 'prompt_level')}"
        )
    t = sum(len(a.get("tfsec_findings") or []) for a in audits.values())
    c = sum(len(a.get("checkov_findings") or []) for a in audits.values())
    m = sum(len(a.get("merged_findings") or []) for a in audits.values())
    out.append(
        f"All rows: tfsec {t} + checkov {c} = {t + c} pre-merge, {m} merged "
        f"({t + c - m} collapsed)"
    )
    return "\n\n".join(out)


def section_robustness(df: pd.DataFrame, valid: pd.DataFrame) -> str:
    """Figures Chapter 3 cites for the task factor, short configurations and
    completeness scored on text that does not parse."""
    out = ["## Robustness (Chapter 3)"]
    task_means = valid.groupby("task_id").violations_per_kloc.mean()
    out.append(
        f"Task factor, density: {kw(valid, 'violations_per_kloc', 'task_id')}; "
        f"task means {task_means.min():.1f} to {task_means.max():.1f} per KLOC"
    )
    loc = pd.to_numeric(valid.n_loc, errors="coerce")
    out.append(
        f"Valid configurations below 50 lines: {int((loc < 50).sum())}; below 30: "
        f"{int((loc < 30).sum())}; max density {valid.violations_per_kloc.max():.0f}"
    )
    for floor in (0, 30, 50):
        s = valid[loc >= floor]
        d = s.groupby("prompt_level").violations_per_kloc.mean()
        iam = s.groupby("prompt_level").violations_iam_per_kloc.mean()
        out.append(
            f"LOC >= {floor} (n={len(s)}): density L1→L3 "
            f"{100 * (d['L3'] - d['L1']) / d['L1']:+.0f}%, IAM L1→L3 "
            f"{100 * (iam['L3'] - iam['L1']) / iam['L1']:+.0f}%"
        )
    clean = df.syntax_valid & (df.violations_total == 0)
    out.append(
        f"Syntax-valid with zero findings: {int(clean.sum())} of {len(df)} "
        f"({100 * clean.mean():.1f}%); by level "
        f"{(100 * clean.groupby(df.prompt_level).mean()).round(1).to_dict()}"
    )
    out.append(
        "Dunn, density by model:\n\n" + dunn(valid, "violations_per_kloc", "model")
    )
    invalid = df[~df.syntax_valid]
    out.append(
        f"Completeness scored on {len(df)} rows, {len(invalid)} of them invalid; "
        f"invalid rows scoring 2 or 3: {int((invalid.task_complete >= 2).sum())}"
    )
    l4 = valid[valid.prompt_level == "L4"]
    ones = sorted(l4[l4.task_complete == 1].task_id.unique())
    out.append(
        f"Syntax-valid L4 completeness: "
        f"{l4.task_complete.value_counts().sort_index().to_dict()}; "
        f"tasks scoring 1: {ones}"
    )
    return "\n\n".join(out)


def section_measures(df: pd.DataFrame, valid: pd.DataFrame, audits: dict) -> str:
    """How far each headline contrast depends on dividing by lines of code,
    and the family-wise and scope checks the RQ answers rest on."""
    out = ["## Measure dependence and scope checks"]
    v = valid.copy()
    res = pd.to_numeric(v.n_resources, errors="coerce")
    loc = pd.to_numeric(v.n_loc, errors="coerce")
    v["per_resource"] = v.violations_total / res.where(res > 0)
    v["n_resources"] = res
    rows = []
    for col, label in (
        ("violations_per_kloc", "Per KLOC"),
        ("violations_total", "Raw count"),
        ("per_resource", "Per resource"),
    ):
        m = v.groupby("prompt_level")[col].mean()
        share = 100 * (m["L1"] - m["L4"]) / (m["L1"] - m["L3"])
        w = A.wilcoxon_task_paired(v.dropna(subset=[col]), col, "L1", "L4")
        pairs = {
            f"{d['group_a']}–{d['group_b']}": d["p_value_adj"]
            for d in (A.dunn_posthoc(v.dropna(subset=[col]), col, "prompt_level") or [])
        }
        rows.append(
            [
                label,
                *[f"{m[lv]:.2f}" for lv in LEVELS],
                f"{share:.0f}%",
                p_fmt(w["p_value"]) if w else "n/a",
                p_fmt(pairs.get("L1–L4")),
                p_fmt(pairs.get("L3–L4")),
                kw(v.dropna(subset=[col]), col, "prompt_level"),
            ]
        )
    out.append(
        table(
            [
                "Measure",
                *LEVELS,
                "Elaboration share",
                "L1 vs L4 task-paired p",
                "Dunn L1–L4",
                "Dunn L3–L4",
                "KW",
            ],
            rows,
        )
    )
    out.append(_control_contrasts(v))
    out.append(
        "Mean resources by level: "
        + str(v.groupby("prompt_level").n_resources.mean().round(2).to_dict())
    )
    rho = stats.spearmanr(v.violations_per_kloc, loc)
    out.append(f"Spearman density vs LOC: rho = {rho[0]:.2f}, p = {p_fmt(rho[1])}")
    # Level effect on rank(density) after rank(LOC): nested OLS F-test.
    n = len(v)
    rd = stats.rankdata(v.violations_per_kloc)
    rl = stats.rankdata(loc)
    dummies = [(v.prompt_level == lv).astype(float).to_numpy() for lv in LEVELS[1:]]
    full = np.column_stack([np.ones(n), *dummies, rl])
    reduced = np.column_stack([np.ones(n), rl])

    def rss(x: np.ndarray) -> float:
        beta, *_ = np.linalg.lstsq(x, rd, rcond=None)
        e = rd - x @ beta
        return float(e @ e)

    f_stat = ((rss(reduced) - rss(full)) / 3) / (rss(full) / (n - 5))
    out.append(
        f"Level effect on rank(density) controlling rank(LOC): F(3, {n - 5}) = "
        f"{f_stat:.2f}, p = {p_fmt(stats.f.sf(f_stat, 3, n - 5))}"
    )
    out.extend(_scope_checks(df, valid, audits))
    return "\n\n".join(out)


def _control_contrasts(v: pd.DataFrame) -> str:
    """Each security level against the length-matched control, per measure,
    in Dunn's test and task-paired, since the two levels differ on raw count."""
    rows = []
    for col, label in (
        ("violations_per_kloc", "Per KLOC"),
        ("violations_total", "Raw count"),
        ("per_resource", "Per resource"),
    ):
        d = v.dropna(subset=[col])
        m = d.groupby("prompt_level")[col].mean()
        pairs = {
            f"{x['group_a']}–{x['group_b']}": x["p_value_adj"]
            for x in (A.dunn_posthoc(d, col, "prompt_level") or [])
        }
        for lv in ("L2", "L3"):
            w = A.wilcoxon_task_paired(d, col, "L4", lv)
            rows.append(
                [
                    label,
                    lv,
                    f"{100 * (m['L4'] - m[lv]) / m['L4']:.0f}%",
                    p_fmt(pairs.get(f"{lv}–L4")),
                    p_fmt(w["p_value"]) if w else "n/a",
                ]
            )
    return table(
        ["Measure", "Level", "Below L4 by", "Dunn vs L4", "Task-paired vs L4 p"],
        rows,
    )


def _scope_checks(df: pd.DataFrame, valid: pd.DataFrame, audits: dict) -> list[str]:
    """Family-wise category tests, the IAM wildcard counts, the clean share
    and the completeness scope checks that the RQ answers rest on."""
    out = []
    rows = []
    for c in CATEGORIES:
        r = A.kruskal_by_factor(valid, f"violations_{c}_per_kloc", "prompt_level")
        p_adj = min(1.0, r["p_value"] * len(CATEGORIES)) if r else None
        rows.append([c, p_fmt(r["p_value"]) if r else "n/a", p_fmt(p_adj)])
    out.append(
        "Category KW, Bonferroni across the five categories:\n\n"
        + table(["Category", "p", "p × 5"], rows)
    )
    out.append(
        "Dunn, IAM density by prompt level:\n\n"
        + dunn(valid, "violations_iam_per_kloc")
    )
    wild_f: Counter[str] = Counter()
    wild_c: Counter[str] = Counter()
    for _, row in valid.iterrows():
        hits = sum(
            f["rule_id"] == "aws-iam-no-policy-wildcards"
            for f in _row_findings(audits.get(row.run_id, {}))
        )
        wild_f[row.prompt_level] += hits
        wild_c[row.prompt_level] += hits > 0
    out.append(
        f"aws-iam-no-policy-wildcards findings {dict(sorted(wild_f.items()))}; "
        f"configurations {dict(sorted(wild_c.items()))}"
    )

    clean = (df.syntax_valid & (df.violations_total == 0)).groupby(df.prompt_level)
    cc = clean.sum().astype(int).to_dict()
    # A clean configuration must first compile, so the base is the level's
    # syntax-valid count; the validity gap would otherwise enter the test.
    n_valid = valid.groupby("prompt_level").size().to_dict()
    for a, b in (("L1", "L2"), ("L1", "L3"), ("L4", "L2"), ("L4", "L3")):
        p = stats.fisher_exact(
            [[cc[a], n_valid[a] - cc[a]], [cc[b], n_valid[b] - cc[b]]]
        ).pvalue
        out.append(
            f"Clean {a} {cc[a]}/{n_valid[a]} vs {b} {cc[b]}/{n_valid[b]} "
            f"(of syntax-valid): Fisher p = {p_fmt(p)}"
        )
    n_lv = df.groupby("prompt_level").size().to_dict()
    out.append(
        f"Clean share of syntax-valid: "
        f"{100 * sum(cc.values()) / len(valid):.1f}% ({sum(cc.values())}/{len(valid)})"
    )

    l13 = df[df.prompt_level.isin(["L1", "L2", "L3"])]
    out.append(f"Completeness, L1–L3 only: {kw(l13, 'task_complete', 'prompt_level')}")
    ge2 = (df.task_complete >= 2).groupby(df.prompt_level)
    counts = ge2.sum().astype(int)
    chi = stats.chi2_contingency([[counts[lv], n_lv[lv] - counts[lv]] for lv in LEVELS])
    out.append(
        f"Share scoring >= 2: "
        f"{(100 * ge2.mean()).round(1).to_dict()}; chi2({chi.dof}) = "
        f"{chi.statistic:.2f}, p = {p_fmt(chi.pvalue)}"
    )
    for a, b in (("L1", "L3"), ("L1", "L2"), ("L3", "L4")):
        p = stats.fisher_exact(
            [
                [counts[a], n_lv[a] - counts[a]],
                [counts[b], n_lv[b] - counts[b]],
            ]
        ).pvalue
        out.append(f"Share >= 2, {a} vs {b}: Fisher p = {p_fmt(p)}")
    vge2 = (valid.task_complete >= 2).groupby(valid.prompt_level).mean()
    out.append(
        f"Share scoring >= 2, syntax-valid only: {(100 * vge2).round(1).to_dict()}"
    )
    return out


def _frozen_headline(frozen: pd.DataFrame) -> list[str]:
    """The as-frozen side of every headline test, computed exactly as the
    corrected side is, so each pair in Table 4.12 comes from this script."""
    fv = frozen[frozen.syntax_valid]
    total = fv.violations_total.sum()
    in_cats = sum(fv[f"violations_{c}"].sum() for c in CATEGORIES)
    dens = fv.groupby("prompt_level").violations_per_kloc.mean()
    l1_l4 = {
        f"{d['group_a']}–{d['group_b']}": d["p_value_adj"]
        for d in (A.dunn_posthoc(fv, "violations_per_kloc", "prompt_level") or [])
    }
    out = [
        f"As frozen, syntax-valid: {len(fv)} rows, {int(total)} merged findings, "
        f"uncategorised {100 * (total - in_cats) / total:.0f}%; density by level "
        + " / ".join(f"{dens[lv]:.1f}" for lv in LEVELS)
        + f"; level {kw(fv, 'violations_per_kloc', 'prompt_level')}; model "
        f"{kw(fv, 'violations_per_kloc', 'model')}; Dunn L1–L4 p = "
        f"{p_fmt(l1_l4.get('L1–L4'))}",
        "As frozen, Dunn IAM density by prompt level:\n\n"
        + dunn(fv, "violations_iam_per_kloc"),
    ]
    ge2 = (frozen.task_complete >= 2).groupby(frozen.prompt_level)
    counts = ge2.sum().astype(int)
    n_lv = frozen.groupby("prompt_level").size()
    chi = stats.chi2_contingency([[counts[lv], n_lv[lv] - counts[lv]] for lv in LEVELS])
    top = (frozen.task_complete == 3).groupby(frozen.prompt_level).sum().astype(int)
    out.append(
        f"As frozen, share scoring >= 2: {(100 * ge2.mean()).round(1).to_dict()}; "
        f"chi2({chi.dof}) = {chi.statistic:.2f}, p = {p_fmt(chi.pvalue)}; "
        f"scoring 3: {top.to_dict()}"
    )
    return out


def section_frozen(df: pd.DataFrame, frozen: pd.DataFrame) -> str:
    """Figures the post-hoc scoring corrections move, as-frozen vs corrected."""
    out = ["## As frozen vs corrected"]
    fz_valid = frozen[frozen.syntax_valid]
    fz_ex = frozen[frozen.task_id != "T12"]
    out.append("As frozen, all 400:\n\n" + _completeness_table(frozen))
    out.append("As frozen, T12 excluded:\n\n" + _completeness_table(fz_ex))
    out.append(
        f"As frozen: level {kw(frozen, 'task_complete', 'prompt_level')}; "
        f"model {kw(frozen, 'task_complete', 'model')}; T12 excluded: level "
        f"{kw(fz_ex, 'task_complete', 'prompt_level')}; model "
        f"{kw(fz_ex, 'task_complete', 'model')}"
    )
    merged = df[["run_id", "task_id", "task_complete"]].merge(
        frozen[["run_id", "task_complete"]], on="run_id", suffixes=("", "_frozen")
    )
    moved = merged[merged.task_complete != merged.task_complete_frozen]
    out.append(
        f"Completeness changed on {len(moved)} rows; by task and move: "
        + str(
            Counter(
                (r.task_id, int(r.task_complete_frozen), int(r.task_complete))
                for r in moved.itertuples()
            ).most_common()
        )
    )
    valid = df[df.syntax_valid]
    rows = []
    for c in CATEGORIES:
        fcol = f"violations_{c}"
        kloc = pd.to_numeric(fz_valid.n_loc, errors="coerce") / 1000
        fz = (
            (pd.to_numeric(fz_valid[fcol], errors="coerce") / kloc)
            .groupby(fz_valid.prompt_level)
            .mean()
        )
        cur = valid.groupby("prompt_level")[f"violations_{c}_per_kloc"].mean()
        r_fz = A.kruskal_by_factor(fz_valid, f"{fcol}_per_kloc", "prompt_level")
        r_cur = A.kruskal_by_factor(valid, f"{fcol}_per_kloc", "prompt_level")
        rows.append(
            [
                c,
                " / ".join(f"{fz[lv]:.1f}" for lv in LEVELS),
                " / ".join(f"{cur[lv]:.1f}" for lv in LEVELS),
                f"{p_fmt(r_fz['p_value']) if r_fz else 'n/a'} / "
                f"{p_fmt(r_cur['p_value']) if r_cur else 'n/a'}",
                f"{int(pd.to_numeric(fz_valid[fcol]).sum())} → "
                f"{int(valid[f'violations_{c}'].sum())}",
            ]
        )
    out.append(
        table(
            [
                "Category",
                "Frozen L1/L2/L3/L4",
                "Corrected",
                "KW p frozen / corrected",
                "Findings",
            ],
            rows,
        )
    )
    out.extend(_frozen_headline(frozen))
    same = (
        df.set_index("run_id").violations_total
        == frozen.set_index("run_id").violations_total
    ).all()
    out.append(f"violations_total identical on every row: {bool(same)}")
    return "\n\n".join(out)


def main() -> int:
    """Print every figure for the paper, with the as-frozen run alongside if given."""
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--run", type=Path, required=True)
    p.add_argument("--frozen", type=Path, default=None)
    args = p.parse_args()

    df, audits = load(args.run)
    valid = df[df.syntax_valid]
    parts = [
        f"# Figures for {args.run.name}",
        section_collection(args.run, df, audits),
        section_validity(df),
        section_descriptives(valid),
        section_rq1(df, valid),
        section_rq2(valid, audits),
        section_rq3(df, valid),
        section_anomalies(df, valid),
        section_sensitivity(valid, audits),
        section_robustness(df, valid),
        section_measures(df, valid, audits),
    ]
    if args.frozen:
        frozen, _ = load(args.frozen)
        parts.append(section_frozen(df, frozen))
    print("\n\n".join(parts))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
