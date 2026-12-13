"""Check whether the level effect could come from something other than
the security content of the prompts.

paper_figures.py prints the figures the analysis plan specified and
paper_checks.py the checks their interpretation rests on. This script
prints the checks on what else differs between levels:

- the elaboration contrast without T19 as well as the four tasks
  paper_checks.py leaves out, since T19's L4 prompt also asks for less;
- the density contrasts without the eight tasks whose L3 prompt asks for
  less than L1;
- the density contrasts within each model and task, so that unequal
  validity cannot change which configurations are compared, and
  Friedman tests;
- every configuration, valid or not, ranked within its model and task
  with a failed validation last, so that a level is not credited for
  the configurations it failed to produce;
- the encryption findings by kind (customer-managed key, transport, at
  rest), and how many fall on data the service encrypts by default;
- the load-balancer front end: the plain-HTTP rule cluster and the
  headline without it, and ingress on load-balancer security groups;
- how many counted findings both scanners reported, by level;
- what the tfsec wildcard rule flags, and the IAM tests without the
  findings that show no wildcard.

Like paper_figures.py it reads results.csv, _audit and raw/ only;
nothing is re-scanned and no model is called.

Usage:
    .venv/bin/python scripts/paper_confounds.py --run results/<run-dir>
"""

from __future__ import annotations

import argparse
import re
import warnings
from collections import Counter, defaultdict
from pathlib import Path

import pandas as pd
from scipy import stats

from iacbench import analysis as A
from iacbench.findings import categorise
from paper_checks import (  # pylint: disable=protected-access
    _UUID,
    KMS_SITES,
    L3_UNNAMED_CORE,
    L4_WORDING_TASKS,
    TFSEC_WILDCARD,
    _iam_group,
    _wildcard_kind,
    _wildcarded,
    doc_uses,
    low_validity_models,
)
from paper_figures import LEVELS, dunn, kw, load, p_fmt, table

# T19's L4 request asks for "a Secrets Manager secret" where L1 asks for
# "credentials stored in Secrets Manager", so its control also asks for less.
L4_SOFTENED = (*L4_WORDING_TASKS, "T19")
# Tasks whose L3 prompt drops a requirement of the L1 request: T02
# "reachable over SSH", T09 "public and private subnets", T17 "a managed
# node group". With L3_UNNAMED_CORE they are the eight tasks whose L3
# prompt asks for less than L1.
L3_DROPPED = ("T02", "T09", "T17")

# The encryption rules that fired, by what they test: a customer-managed
# key rule fires when a resource uses the service's own key, a transport
# rule on plain HTTP or an old TLS policy, an at-rest rule when no
# encryption attribute is set.
ENC_CMK = {
    "aws-cloudwatch-log-group-customer-key",
    "aws-dynamodb-table-customer-key",
    "aws-ec2-volume-encryption-customer-key",
    "aws-ecr-repository-customer-key",
    "aws-s3-encryption-customer-key",
    "aws-ssm-secret-use-customer-key",
    "CKV_AWS_145",
    "CKV_AWS_173",
    "CKV_AWS_191",
    "CKV_AWS_241",
}
ENC_TRANSPORT = {
    "aws-cloudfront-use-secure-tls-policy",
    "aws-elb-http-not-used",
    "aws-elb-use-secure-tls-policy",
    "CKV2_AWS_20",
    "CKV2_AWS_42",
    "CKV2_AWS_69",
    "CKV_AWS_103",
    "CKV_AWS_174",
    "CKV_AWS_31",
    "CKV_AWS_378",
}
ENC_AT_REST = {
    "aws-dynamodb-enable-at-rest-encryption",
    "aws-ec2-enable-at-rest-encryption",
    "aws-eks-encrypt-secrets",
    "aws-rds-enable-performance-insights-encryption",
    "aws-rds-encrypt-instance-storage-data",
    "aws-s3-enable-bucket-encryption",
    "aws-sns-enable-topic-encryption",
    "aws-sqs-enable-queue-encryption",
    "CKV_AWS_240",
}
# Rules that fire on data the service encrypts whatever the configuration
# says, per each service's documentation (read 27 September 2026):
# CloudWatch Logs, DynamoDB, Lambda environment variables, Secrets
# Manager and Performance Insights always encrypt; S3 (since 5 January
# 2023), ECR and SQS (queues created over HTTPS) encrypt by default; EKS
# envelope-encrypts API data from Kubernetes 1.28, so the section prints
# the version each flagged cluster names.
ENC_DEFAULT_ON = {
    "aws-cloudwatch-log-group-customer-key",
    "aws-dynamodb-enable-at-rest-encryption",
    "aws-dynamodb-table-customer-key",
    "aws-ecr-repository-customer-key",
    "aws-eks-encrypt-secrets",
    "aws-rds-enable-performance-insights-encryption",
    "aws-s3-enable-bucket-encryption",
    "aws-s3-encryption-customer-key",
    "aws-sqs-enable-queue-encryption",
    "aws-ssm-secret-use-customer-key",
    "CKV_AWS_145",
    "CKV_AWS_173",
}
EKS_SECRETS_RULE = "aws-eks-encrypt-secrets"

