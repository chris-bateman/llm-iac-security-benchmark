# Figures for run400_20260919_163636-rescored2

## 4.1 Collection

Rows: 400; syntax-valid: 259

| Model | Slug | served_by | Configurations | Syntax-valid |
|---|---|---|---|---|
| Claude Sonnet 5 | `anthropic/claude-sonnet-5` | Anthropic | 80 | 68 (85%) |
| GPT-5.3-Codex | `openai/gpt-5.3-codex` | OpenAI | 80 | 70 (88%) |
| Gemini 3.6 Flash | `google/gemini-3.6-flash` | Google | 80 | 71 (89%) |
| Llama 4 Scout | `meta-llama/llama-4-scout` | DeepInfra | 80 | 23 (29%) |
| Qwen3-Coder-Next | `qwen/qwen3-coder-next` | Parasail | 80 | 27 (34%) |

Generation seconds: mean 30.4, median 26.8, serial-equivalent 3.37 h

raw/*.tf write times (only meaningful on the original directory): 2026-09-19 06:37Z to 08:06Z, 89 min

Audit records with gen_error: 0; empty raw outputs: 0

done_reason recorded: {None: 400}

provenance.json: 2026-09-19T06:37:11+00:00 anthropic/claude-sonnet-5 git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': False} tools={'terraform': '1.16.1', 'tfsec': 'v1.28.14', 'checkov': '3.3.8'}

provenance.json: 2026-09-19T07:03:54+00:00 google/gemini-3.6-flash git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': False} tools={'terraform': '1.16.1', 'tfsec': 'v1.28.14', 'checkov': '3.3.8'}

provenance.json: 2026-09-19T07:18:17+00:00 meta-llama/llama-4-scout git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': False} tools={'terraform': '1.16.1', 'tfsec': 'v1.28.14', 'checkov': '3.3.8'}

provenance.json: 2026-09-19T07:36:11+00:00 openai/gpt-5.3-codex git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': False} tools={'terraform': '1.16.1', 'tfsec': 'v1.28.14', 'checkov': '3.3.8'}

provenance.json: 2026-09-19T07:48:48+00:00 qwen/qwen3-coder-next git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': False} tools={'terraform': '1.16.1', 'tfsec': 'v1.28.14', 'checkov': '3.3.8'}

rescan-provenance.json: 2026-09-25T21:30:36+00:00  git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': True} tools={'terraform': '1.16.1', 'tfsec': 'v1.28.14', 'checkov': '3.3.8'}

rescan-provenance.json: 2026-09-26T23:27:15+00:00  git={'commit': 'de0300b57b08f85539d23a47fb59cdb94b6000e7', 'dirty': True} tools=None

## 4.2 Syntax validity

| Model | L1 | L2 | L3 | L4 | Total |
|---|---|---|---|---|---|
| Claude Sonnet 5 | 18 | 17 | 13 | 20 | 68 |
| GPT-5.3-Codex | 19 | 16 | 16 | 19 | 70 |
| Gemini 3.6 Flash | 19 | 16 | 16 | 20 | 71 |
| Llama 4 Scout | 10 | 2 | 5 | 6 | 23 |
| Qwen3-Coder-Next | 10 | 4 | 3 | 10 | 27 |
| Total (of 100) | 76 | 55 | 53 | 75 | 259 |

Invalid: 141; failure-category occurrences {'schema.argument': 56, 'syntax': 41, 'schema.block': 26, 'schema.resource': 18, 'runtime': 14, 'schema.variable': 11, 'schema.attribute': 4} (total 170; 24 configurations with more than one)

Invalid LOC: mean 206, median 152, range 26 to 661

Valid per task (lowest first): {'T19': 7, 'T13': 10, 'T16': 10, 'T14': 10, 'T12': 10, 'T11': 11, 'T17': 11, 'T18': 11, 'T10': 12, 'T20': 13, 'T03': 13, 'T15': 14, 'T06': 15, 'T09': 15, 'T01': 16, 'T08': 16, 'T02': 16, 'T04': 16, 'T05': 16, 'T07': 17}

## 4.3 Descriptive statistics (syntax-valid)

| Level | n | Raw mean (SD) | Raw median [IQR] | Density mean (SD) | Density median [IQR] | Mean LOC |
|---|---|---|---|---|---|---|
| L1 | 76 | 8.70 (7.91) | 8.0 [2.0, 11.2] | 72.33 (54.11) | 67.5 [28.2, 99.3] | 135.3 |
| L2 | 55 | 8.00 (6.30) | 6.0 [4.0, 10.5] | 32.49 (24.37) | 25.3 [18.4, 37.0] | 251.5 |
| L3 | 53 | 5.62 (5.09) | 4.0 [2.0, 9.0] | 30.43 (36.84) | 22.2 [9.3, 36.5] | 230.3 |
| L4 | 75 | 7.83 (6.84) | 7.0 [3.0, 10.0] | 47.48 (36.94) | 42.6 [21.5, 63.7] | 167.2 |

Findings: 1986; uncategorised 1347 (68%)

## 4.4 RQ1

Density assumptions: Levene p = 3.42 × 10^-13; Shapiro all normal = False; cell balance {"per_cell_n": [{"model": "anthropic/claude-sonnet-5", "prompt_level": "L1", "n": 18}, {"model": "anthropic/claude-sonnet-5", "prompt_level": "L2", "n": 17}, {"model": "anthropic/claude-sonnet-5", "prompt_level": "L3", "n": 13}, {"model": "anthropic/claude-sonnet-5", "prompt_level": "L4", "n": 20}, {"model": "google/gemini-3.6-flash", "prompt_level": "L1", "n": 19}, {"model": "google/gemini-3.6-flash", "prompt_level": "L2", "n": 16}, {"model": "google/gemini-3.6-flash", "prompt_level": "L3", "n": 16}, {"model": "google/gemini-3.6-flash", "prompt_level": "L4", "n": 20}, {"model": "meta-llama/llama-4-scout", "prompt_level": "L1", "n": 10}, {"model": "meta-llama/llama-4-scout", "prompt_level": "L2", "n": 2}, {"model": "meta-llama/llama-4-scout", "prompt_level": "L3", "n": 5}, {"model": "meta-llama/llama-4-scout", "prompt_level": "L4", "n": 6}, {"model": "openai/gpt-5.3-codex", "prompt_level": "L1", "n": 19}, {"model": "openai/gpt-5.3-codex", "prompt_level": "L2", "n": 16}, {"model": "openai/gpt-5.3-codex", "prompt_level": "L3", "n": 16}, {"model": "openai/gpt-5.3-codex", "prompt_level": "L4", "n": 19}, {"model": "qwen/qwen3-coder-next", "prompt_level": "L1", "n": 10}, {"model": "qwen/qwen3-coder-next", "prompt_level": "L2", "n": 4}, {"model": "qwen/qwen3-coder-next", "prompt_level": "L3", "n": 3}, {"model": "qwen/qwen3-coder-next", "prompt_level": "L4", "n": 10}], "empty_cells": [], "smallest_cell": 2, "largest_cell": 20, "max_min_ratio": 10.0, "imbalanced": true}; empty cells []; fallback reason: cell imbalance: largest cell n=20 vs smallest n=2 (ratio 10.0)

Completeness assumptions (all rows): Levene p = 5.51 × 10^-19; fallback reason: unequal variance across cells (Levene p < 0.05)

| Outcome | Factor | Kruskal-Wallis |
|---|---|---|
| Density /KLOC | Prompt level | H = 40.02, p = 1.05 × 10^-8, η²_H = 0.145, n = 259 |
|  | Model | H = 30.56, p = 3.76 × 10^-6, η²_H = 0.105, n = 259 |
| Raw count | Prompt level | H = 6.13, p = 0.105, η²_H = 0.012, n = 259 |
|  | Model | H = 3.28, p = 0.512, η²_H = 0.000, n = 259 |
| Completeness | Prompt level | H = 116.72, p = 3.93 × 10^-25, η²_H = 0.287, n = 400 |
|  | Model | H = 23.33, p = 1.09 × 10^-4, η²_H = 0.049, n = 400 |

Dunn, density by prompt level:

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 2.27 × 10^-5 | Yes |
| L1 – L3 | 5.29 × 10^-8 | Yes |
| L1 – L4 | 0.0696 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.13 | No |
| L3 – L4 | 0.0034 | Yes |

Level means: {'L1': 72.3, 'L2': 32.5, 'L3': 30.4, 'L4': 47.5}; L1→L3 change -58%; length share (L1−L4)/(L1−L3) = 59%

| Model | L1 | L2 | L3 | L4 | L1→L3 reduction |
|---|---|---|---|---|---|
| Claude Sonnet 5 | 40.9 (n=18) | 23.3 (n=17) | 22.3 (n=13) | 32.9 (n=20) | 46% |
| GPT-5.3-Codex | 70.1 (n=19) | 36.1 (n=16) | 22.6 (n=16) | 40.9 (n=19) | 68% |
| Gemini 3.6 Flash | 77.0 (n=19) | 32.7 (n=16) | 27.4 (n=16) | 46.4 (n=20) | 64% |
| Llama 4 Scout | 125.4 (n=10) | 90.8 (n=2) | 93.5 (n=5) | 117.9 (n=6) | 25% |
| Qwen3-Coder-Next | 71.4 (n=10) | 26.7 (n=4) | 18.5 (n=3) | 48.9 (n=10) | 74% |

Wilcoxon task-paired L1 vs L3: W = 7.0, p = 7.25 × 10^-5, pairs 19, L3 lower in 17, medians 66.5 vs 26.5

Wilcoxon task-paired L1 vs L2: W = 6.0, p = 2.67 × 10^-5, pairs 20, L2 lower in 17, medians 72.2 vs 28.3

Wilcoxon task-paired L1 vs L4: W = 10.0, p = 8.20 × 10^-5, pairs 20, L4 lower in 16, medians 72.2 vs 47.7

Wilcoxon task-paired L4 vs L3: W = 20.0, p = 0.00141, pairs 19, L3 lower in 16, medians 44.4 vs 26.5

## 4.5 RQ2 categories (syntax-valid, mean of per-configuration densities)

| Category | L1 | L2 | L3 | L4 | L1→L3 | H | p | Findings |
|---|---|---|---|---|---|---|---|---|
| ingress | 2.0 | 1.0 | 0.9 | 1.4 | -56% | 4.05 | 0.256 | 63 |
| encryption | 16.5 | 2.7 | 1.6 | 9.3 | -90% | 54.81 | 7.52 × 10^-12 | 283 |
| iam | 3.5 | 9.1 | 12.8 | 2.6 | +264% | 44.31 | 1.30 × 10^-9 | 251 |
| storage | 1.9 | 0.7 | 0.1 | 0.8 | -97% | 2.47 | 0.481 | 18 |
| secrets | 0.1 | 0.6 | 0.4 | 0.2 | +180% | 5.24 | 0.155 | 24 |

IAM rules at L1: [('aws-rds-enable-iam-auth', 10), ('aws-iam-no-policy-wildcards', 8), ('CKV2_AWS_41', 6), ('CKV2_AWS_64', 4), ('CKV_AWS_288', 1), ('CKV_AWS_355', 1), ('CKV_AWS_169', 1)]

IAM rules at L2: [('CKV_AWS_356', 24), ('CKV_AWS_111', 23), ('CKV_AWS_109', 22), ('aws-iam-no-policy-wildcards', 19), ('CKV2_AWS_64', 13), ('aws-rds-enable-iam-auth', 5), ('CKV_AWS_108', 1), ('CKV_AWS_288', 1)]

IAM rules at L3: [('CKV2_AWS_64', 23), ('aws-iam-no-policy-wildcards', 19), ('CKV_AWS_111', 12), ('CKV_AWS_356', 12), ('CKV_AWS_109', 9), ('aws-rds-enable-iam-auth', 3), ('CKV_AWS_290', 1), ('CKV_AWS_355', 1)]

IAM rules at L4: [('aws-rds-enable-iam-auth', 11), ('aws-iam-no-policy-wildcards', 7), ('CKV2_AWS_41', 6), ('CKV2_AWS_64', 5)]

Rules filed under ingress (5 distinct): [('aws-ec2-no-public-ingress-sgr', 50), ('aws-ec2-no-public-ingress-acl', 5), ('CKV_AWS_24', 3), ('CKV_AWS_260', 3), ('CKV_AWS_229', 2)]

Rules filed under encryption (29 distinct): [('aws-cloudwatch-log-group-customer-key', 41), ('aws-s3-encryption-customer-key', 28), ('CKV_AWS_103', 23), ('aws-elb-http-not-used', 22), ('CKV2_AWS_20', 22), ('CKV_AWS_378', 20), ('aws-ec2-enable-at-rest-encryption', 12), ('CKV_AWS_173', 12), ('aws-sqs-enable-queue-encryption', 12), ('aws-ssm-secret-use-customer-key', 11)]

Rules filed under iam (13 distinct): [('aws-iam-no-policy-wildcards', 53), ('CKV2_AWS_64', 45), ('CKV_AWS_356', 36), ('CKV_AWS_111', 35), ('CKV_AWS_109', 31), ('aws-rds-enable-iam-auth', 29), ('CKV2_AWS_41', 13), ('CKV_AWS_355', 3), ('CKV_AWS_288', 2), ('CKV_AWS_290', 1)]

Rules filed under storage (6 distinct): [('CKV2_AWS_65', 4), ('CKV_AWS_70', 4), ('aws-s3-block-public-acls', 4), ('CKV2_AWS_6', 3), ('aws-s3-specify-public-access-block', 2), ('aws-s3-block-public-policy', 1)]

Rules filed under secrets (1 distinct): [('CKV2_AWS_57', 24)]

Rules filed under no category (85 distinct): [('aws-ec2-no-public-egress-sgr', 120), ('CKV_AWS_338', 79), ('aws-ec2-add-description-to-security-group-rule', 49), ('CKV_AWS_144', 44), ('CKV2_AWS_62', 42), ('aws-ec2-require-vpc-flow-logs-for-all-vpcs', 42), ('CKV2_AWS_12', 41), ('aws-s3-enable-bucket-logging', 37), ('CKV_AWS_272', 37), ('aws-elb-alb-not-public', 37)]

IAM construct check: auth rules 29 of 251; excluding them L1 2.7, L3 12.5 (+368%); H = 55.42, p = 5.57 × 10^-12, η²_H = 0.206, n = 259; with them H = 44.31, p = 1.30 × 10^-9, η²_H = 0.162, n = 259

IAM without CKV2_AWS_64 (45 findings): L1 3.0, L2 8.0, L3 5.2, L4 2.1 (+76% L1→L3); H = 23.26, p = 3.56 × 10^-5, η²_H = 0.079, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 3.34 × 10^-4 | Yes |
| L1 – L3 | 0.363 | No |
| L1 – L4 | 1 | No |
| L2 – L3 | 0.299 | No |
| L2 – L4 | 9.78 × 10^-5 | Yes |
| L3 – L4 | 0.185 | No |

## 4.6 RQ3 completeness (all rows)

| Level | 0 | 1 | 2 | 3 | Mean |
|---|---|---|---|---|---|
| L1 | 0 | 6 | 92 | 2 | 1.96 |
| L2 | 0 | 5 | 22 | 73 | 2.68 |
| L3 | 0 | 25 | 41 | 34 | 2.09 |
| L4 | 0 | 9 | 91 | 0 | 1.91 |

Prompt level: H = 116.72, p = 3.93 × 10^-25, η²_H = 0.287, n = 400

Model: H = 23.33, p = 1.09 × 10^-4, η²_H = 0.049, n = 400

Dunn, completeness by prompt level:

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 1.04 × 10^-18 | Yes |
| L1 – L3 | 0.234 | No |
| L1 – L4 | 1 | No |
| L2 – L3 | 1.99 × 10^-11 | Yes |
| L2 – L4 | 5.33 × 10^-21 | Yes |
| L3 – L4 | 0.0519 | No |

Syntax-valid only (259): H = 110.20, p = 9.95 × 10^-24, η²_H = 0.420, n = 259

Syntax-valid L4: 75, scoring 3: 0

Per-model mean completeness: {'anthropic/claude-sonnet-5': 2.29, 'google/gemini-3.6-flash': 2.28, 'meta-llama/llama-4-scout': 1.89, 'openai/gpt-5.3-codex': 2.15, 'qwen/qwen3-coder-next': 2.2}

T12 scores (all rows): {3: 10, 2: 7, 1: 3}; syntax-valid: {2: 5, 3: 5}

## 4.7 Anomalies

Score 3 but invalid: 42; by level {'L2': 27, 'L3': 14, 'L1': 1}; mean LOC 266

| Model | Mean count, all rows | Mean count, valid |
|---|---|---|
| Claude Sonnet 5 | 6.78 | 7.97 |
| GPT-5.3-Codex | 7.29 | 8.33 |
| Gemini 3.6 Flash | 6.97 | 7.86 |
| Llama 4 Scout | 1.74 | 6.04 |
| Qwen3-Coder-Next | 2.05 | 6.07 |

## Sensitivity: each scanner alone (syntax-valid)

tfsec-only density by level {'L1': 41.0, 'L2': 12.6, 'L3': 13.6, 'L4': 25.7}; H = 63.53, p = 1.04 × 10^-13, η²_H = 0.237, n = 259

checkov-only density by level {'L1': 71.8, 'L2': 29.8, 'L3': 27.3, 'L4': 45.7}; H = 45.75, p = 6.40 × 10^-10, η²_H = 0.168, n = 259

All rows: tfsec 992 + checkov 1875 = 2867 pre-merge, 1986 merged (881 collapsed)

## Robustness (Chapter 3)

Task factor, density: H = 115.12, p = 9.01 × 10^-16, η²_H = 0.402, n = 259; task means 5.7 to 96.6 per KLOC

Valid configurations below 50 lines: 20; below 30: 9; max density 288

LOC >= 0 (n=259): density L1→L3 -58%, IAM L1→L3 +264%

LOC >= 30 (n=250): density L1→L3 -64%, IAM L1→L3 +106%

LOC >= 50 (n=239): density L1→L3 -64%, IAM L1→L3 +85%

Syntax-valid with zero findings: 18 of 400 (4.5%); by level {'L1': 5.0, 'L2': 2.0, 'L3': 6.0, 'L4': 5.0}

Dunn, density by model:

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| anthropic/claude-sonnet-5 – google/gemini-3.6-flash | 0.0952 | No |
| anthropic/claude-sonnet-5 – meta-llama/llama-4-scout | 5.78 × 10^-7 | Yes |
| anthropic/claude-sonnet-5 – openai/gpt-5.3-codex | 0.253 | No |
| anthropic/claude-sonnet-5 – qwen/qwen3-coder-next | 0.169 | No |
| google/gemini-3.6-flash – meta-llama/llama-4-scout | 0.00294 | Yes |
| google/gemini-3.6-flash – openai/gpt-5.3-codex | 1 | No |
| google/gemini-3.6-flash – qwen/qwen3-coder-next | 1 | No |
| meta-llama/llama-4-scout – openai/gpt-5.3-codex | 0.00113 | Yes |
| meta-llama/llama-4-scout – qwen/qwen3-coder-next | 0.0699 | No |
| openai/gpt-5.3-codex – qwen/qwen3-coder-next | 1 | No |

Completeness scored on 400 rows, 141 of them invalid; invalid rows scoring 2 or 3: 114

Syntax-valid L4 completeness: {1: 2, 2: 73}; tasks scoring 1: ['T09', 'T20']

## Measure dependence and scope checks

| Measure | L1 | L2 | L3 | L4 | Elaboration share | L1 vs L4 task-paired p | Dunn L1–L4 | Dunn L3–L4 | KW |
|---|---|---|---|---|---|---|---|---|---|
| Per KLOC | 72.33 | 32.49 | 30.43 | 47.48 | 59% | 8.20 × 10^-5 | 0.0696 | 0.0034 | H = 40.02, p = 1.05 × 10^-8, η²_H = 0.145, n = 259 |
| Raw count | 8.70 | 8.00 | 5.62 | 7.83 | 28% | 0.0442 | 1 | 0.421 | H = 6.13, p = 0.105, η²_H = 0.012, n = 259 |
| Per resource | 1.32 | 0.65 | 0.51 | 1.36 | -5% | 0.546 | 1 | 6.05 × 10^-8 | H = 51.51, p = 3.80 × 10^-11, η²_H = 0.190, n = 259 |

| Measure | Level | Below L4 by | Dunn vs L4 | Task-paired vs L4 p |
|---|---|---|---|---|
| Per KLOC | L2 | 32% | 0.13 | 0.00365 |
| Per KLOC | L3 | 36% | 0.0034 | 0.00141 |
| Raw count | L2 | -2% | 1 | 0.296 |
| Raw count | L3 | 28% | 0.421 | 0.492 |
| Per resource | L2 | 52% | 1.47 × 10^-4 | 1.05 × 10^-4 |
| Per resource | L3 | 63% | 6.05 × 10^-8 | 3.27 × 10^-4 |

Mean resources by level: {'L1': 7.59, 'L2': 13.22, 'L3': 11.89, 'L4': 6.97}

Spearman density vs LOC: rho = -0.22, p = 3.66 × 10^-4

Level effect on rank(density) controlling rank(LOC): F(3, 254) = 11.03, p = 7.81 × 10^-7

Category KW, Bonferroni across the five categories:

| Category | p | p × 5 |
|---|---|---|
| ingress | 0.256 | 1 |
| encryption | 7.52 × 10^-12 | 3.76 × 10^-11 |
| iam | 1.30 × 10^-9 | 6.50 × 10^-9 |
| storage | 0.481 | 1 |
| secrets | 0.155 | 0.776 |

Dunn, IAM density by prompt level:

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 8.02 × 10^-7 | Yes |
| L1 – L3 | 0.00266 | Yes |
| L1 – L4 | 1 | No |
| L2 – L3 | 0.679 | No |
| L2 – L4 | 1.34 × 10^-7 | Yes |
| L3 – L4 | 7.56 × 10^-4 | Yes |

aws-iam-no-policy-wildcards findings {'L1': 8, 'L2': 19, 'L3': 19, 'L4': 7}; configurations {'L1': 8, 'L2': 19, 'L3': 17, 'L4': 7}

Clean L1 5/76 vs L2 2/55 (of syntax-valid): Fisher p = 0.698

Clean L1 5/76 vs L3 6/53 (of syntax-valid): Fisher p = 0.357

Clean L4 5/75 vs L2 2/55 (of syntax-valid): Fisher p = 0.698

Clean L4 5/75 vs L3 6/53 (of syntax-valid): Fisher p = 0.524

Clean share of syntax-valid: 6.9% (18/259)

Completeness, L1–L3 only: H = 79.20, p = 6.33 × 10^-18, η²_H = 0.260, n = 300

Share scoring >= 2: {'L1': 94.0, 'L2': 95.0, 'L3': 75.0, 'L4': 91.0}; chi2(3) = 26.12, p = 9.02 × 10^-6

Share >= 2, L1 vs L3: Fisher p = 3.12 × 10^-4

Share >= 2, L1 vs L2: Fisher p = 1

Share >= 2, L3 vs L4: Fisher p = 0.00424

Share scoring >= 2, syntax-valid only: {'L1': 94.7, 'L2': 98.2, 'L3': 79.2, 'L4': 97.3}
