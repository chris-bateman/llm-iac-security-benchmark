# Checks for run400_20260919_163636-rescored2

## Prompt facts

L4 prompts that ask to pin the provider version: 6 of 20 (T01, T02, T04, T05, T07, T08)

Mean words per prompt: L1 16.9, L2 60.9, L3 51.7, L4 52.0

## Syntax validity by level

Valid by level {'L1': 76, 'L2': 55, 'L3': 53, 'L4': 75}: chi2(3) = 20.36, p = 1.43 × 10^-4

Logit valid ~ level + model, level LR chi2(3) = 31.75, p = 5.91 × 10^-7; odds ratios vs L1 L2 0.22, L3 0.19, L4 0.93

Valid L1 vs L2: Fisher p = 0.0028, × 4 = 0.0112

Valid L1 vs L3: Fisher p = 0.00108, × 4 = 0.00431

Valid L4 vs L2: Fisher p = 0.00468, × 4 = 0.0187

Valid L4 vs L3: Fisher p = 0.00188, × 4 = 0.00751

L1 LOC median, invalid 106 (n = 24) vs valid 118 (n = 76): Mann-Whitney p = 0.99

L2 LOC median, invalid 177 (n = 45) vs valid 220 (n = 55): Mann-Whitney p = 0.0208

L3 LOC median, invalid 249 (n = 47) vs valid 219 (n = 53): Mann-Whitney p = 0.521

L4 LOC median, invalid 124 (n = 25) vs valid 158 (n = 75): Mann-Whitney p = 0.144

## Level effect with model and task held fixed

Model-balanced level means (mean of the five model means): L1 76.9, L2 41.9, L3 36.9, L4 57.4; L1→L2 -45%, L1→L3 -52%, L3 below L4 36%, L2 below L4 27%

Negative binomial, violations ~ level + model + task, offset log(KLOC), n = 259 (alpha 0.019, converged True). Rate ratios [95% CI]:

- L2 vs L1 0.54 [0.47, 0.62], p = 8.34 × 10^-18
- L3 vs L1 0.41 [0.35, 0.48], p = 3.40 × 10^-29
- L4 vs L1 0.73 [0.65, 0.83], p = 1.47 × 10^-6
- L2 vs L4 0.74 [0.64, 0.85], p = 2.87 × 10^-5
- L3 vs L4 0.56 [0.48, 0.65], p = 4.07 × 10^-13

Level × model interaction, likelihood ratio: chi2(12) = 25.40, p = 0.013

| Model | L1 | L2 | L3 | L4 | L1→L3 |
|---|---|---|---|---|---|
| anthropic/claude-sonnet-5 | 40.9 | 23.3 | 22.3 | 32.9 | -46% |
| google/gemini-3.6-flash | 77.0 | 32.7 | 27.4 | 46.4 | -64% |
| meta-llama/llama-4-scout | 125.4 | 90.8 | 93.5 | 117.9 | -25% |
| openai/gpt-5.3-codex | 70.1 | 36.1 | 22.6 | 40.9 | -68% |
| qwen/qwen3-coder-next | 71.4 | 26.7 | 18.5 | 48.9 | -74% |

Same model, per declared resource: L3 vs L1 0.40 [0.34, 0.46], p = 1.45 × 10^-32; L4 vs L1 1.00 [0.88, 1.13], p = 0.986; L3 vs L4 0.40 [0.34, 0.46], p = 4.06 × 10^-32

Same model, raw count: L3 vs L1 0.76 [0.65, 0.88], p = 2.66 × 10^-4; L4 vs L1 0.89 [0.79, 1.01], p = 0.0691; L3 vs L4 0.85 [0.73, 0.98], p = 0.0308

## Level contrasts, all six pairs (259 syntax-valid)