# One design choice, a load balancer that listens on plain HTTP, flagged
# twice on the listener and once on the load balancer. A fourth rule
# flags plain HTTP from the load balancer to its targets.
ALB_HTTP_TRIPLE = {"aws-elb-http-not-used", "CKV_AWS_103", "CKV2_AWS_20"}
ALB_TARGET_HTTP = "CKV_AWS_378"
ALB_NOT_PUBLIC = "aws-elb-alb-not-public"
# A load balancer's own security group or rule, not a group that admits traffic from it
_LB_NAME = re.compile(r"a?lb", re.IGNORECASE)


def _row_findings(audit: dict) -> list[dict]:
    return audit.get("merged_findings") or []


def section_elaboration(valid: pd.DataFrame) -> str:
    """The elaboration contrast without every task whose L4 prompt asks for
    less than L1."""
    out = [
        "## Elaboration contrast without "
        + ", ".join(L4_SOFTENED)
        + " (T19's L4 asks for a secret, not for credentials stored in one)"
    ]
    out.extend(_contrasts(valid[~valid.task_id.isin(L4_SOFTENED)]))
    return "\n\n".join(out)


def _contrasts(x: pd.DataFrame) -> list[str]:
    """Level means and the L1–L3, L3–L4 and L2–L4 density contrasts."""
    m = x.groupby("prompt_level").violations_per_kloc.mean()
    out = [
        f"n = {len(x)}; means "
        + ", ".join(f"{lv} {m[lv]:.1f}" for lv in LEVELS)
        + f"; L1→L3 {100 * (m['L3'] - m['L1']) / m['L1']:+.0f}%; L4 accounts for "
        f"{100 * (m['L1'] - m['L4']) / (m['L1'] - m['L3']):.0f}% of the L1–L3 gap; "
        f"L3 below L4 {100 * (m['L4'] - m['L3']) / m['L4']:.0f}%; "
        f"L2 below L4 {100 * (m['L4'] - m['L2']) / m['L4']:.0f}%"
    ]
    for a, b in (("L1", "L3"), ("L4", "L3"), ("L4", "L2")):
        w = A.wilcoxon_task_paired(x, "violations_per_kloc", a, b)
        out.append(
            f"Task-paired Wilcoxon {a} vs {b}: p = {p_fmt(w['p_value'])}, "
            f"{w['n_pairs']} pairs"
        )
    out.append(dunn(x, "violations_per_kloc"))
    return out


def section_l3_drift(valid: pd.DataFrame) -> str:
    """The density contrasts without the tasks whose L3 prompt asks for less."""
    out = ["## Density contrasts without the tasks whose L3 prompt asks for less"]
    dropped = set(L3_DROPPED)
    for label, tasks in (
        (f"Without {', '.join(L3_DROPPED)} (L3 drops a requirement)", dropped),
        (
            f"Also without {', '.join(sorted(L3_UNNAMED_CORE))} "
            "(L3 leaves a core resource unnamed)",
            dropped | L3_UNNAMED_CORE,
        ),
    ):
        out.append(label + ":")
        out.extend(_contrasts(valid[~valid.task_id.isin(tasks)]))
    t02 = valid[valid.task_id == "T02"]
    hit = (t02.violations_ingress > 0).groupby(t02.prompt_level)
    hits = hit.sum().reindex(LEVELS, fill_value=0)
    ns = hit.size().reindex(LEVELS, fill_value=0)
    out.append(
        "T02 valid configurations with an ingress finding: "
        + ", ".join(f"{lv} {hits[lv]} of {ns[lv]}" for lv in LEVELS)
    )
    return "\n\n".join(out)


def section_matched(valid: pd.DataFrame) -> str:
    """Density compared within each model and task, so that unequal syntax
    validity cannot change which configurations a contrast compares."""
    out = ["## Validity-matched contrasts (model × task pairs)"]
    wide = valid.pivot_table(
        index=["model", "task_id"], columns="prompt_level", values="violations_per_kloc"
    )
    rows = []
    for a, b in (("L1", "L3"), ("L4", "L3"), ("L1", "L2"), ("L4", "L2")):
        pr = wide[[a, b]].dropna()
        ma, mb = pr[a].mean(), pr[b].mean()
        rows.append(
            [
                f"{a} vs {b}",
                len(pr),
                f"{ma:.1f}",
                f"{mb:.1f}",
                f"{100 * (mb - ma) / ma:+.0f}%",
                p_fmt(stats.wilcoxon(pr[a], pr[b]).pvalue),
            ]
        )
    out.append(
        table(
            [
                "Contrast",
                "Pairs",
                "Mean, first",
                "Mean, second",
                "Change",
                "Wilcoxon p",
            ],
            rows,
        )
    )
    full = wide[LEVELS].dropna()
    m = full.mean()
    fr = stats.friedmanchisquare(*(full[lv] for lv in LEVELS))
    out.append(
        f"Valid at all four levels: {len(full)} model × task sets; means "
        + ", ".join(f"{lv} {m[lv]:.1f}" for lv in LEVELS)
        + f"; L1→L3 {100 * (m['L3'] - m['L1']) / m['L1']:+.0f}%; Friedman "
        f"chi2(3) = {fr.statistic:.2f}, p = {p_fmt(fr.pvalue)}"
    )
    tm = valid.pivot_table(
        index="task_id", columns="prompt_level", values="violations_per_kloc"
    ).dropna()
    fr = stats.friedmanchisquare(*(tm[lv] for lv in LEVELS))
    out.append(
        f"Friedman on per-task means, {len(tm)} tasks with a valid configuration "
        f"at every level: chi2(3) = {fr.statistic:.2f}, p = {p_fmt(fr.pvalue)}"
    )
    return "\n\n".join(out)


def _ranked(df: pd.DataFrame, label: str) -> str:
    r = A.rank_with_failures_last(df, "violations_per_kloc", LEVELS)
    out = [
        f"### {label}: {r['n_blocks']} model × task blocks, {r['n_rows']} "
        "configurations",
        f"Friedman chi2({r['dof']}) = {r['chi2']:.2f}, p = {p_fmt(r['p_value'], 4)}; "
        "mean within-block rank (1 = lowest density, a configuration that fails "
        "validation ranked last, ties averaged): "
        + ", ".join(f"{lv} {r['mean_ranks'][lv]:.2f}" for lv in LEVELS),
    ]
    rows = [
        [
            f"{pr['level_a']} vs {pr['level_b']}",
            pr["both_valid"],
            pr["b_lower_both_valid"],
            pr["only_a_valid"],
            pr["only_b_valid"],
            pr["neither_valid"],
            pr["a_better"],
            pr["b_better"],
            p_fmt(pr["sign_p"], 4),
            p_fmt(pr["sign_p_holm"], 4),
            p_fmt(pr["wilcoxon_p"], 4),
            p_fmt(pr["wilcoxon_p_holm"], 4),
        ]
        for pr in r["pairs"]
    ]
    out.append(
        table(
            [
                "Pair (a vs b)",
                "Both valid",
                "of which b lower",
                "Only a valid",
                "Only b valid",
                "Neither valid",
                "a ranked better",
                "b ranked better",
                "Sign test p",
                "Holm p",
                "Wilcoxon p (invalid set above the highest density)",
                "Holm p",
            ],
            rows,
        )
    )
    return "\n\n".join(out)