| Contrast | Lower mean density by | Dunn p (Bonferroni, six pairs) | Tasks in which lower | Task-paired Wilcoxon | Holm p (six pairs) | Rate ratio [95% CI], count model |
|---|---|---|---|---|---|---|
| L2 below L1 | 55% | 2.27 × 10^-5 | 17 of 20 | W = 6, p = 2.67 × 10^-5 | 1.60 × 10^-4 | 0.54 [0.47, 0.62], p = 8.34 × 10^-18 |
| L3 below L1 | 58% | 5.29 × 10^-8 | 17 of 19 | W = 7, p = 7.25 × 10^-5 | 3.62 × 10^-4 | 0.41 [0.35, 0.48], p = 3.40 × 10^-29 |
| L4 below L1 | 34% | 0.06959 | 16 of 20 | W = 10, p = 8.20 × 10^-5 | 3.62 × 10^-4 | 0.73 [0.65, 0.83], p = 1.47 × 10^-6 |
| L3 below L2 | 6% | 1 | 11 of 19 | W = 72, p = 0.3736 | 0.3736 | 0.75 [0.64, 0.89], p = 7.03 × 10^-4 |
| L2 below L4 | 32% | 0.1302 | 15 of 20 | W = 30, p = 0.003654 | 0.007309 | 0.74 [0.64, 0.85], p = 2.87 × 10^-5 |
| L3 below L4 | 36% | 0.0034 | 16 of 19 | W = 20, p = 0.001411 | 0.004234 | 0.56 [0.48, 0.65], p = 4.07 × 10^-13 |

Count model: violations ~ level + model + task, offset log(KLOC), n = 259, 5 models (alpha 0.019). Level × model interaction, likelihood ratio chi2(12) = 25.40, p = 0.01305

The same count model under the other two exposures:

Per declared resource, L2 vs L1 0.52 [0.45, 0.59], p = 8.54 × 10^-22

Per declared resource, L3 vs L1 0.40 [0.34, 0.46], p = 1.45 × 10^-32

Per declared resource, L4 vs L1 1.00 [0.88, 1.13], p = 0.9862

Per declared resource, L2 vs L4 0.52 [0.45, 0.59], p = 1.71 × 10^-21

Per declared resource, L3 vs L4 0.40 [0.34, 0.46], p = 4.06 × 10^-32

Raw count (no exposure), L2 vs L1 1.00 [0.88, 1.15], p = 0.9634

Raw count (no exposure), L3 vs L1 0.76 [0.65, 0.88], p = 2.66 × 10^-4

Raw count (no exposure), L4 vs L1 0.89 [0.79, 1.01], p = 0.06914

Raw count (no exposure), L2 vs L4 1.12 [0.98, 1.28], p = 0.09906

Raw count (no exposure), L3 vs L4 0.85 [0.73, 0.98], p = 0.03077

## Without the models that compile under half the time

Left out: meta-llama/llama-4-scout (29% valid), qwen/qwen3-coder-next (34% valid). Rows: 240; syntax-valid: 209 (87%)

Valid by level (of 60): L1 56 (93%), L2 49 (82%), L3 45 (75%), L4 59 (98%); chi2(3) = 18.19, p = 4.02 × 10^-4

Fall in validity, percentage points: L1 to L2 12, L1 to L3 18, L4 to L2 17, L4 to L3 23

Valid L1 vs L2: Fisher p = 0.09523

Valid L1 vs L3: Fisher p = 0.0109

Valid L4 vs L2: Fisher p = 0.004166

Valid L4 vs L3: Fisher p = 2.15 × 10^-4

| Level | n | Density mean (SD) | Mean LOC |
|---|---|---|---|
| L1 | 56 | 63.0 (42.3) | 157.8 |
| L2 | 49 | 30.6 (21.2) | 260.0 |
| L3 | 45 | 24.2 (22.6) | 254.0 |
| L4 | 59 | 40.1 (24.9) | 187.6 |

L1→L2 -51%, L1→L3 -62%, L1→L4 -36%; L3 below L4 40%, L2 below L4 24%; share of L1→L3 reached by L4 59%

Kruskal-Wallis, density by prompt_level: H = 33.99, p = 1.99 × 10^-7, η²_H = 0.151, n = 209

Kruskal-Wallis, density by model: H = 8.62, p = 0.01344, η²_H = 0.032, n = 209

| Contrast | Lower mean density by | Dunn p (Bonferroni, six pairs) | Tasks in which lower | Task-paired Wilcoxon | Holm p (six pairs) | Rate ratio [95% CI], count model |
|---|---|---|---|---|---|---|
| L2 below L1 | 51% | 2.99 × 10^-4 | 16 of 20 | W = 11, p = 1.05 × 10^-4 | 4.20 × 10^-4 | 0.53 [0.46, 0.61], p = 5.51 × 10^-18 |
| L3 below L1 | 62% | 2.84 × 10^-7 | 17 of 19 | W = 7, p = 7.25 × 10^-5 | 3.62 × 10^-4 | 0.40 [0.34, 0.47], p = 4.36 × 10^-28 |
| L4 below L1 | 36% | 0.131 | 18 of 20 | W = 5, p = 1.91 × 10^-5 | 1.14 × 10^-4 | 0.71 [0.62, 0.82], p = 7.96 × 10^-7 |
| L3 below L2 | 21% | 0.879 | 13 of 19 | W = 50, p = 0.07283 | 0.08811 | 0.76 [0.64, 0.89], p = 0.001098 |
| L2 below L4 | 24% | 0.3512 | 14 of 20 | W = 51, p = 0.04405 | 0.08811 | 0.74 [0.64, 0.86], p = 7.49 × 10^-5 |
| L3 below L4 | 40% | 0.004642 | 13 of 19 | W = 40, p = 0.02582 | 0.07747 | 0.56 [0.48, 0.67], p = 1.05 × 10^-11 |

Count model: violations ~ level + model + task, offset log(KLOC), n = 209, 3 models (alpha 0.012). Level × model interaction, likelihood ratio chi2(6) = 17.33, p = 0.008136

Friedman on per-task means, 19 tasks with a valid configuration at every level: chi2(3) = 20.87, p = 1.12 × 10^-4

Completeness (of 60): score 2 or more L1 56 (93%), L2 59 (98%), L3 46 (77%), L4 59 (98%); chi2(3) = 24.87, p = 1.64 × 10^-5; score 3 L1 1 (2%), L2 52 (87%), L3 24 (40%), L4 0 (0%)

## Elaboration contrast without T14, T15, T16, T17 (L4 wording drops or changes a security word)

n = 214; means L1 68.3, L2 32.0, L3 25.5, L4 44.1; L1→L3 -63%; L4 accounts for 57% of the L1–L3 gap; L3 below L4 42%

Task-paired Wilcoxon L1 vs L4: p = 0.00131, 16 pairs

Task-paired Wilcoxon L4 vs L3: p = 1.83 × 10^-4, 15 pairs

Task-paired Wilcoxon L4 vs L2: p = 0.029, 16 pairs

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.0014 | Yes |
| L1 – L3 | 4.13 × 10^-7 | Yes |
| L1 – L4 | 0.112 | No |
| L2 – L3 | 0.719 | No |
| L2 – L4 | 0.75 | No |
| L3 – L4 | 0.00748 | Yes |

Those four tasks alone: L1 91.9, L2 34.4, L3 58.2, L4 63.6

## Identity and access findings by attachment

Findings (mean per KLOC). omission = CKV2_AWS_41, CKV_AWS_161, aws-rds-enable-iam-auth; kms = CKV2_AWS_64 and CKV_AWS_109, CKV_AWS_111, CKV_AWS_356 on a policy document used only as a KMS key policy; other = the rest

| Group | L1 | L2 | L3 | L4 | Total |
|---|---|---|---|---|---|
| omission | 16 (1.57) | 6 (0.42) | 3 (0.26) | 17 (1.53) | 42 |
| kms | 4 (0.54) | 79 (6.14) | 50 (10.40) | 5 (0.48) | 138 |
| other | 11 (1.39) | 26 (2.54) | 27 (2.10) | 7 (0.59) | 71 |