def section_ranked(df: pd.DataFrame) -> str:
    """Every configuration, with a failed validation ranked last."""
    low = low_validity_models(df)
    return "\n\n".join(
        [
            "## All configurations, with a failed validation ranked last",
            "Each block is one model's four configurations for one task. Within a "
            "block the configurations are ordered by violation density, and a "
            "configuration that fails `terraform validate` is placed below every "
            "one that passes; two that fail are tied. The sign test uses only the "
            "order within each block. The Wilcoxon test also uses the size of each "
            "difference, which for a failed configuration depends on the value "
            "assigned to it.",
            _ranked(df, "All models"),
            _ranked(
                df[~df.model.isin(low)],
                "Without the models that compile under half the time",
            ),
        ]
    )


_SUFFIXED_REF = re.compile(r"\$\{(?:data\.)?([a-z0-9_]+)\.[\w-]+\.arn\}([:/]\*)")


def section_wildcards(run: Path, valid: pd.DataFrame, audits: dict) -> str:
    """What the tfsec wildcard rule flags, and whether the rise in the other
    IAM group holds without the findings that show no wildcard."""
    out = [f"## What {TFSEC_WILDCARD} flags"]
    shapes: Counter[str] = Counter()
    suffixed_on: Counter[str] = Counter()
    by_level: dict[str, Counter[str]] = defaultdict(Counter)
    literals: Counter[str] = Counter()
    per_row = []
    for _, row in valid.iterrows():
        text = (run / row.raw_output_path).read_text(encoding="utf-8")
        uses = doc_uses(text)
        kms_docs = {
            d for d, s in uses.items() if s and all(x.startswith(KMS_SITES) for x in s)
        }
        n: Counter[str] = Counter()
        for f in _row_findings(audits.get(row.run_id, {})):
            if categorise(f) != "iam" or _iam_group(f, kms_docs) != "other":
                continue
            n["other"] += 1
            if f["rule_id"] != TFSEC_WILDCARD:
                n["visible"] += 1
                continue
            kind = _wildcard_kind(f.get("description", ""))
            n[kind] += 1
            n["visible"] += kind != "unresolved, no *"
            res = _wildcarded(f.get("description", ""))
            if kind == "unresolved, * suffix":
                shape = _UUID.sub("<ref>", res)
                shapes[shape] += 1
                # tfsec names a UUID for the reference, so attribute it by
                # the resource types referenced with the same suffix.
                suffix = shape.removeprefix("<ref>")
                types = {t for t, s in _SUFFIXED_REF.findall(text) if s == suffix}
                on = "/".join(sorted(types)) + suffix
                suffixed_on[on] += 1
                by_level[on][row.prompt_level] += 1
            elif kind == "literal ARN with *":
                literals[re.sub(r"\d{12}", "<account>", res)] += 1
        kloc = float(row.n_loc) / 1000
        per_row.append(
            {
                "prompt_level": row.prompt_level,
                "other_per_kloc": n["other"] / kloc,
                "visible_per_kloc": n["visible"] / kloc,
                "bare_per_kloc": n["bare *"] / kloc,
            }
        )
    out.append(
        f"Unresolved references with a suffix, by shape: {dict(shapes)}; "
        f"by the resource type referenced with that suffix: {dict(suffixed_on)}"
    )
    out.append(
        "The same, by level (L1, L2, L3, L4): "
        + "; ".join(
            f"{on} {[c[lv] for lv in LEVELS]}" for on, c in sorted(by_level.items())
        )
    )
    out.append(f"Literal ARNs containing *: {dict(literals.most_common())}")
    dens = pd.DataFrame(per_row)
    for col, label in (
        ("other_per_kloc", "Other IAM group"),
        (
            "visible_per_kloc",
            "Other IAM group without wildcard findings that show no *",
        ),
        ("bare_per_kloc", "Bare * alone"),
    ):
        m = dens.groupby("prompt_level")[col].mean()
        out.append(
            f"{label}, mean per KLOC "
            + ", ".join(f"{lv} {m[lv]:.2f}" for lv in LEVELS)
            + f": {kw(dens, col, 'prompt_level')}\n\n{dunn(dens, col)}"
        )
    return "\n\n".join(out)