omission: H = 9.91, p = 0.0193, η²_H = 0.027, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.497 | No |
| L1 – L3 | 0.089 | No |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.331 | No |
| L3 – L4 | 0.0535 | No |

kms: H = 80.06, p = 2.99 × 10^-17, η²_H = 0.302, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 1.85 × 10^-11 | Yes |
| L1 – L3 | 7.55 × 10^-8 | Yes |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 4.72 × 10^-11 | Yes |
| L3 – L4 | 1.58 × 10^-7 | Yes |

other: H = 17.97, p = 4.46 × 10^-4, η²_H = 0.059, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.0255 | Yes |
| L1 – L3 | 0.0453 | Yes |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.00612 | Yes |
| L3 – L4 | 0.0119 | Yes |

net: H = 0.72, p = 0.868, η²_H = 0.000, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 1 | No |
| L1 – L3 | 1 | No |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 1 | No |
| L3 – L4 | 1 | No |

IAM without the kms group (omission + other), mean per KLOC: L1 2.96, L2 2.96, L3 2.36, L4 2.11

Rules in the other group: L1 [('aws-iam-no-policy-wildcards', 8), ('CKV_AWS_288', 1), ('CKV_AWS_355', 1), ('CKV_AWS_169', 1)]; L2 [('aws-iam-no-policy-wildcards', 19), ('CKV_AWS_356', 2), ('CKV_AWS_111', 1), ('CKV_AWS_108', 1), ('CKV_AWS_288', 1), ('CKV_AWS_355', 1), ('CKV_AWS_61', 1)]; L3 [('aws-iam-no-policy-wildcards', 19), ('CKV_AWS_111', 3), ('CKV_AWS_356', 3), ('CKV_AWS_290', 1), ('CKV_AWS_355', 1)]; L4 [('aws-iam-no-policy-wildcards', 7)]

Policy documents used only as a KMS key policy: 31; containing a kms:* statement for the account root: 31. Checkov scope findings on them: 93 of 102. Documents where aws-iam-no-policy-wildcards fires: 23, of which KMS key policies 0

aws-iam-no-policy-wildcards findings by wildcarded resource: L1 {'unresolved, * suffix': 1, 'bare *': 2, 'unresolved, no *': 2, 'literal ARN with *': 3}; L2 {'literal ARN with *': 1, 'unresolved, no *': 5, 'bare *': 6, 'unresolved, * suffix': 7}; L3 {'unresolved, no *': 4, 'unresolved, * suffix': 9, 'bare *': 5, 'literal ARN with *': 1}; L4 {'unresolved, * suffix': 1, 'bare *': 1, 'unresolved, no *': 3, 'literal ARN with *': 2}

## Cross-tool pairs against the rules that fired

Concepts: 48; joining no cross-tool pair: 4

| Concept | tfsec side | Checkov side |
|---|---|---|
| iam.wildcard_actions | fired | never fired |
| rds.backup_retention | fired | never fired |
| rds.public_access | never fired | never fired |
| s3.ssl_only | never fired | no rule |

Unpaired tfsec and Checkov rules on one block: 214 rule pairs. Sharing at least half their blocks, on three or more: 101

| tfsec rule | Checkov rule | Shared blocks | Share |
|---|---|---|---|
| aws-cloudfront-use-secure-tls-policy | CKV_AWS_68 | 7 | 1.00 |
| aws-dynamodb-enable-at-rest-encryption | CKV_AWS_28 | 4 | 1.00 |
| aws-eks-encrypt-secrets | CKV_AWS_38 | 3 | 1.00 |
| aws-eks-encrypt-secrets | CKV_AWS_37 | 3 | 1.00 |
| aws-rds-enable-performance-insights | CKV_AWS_118 | 20 | 0.95 |
| aws-elb-http-not-used | CKV_AWS_103 | 22 | 0.92 |
| aws-rds-enable-performance-insights | CKV2_AWS_30 | 18 | 0.90 |
| aws-cloudfront-use-secure-tls-policy | CKV_AWS_86 | 7 | 0.88 |
| aws-cloudfront-enable-waf | CKV_AWS_86 | 7 | 0.88 |
| aws-cloudfront-enable-logging | CKV_AWS_68 | 7 | 0.88 |
| aws-api-gateway-enable-tracing | CKV2_AWS_29 | 7 | 0.88 |
| aws-ec2-require-vpc-flow-logs-for-all-vpcs | CKV2_AWS_12 | 38 | 0.84 |
| aws-s3-enable-bucket-logging | CKV_AWS_144 | 37 | 0.84 |
| aws-elb-alb-not-public | CKV_AWS_91 | 31 | 0.84 |
| aws-api-gateway-enable-access-logging | CKV2_AWS_4 | 5 | 0.83 |
| aws-elb-drop-invalid-headers | CKV_AWS_150 | 24 | 0.83 |
| aws-rds-enable-performance-insights | CKV_AWS_129 | 18 | 0.82 |
| aws-s3-encryption-customer-key | CKV2_AWS_62 | 34 | 0.81 |
| aws-lambda-enable-tracing | CKV_AWS_117 | 24 | 0.80 |
| aws-lambda-enable-tracing | CKV_AWS_115 | 24 | 0.80 |
| aws-s3-enable-bucket-logging | CKV2_AWS_62 | 35 | 0.80 |
| aws-elb-drop-invalid-headers | CKV_AWS_91 | 26 | 0.79 |
| aws-elb-drop-invalid-headers | CKV2_AWS_20 | 22 | 0.79 |
| aws-cloudfront-use-secure-tls-policy | CKV2_AWS_42 | 7 | 0.78 |
| aws-cloudfront-enable-waf | CKV_AWS_174 | 7 | 0.78 |
| aws-cloudfront-enable-waf | CKV2_AWS_42 | 7 | 0.78 |
| aws-api-gateway-enable-tracing | CKV_AWS_120 | 7 | 0.78 |
| aws-api-gateway-enable-tracing | CKV2_AWS_51 | 7 | 0.78 |
| aws-s3-encryption-customer-key | CKV_AWS_144 | 34 | 0.77 |
| aws-ec2-enforce-http-token-imds | CKV_AWS_126 | 17 | 0.77 |
| aws-elb-alb-not-public | CKV_AWS_131 | 28 | 0.76 |
| aws-eks-encrypt-secrets | CKV_AWS_39 | 3 | 0.75 |
| aws-elb-alb-not-public | CKV2_AWS_28 | 27 | 0.73 |
| aws-lambda-enable-tracing | CKV_AWS_116 | 24 | 0.73 |
| aws-cloudfront-enable-logging | CKV_AWS_374 | 8 | 0.73 |
| aws-cloudfront-enable-logging | CKV_AWS_310 | 8 | 0.73 |
| aws-cloudfront-enable-logging | CKV2_AWS_47 | 8 | 0.73 |
| aws-elb-drop-invalid-headers | CKV2_AWS_28 | 23 | 0.72 |
| aws-s3-encryption-customer-key | CKV2_AWS_61 | 28 | 0.72 |
| aws-rds-enable-performance-insights | CKV2_AWS_60 | 15 | 0.71 |
| aws-api-gateway-enable-tracing | CKV_AWS_76 | 5 | 0.71 |
| aws-api-gateway-enable-access-logging | CKV_AWS_73 | 5 | 0.71 |
| aws-s3-enable-bucket-logging | CKV2_AWS_61 | 29 | 0.71 |
| aws-ec2-enforce-http-token-imds | CKV_AWS_8 | 12 | 0.71 |
| aws-ec2-enable-at-rest-encryption | CKV_AWS_79 | 12 | 0.71 |
| aws-cloudfront-use-secure-tls-policy | CKV2_AWS_32 | 7 | 0.70 |
| aws-cloudfront-enable-waf | CKV2_AWS_32 | 7 | 0.70 |
| aws-cloudfront-enable-logging | CKV_AWS_174 | 7 | 0.70 |
| aws-cloudfront-enable-logging | CKV2_AWS_42 | 7 | 0.70 |
| aws-s3-enable-bucket-logging | CKV_AWS_145 | 29 | 0.69 |
| aws-rds-enable-iam-auth | CKV_AWS_353 | 20 | 0.69 |
| aws-rds-enable-iam-auth | CKV_AWS_129 | 20 | 0.69 |
| aws-rds-enable-deletion-protection | CKV2_AWS_60 | 11 | 0.69 |
| aws-elb-alb-not-public | CKV_AWS_150 | 25 | 0.68 |
| aws-rds-enable-iam-auth | CKV_AWS_118 | 20 | 0.67 |
| aws-rds-enable-performance-insights | CKV_AWS_226 | 14 | 0.67 |
| aws-ec2-enable-at-rest-encryption | CKV2_AWS_41 | 10 | 0.67 |
| aws-eks-no-public-cluster-access-to-cidr | CKV_AWS_39 | 4 | 0.67 |
| aws-dynamodb-table-customer-key | CKV_AWS_28 | 4 | 0.67 |
| aws-dynamodb-enable-recovery | CKV_AWS_119 | 4 | 0.67 |
| aws-dynamodb-enable-at-rest-encryption | CKV_AWS_119 | 4 | 0.67 |
| aws-lambda-enable-tracing | CKV_AWS_272 | 24 | 0.65 |
| aws-api-gateway-no-public-access | CKV2_AWS_53 | 11 | 0.65 |
| aws-cloudfront-use-secure-tls-policy | CKV_AWS_374 | 7 | 0.64 |
| aws-cloudfront-use-secure-tls-policy | CKV_AWS_310 | 7 | 0.64 |
| aws-cloudfront-use-secure-tls-policy | CKV2_AWS_47 | 7 | 0.64 |
| aws-cloudfront-enable-waf | CKV_AWS_374 | 7 | 0.64 |
| aws-cloudfront-enable-waf | CKV_AWS_310 | 7 | 0.64 |
| aws-cloudfront-enable-waf | CKV2_AWS_47 | 7 | 0.64 |
| aws-cloudfront-enable-logging | CKV2_AWS_32 | 7 | 0.64 |
| aws-api-gateway-enable-tracing | CKV2_AWS_4 | 5 | 0.62 |
| aws-api-gateway-enable-access-logging | CKV2_AWS_29 | 5 | 0.62 |
| aws-rds-enable-iam-auth | CKV2_AWS_30 | 18 | 0.62 |
| aws-rds-enable-performance-insights | CKV_AWS_161 | 17 | 0.61 |
| aws-ec2-enforce-http-token-imds | CKV_AWS_135 | 17 | 0.61 |
| aws-eks-enable-control-plane-logging | CKV_AWS_58 | 3 | 0.60 |
| aws-eks-enable-control-plane-logging | CKV_AWS_38 | 3 | 0.60 |
| aws-s3-encryption-customer-key | CKV_AWS_18 | 25 | 0.60 |
| aws-elb-alb-not-public | CKV2_AWS_20 | 22 | 0.59 |
| aws-ec2-enforce-http-token-imds | CKV2_AWS_41 | 11 | 0.58 |
| aws-api-gateway-enable-access-logging | CKV_AWS_120 | 5 | 0.56 |
| aws-api-gateway-enable-access-logging | CKV2_AWS_51 | 5 | 0.56 |
| aws-rds-enable-iam-auth | CKV2_AWS_60 | 16 | 0.55 |
| aws-rds-enable-performance-insights | CKV_AWS_293 | 11 | 0.55 |
| aws-rds-enable-deletion-protection | CKV_AWS_353 | 11 | 0.55 |
| aws-rds-enable-deletion-protection | CKV_AWS_129 | 11 | 0.55 |
| aws-rds-enable-performance-insights | CKV_AWS_157 | 12 | 0.55 |
| aws-ec2-enable-at-rest-encryption | CKV_AWS_126 | 12 | 0.55 |
| aws-rds-encrypt-instance-storage-data | CKV_AWS_293 | 6 | 0.55 |
| aws-rds-enable-deletion-protection | CKV_AWS_16 | 6 | 0.55 |
| aws-rds-enable-deletion-protection | CKV_AWS_226 | 9 | 0.53 |
| aws-rds-enable-deletion-protection | CKV2_AWS_30 | 10 | 0.53 |
| aws-rds-enable-deletion-protection | CKV_AWS_118 | 11 | 0.52 |
| aws-cloudwatch-log-group-customer-key | CKV_AWS_338 | 40 | 0.50 |
| aws-eks-no-public-cluster-access-to-cidr | CKV_AWS_58 | 3 | 0.50 |
| aws-eks-no-public-cluster-access-to-cidr | CKV_AWS_37 | 3 | 0.50 |
| aws-eks-no-public-cluster-access | CKV_AWS_58 | 3 | 0.50 |
| aws-eks-no-public-cluster-access | CKV_AWS_38 | 3 | 0.50 |
| aws-eks-no-public-cluster-access | CKV_AWS_37 | 3 | 0.50 |
| aws-eks-enable-control-plane-logging | CKV_AWS_39 | 3 | 0.50 |
| aws-dynamodb-table-customer-key | CKV2_AWS_16 | 3 | 0.50 |