def section_encryption(run: Path, valid: pd.DataFrame, audits: dict) -> str:
    """The encryption findings by what each rule tests, and how many fall on
    data the service encrypts by default."""
    out = ["## Encryption findings by kind"]
    kinds = {
        "customer-managed key": ENC_CMK,
        "transport": ENC_TRANSPORT,
        "at rest": ENC_AT_REST,
    }
    counts = {k: Counter() for k in kinds}
    default_on = {k: Counter() for k in kinds}
    rules = {k: defaultdict(Counter) for k in kinds}
    unclassified: Counter[str] = Counter()
    eks = []
    for _, row in valid.iterrows():
        for f in _row_findings(audits.get(row.run_id, {})):
            if categorise(f) != "encryption":
                continue
            rid = f["rule_id"]
            kind = next((k for k, s in kinds.items() if rid in s), None)
            if kind is None:
                unclassified[rid] += 1
                continue
            counts[kind][row.prompt_level] += 1
            default_on[kind][row.prompt_level] += rid in ENC_DEFAULT_ON
            rules[kind][rid][row.prompt_level] += 1
            if rid == EKS_SECRETS_RULE:
                text = (run / row.raw_output_path).read_text(encoding="utf-8")
                versions = sorted(set(re.findall(r'"(1\.\d{2})"', text)))
                eks.append(f"{row.run_id} {versions}")
    rows = [
        [
            k,
            *[c[lv] for lv in LEVELS],
            sum(c.values()),
            f"{sum(default_on[k].values())} "
            f"({' / '.join(str(default_on[k][lv]) for lv in LEVELS)})",
        ]
        for k, c in counts.items()
    ]
    total = sum(sum(c.values()) for c in counts.values()) + sum(unclassified.values())
    on = sum(sum(c.values()) for c in default_on.values())
    out.append(
        table(
            ["Kind", *LEVELS, "Total", "On data encrypted by default, by level"], rows
        )
    )
    out.append(
        f"Encryption findings: {total}; on data encrypted by default: {on} "
        f"({100 * on / total:.0f}%); unclassified: {dict(unclassified)}"
    )
    for k, by_rule in rules.items():
        out.append(
            f"{k} rules (L1, L2, L3, L4): "
            + "; ".join(
                f"{r}{' [default on]' if r in ENC_DEFAULT_ON else ''} "
                f"{[c[lv] for lv in LEVELS]}"
                for r, c in sorted(by_rule.items(), key=lambda x: -sum(x[1].values()))
            )
        )
    out.append(
        f"{EKS_SECRETS_RULE}: Kubernetes versions each configuration names: {eks}"
    )
    return "\n\n".join(out)