## Completeness checks

Re-extraction reproduces the recorded score on 400 of 400 rows

Rows moved by equivalents: 24, by level {'L1': 5, 'L2': 2, 'L3': 14, 'L4': 3}, by task {'T20': 7, 'T14': 5, 'T17': 4, 'T13': 3, 'T16': 3, 'T19': 2}

Recorded: share >= 2 L1 94% (94/100), L2 95% (95/100), L3 75% (75/100), L4 91% (91/100); score 1 {'L1': 6, 'L2': 5, 'L3': 25, 'L4': 9}; chi2(3) = 26.12, p = 9.02 × 10^-6; Fisher L1 vs L3 p = 3.12 × 10^-4, L3 vs L4 p = 0.00424, L2 vs L3 p = 1.04 × 10^-4

Equivalents accepted: share >= 2 L1 99% (99/100), L2 97% (97/100), L3 89% (89/100), L4 94% (94/100); score 1 {'L1': 1, 'L2': 3, 'L3': 11, 'L4': 6}; chi2(3) = 11.41, p = 0.00971; Fisher L1 vs L3 p = 0.00498, L3 vs L4 p = 0.311, L2 vs L3 p = 0.0489

Recorded, without ['T04', 'T16', 'T18', 'T19', 'T20']: share >= 2 L1 93% (70/75), L2 96% (72/75), L3 83% (62/75), L4 92% (69/75); score 1 {'L1': 5, 'L2': 3, 'L3': 13, 'L4': 6}; chi2(3) = 9.24, p = 0.0263; Fisher L1 vs L3 p = 0.0764, L3 vs L4 p = 0.139, L2 vs L3 p = 0.015

Equivalents accepted, without them: share >= 2 L1 99% (74/75), L2 97% (73/75), L3 92% (69/75), L4 92% (69/75); score 1 {'L1': 1, 'L2': 2, 'L3': 6, 'L4': 6}; chi2(3) = 5.82, p = 0.12; Fisher L1 vs L3 p = 0.116, L3 vs L4 p = 1, L2 vs L3 p = 0.276

Score 3 (recorded): {'L1': 2, 'L2': 73, 'L3': 34, 'L4': 0}; L2 vs L3 Fisher p = 4.89 × 10^-8

Score 3 (equivalents accepted): {'L1': 2, 'L2': 74, 'L3': 36, 'L4': 0}; L2 vs L3 Fisher p = 1.02 × 10^-7