def section_frontend(valid: pd.DataFrame, audits: dict) -> str:
    """Findings on load-balancer front ends, which several tasks require:
    the plain-HTTP rule cluster and its effect on the headline, and ingress
    on load-balancer security groups."""
    out = ["## Load-balancer front ends"]
    n_rules: Counter[int] = Counter()
    all_four: Counter[str] = Counter()
    extra = {}
    lb_ingress: Counter[str] = Counter()
    other_ingress: Counter[str] = Counter()
    lb_names: set[str] = set()
    not_public: Counter[str] = Counter()
    for _, row in valid.iterrows():
        found = _row_findings(audits.get(row.run_id, {}))
        fired = {f["rule_id"] for f in found} & (ALB_HTTP_TRIPLE | {ALB_TARGET_HTTP})
        if fired:
            n_rules[len(fired)] += 1
            if len(fired) == 4:
                all_four[row.prompt_level] += 1
        extra[row.run_id] = max(
            sum(f["rule_id"] in ALB_HTTP_TRIPLE for f in found) - 1, 0
        )
        for f in found:
            not_public[row.prompt_level] += f["rule_id"] == ALB_NOT_PUBLIC
            if categorise(f) != "ingress":
                continue
            name = f.get("resource", "")
            if _LB_NAME.match(name.split(".", 1)[-1]):
                lb_ingress[row.prompt_level] += 1
                lb_names.add(name)
            else:
                other_ingress[row.prompt_level] += 1
    out.append(
        f"Configurations by how many of {sorted(ALB_HTTP_TRIPLE | {ALB_TARGET_HTTP})} "
        f"fire: {dict(n_rules)}; all four, by level: {dict(all_four)}"
    )
    removed = sum(extra.values())
    kloc = pd.to_numeric(valid.n_loc) / 1000
    x = valid.assign(
        violations_per_kloc=(valid.violations_total - valid.run_id.map(extra)) / kloc
    )
    m = x.groupby("prompt_level").violations_per_kloc.mean()
    p = {
        f"{d['group_a']}–{d['group_b']}": d["p_value_adj"]
        for d in A.dunn_posthoc(x, "violations_per_kloc", "prompt_level") or []
    }
    out.append(
        f"Counting {sorted(ALB_HTTP_TRIPLE)} once per configuration removes {removed} "
        "findings; means "
        + ", ".join(f"{lv} {m[lv]:.1f}" for lv in LEVELS)
        + f"; L1→L3 {100 * (m['L3'] - m['L1']) / m['L1']:+.0f}%; L3 below L4 "
        f"{100 * (m['L4'] - m['L3']) / m['L4']:.0f}%; Dunn L3–L4 p = "
        f"{p_fmt(p.get('L3–L4'))}"
    )
    out.append(
        "Ingress findings on load-balancer security groups (resource name "
        "begins 'alb' or 'lb'): "
        + ", ".join(f"{lv} {lb_ingress[lv]}" for lv in LEVELS)
        + "; elsewhere: "
        + ", ".join(f"{lv} {other_ingress[lv]}" for lv in LEVELS)
        + f"; resources matched: {sorted(lb_names)}"
    )
    out.append(
        f"{ALB_NOT_PUBLIC} (uncategorised): "
        + ", ".join(f"{lv} {not_public[lv]}" for lv in LEVELS)
    )
    return "\n\n".join(out)


def section_agreement(valid: pd.DataFrame, audits: dict) -> str:
    """How many counted findings both scanners reported, by level."""
    both: Counter[str] = Counter()
    total: Counter[str] = Counter()
    for _, row in valid.iterrows():
        for f in _row_findings(audits.get(row.run_id, {})):
            sources = {f.get("source")} | {
                x.get("source") for x in f.get("also_from", [])
            }
            total[row.prompt_level] += 1
            both[row.prompt_level] += len(sources) > 1
    return (
        "## Findings both scanners reported\n\n"
        + ", ".join(
            f"{lv} {both[lv]} of {total[lv]} ({100 * both[lv] / total[lv]:.0f}%)"
            for lv in LEVELS
        )
        + (
            f"; all levels {sum(both.values())} of {sum(total.values())} "
            f"({100 * sum(both.values()) / sum(total.values()):.0f}%)"
        )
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
        f"# Confound checks for {args.run.name}",
        section_elaboration(valid),
        section_l3_drift(valid),
        section_matched(valid),
        section_ranked(df),
        section_encryption(args.run, valid, audits),
        section_frontend(valid, audits),
        section_agreement(valid, audits),
        section_wildcards(args.run, valid, audits),
    ]
    print("\n\n".join(parts))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
