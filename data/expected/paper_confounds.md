# Confound checks for run400_20260919_163636-rescored2

## Elaboration contrast without T14, T15, T16, T17, T19 (T19's L4 asks for a secret, not for credentials stored in one)

n = 207; means L1 67.5, L2 31.8, L3 25.5, L4 43.0; L1→L3 -62%; L4 accounts for 58% of the L1–L3 gap; L3 below L4 41%; L2 below L4 26%

Task-paired Wilcoxon L1 vs L3: p = 3.05 × 10^-4, 15 pairs

Task-paired Wilcoxon L4 vs L3: p = 1.83 × 10^-4, 15 pairs

Task-paired Wilcoxon L4 vs L2: p = 0.0554, 15 pairs

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.00395 | Yes |
| L1 – L3 | 1.94 × 10^-6 | Yes |
| L1 – L4 | 0.144 | No |
| L2 – L3 | 0.751 | No |
| L2 – L4 | 1 | No |
| L3 – L4 | 0.0162 | Yes |

## Density contrasts without the tasks whose L3 prompt asks for less

Without T02, T09, T17 (L3 drops a requirement):

n = 217; means L1 76.2, L2 33.6, L3 29.2, L4 48.2; L1→L3 -62%; L4 accounts for 60% of the L1–L3 gap; L3 below L4 39%; L2 below L4 30%

Task-paired Wilcoxon L1 vs L3: p = 9.16 × 10^-5, 16 pairs

Task-paired Wilcoxon L4 vs L3: p = 4.27 × 10^-4, 16 pairs

Task-paired Wilcoxon L4 vs L2: p = 0.00316, 17 pairs

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 3.08 × 10^-5 | Yes |
| L1 – L3 | 1.16 × 10^-7 | Yes |
| L1 – L4 | 0.0594 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.191 | No |
| L3 – L4 | 0.00675 | Yes |

Also without T04, T16, T18, T19, T20 (L3 leaves a core resource unnamed):

n = 160; means L1 74.0, L2 29.8, L3 31.0, L4 46.6; L1→L3 -58%; L4 accounts for 64% of the L1–L3 gap; L3 below L4 33%; L2 below L4 36%

Task-paired Wilcoxon L1 vs L3: p = 0.00146, 12 pairs

Task-paired Wilcoxon L4 vs L3: p = 0.00244, 12 pairs

Task-paired Wilcoxon L4 vs L2: p = 0.021, 12 pairs

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 4.13 × 10^-4 | Yes |
| L1 – L3 | 9.12 × 10^-5 | Yes |
| L1 – L4 | 0.356 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.161 | No |
| L3 – L4 | 0.0637 | No |

T02 valid configurations with an ingress finding: L1 4 of 4, L2 3 of 3, L3 1 of 4, L4 4 of 5

## Validity-matched contrasts (model × task pairs)

| Contrast | Pairs | Mean, first | Mean, second | Change | Wilcoxon p |
|---|---|---|---|---|---|
| L1 vs L3 | 48 | 68.9 | 27.1 | -61% | 5.54 × 10^-7 |
| L4 vs L3 | 48 | 42.2 | 28.8 | -32% | 1.56 × 10^-4 |
| L1 vs L2 | 52 | 63.9 | 32.9 | -49% | 4.37 × 10^-7 |
| L4 vs L2 | 52 | 41.2 | 31.7 | -23% | 0.00192 |

Valid at all four levels: 36 model × task sets; means L1 57.2, L2 29.2, L3 20.1, L4 36.0; L1→L3 -65%; Friedman chi2(3) = 27.77, p = 4.06 × 10^-6

Friedman on per-task means, 19 tasks with a valid configuration at every level: chi2(3) = 23.40, p = 3.33 × 10^-5

## All configurations, with a failed validation ranked last

Each block is one model's four configurations for one task. Within a block the configurations are ordered by violation density, and a configuration that fails `terraform validate` is placed below every one that passes; two that fail are tied. The sign test uses only the order within each block. The Wilcoxon test also uses the size of each difference, which for a failed configuration depends on the value assigned to it.

### All models: 100 model × task blocks, 400 configurations

Friedman chi2(3) = 12.23, p = 0.006648; mean within-block rank (1 = lowest density, a configuration that fails validation ranked last, ties averaged): L1 2.79, L2 2.55, L3 2.40, L4 2.25

| Pair (a vs b) | Both valid | of which b lower | Only a valid | Only b valid | Neither valid | a ranked better | b ranked better | Sign test p | Holm p | Wilcoxon p (invalid set above the highest density) | Holm p |
|---|---|---|---|---|---|---|---|---|---|---|---|
| L1 vs L2 | 52 | 40 | 24 | 3 | 21 | 35 | 43 | 0.4282 | 1 | 0.6995 | 0.6995 |
| L1 vs L3 | 48 | 37 | 28 | 5 | 19 | 35 | 42 | 0.4944 | 1 | 0.207 | 0.6211 |
| L1 vs L4 | 66 | 53 | 10 | 9 | 15 | 18 | 62 | 8.14 × 10^-7 | 4.89 × 10^-6 | 2.43 × 10^-4 | 0.00146 |
| L2 vs L3 | 41 | 29 | 14 | 12 | 33 | 26 | 41 | 0.08644 | 0.4322 | 0.2998 | 0.6211 |
| L2 vs L4 | 52 | 17 | 3 | 23 | 22 | 37 | 40 | 0.8199 | 1 | 0.1197 | 0.4786 |
| L3 vs L4 | 48 | 12 | 5 | 27 | 20 | 37 | 39 | 0.9088 | 1 | 0.09498 | 0.4749 |

### Without the models that compile under half the time: 60 model × task blocks, 240 configurations

Friedman chi2(3) = 20.06, p = 1.65 × 10^-4; mean within-block rank (1 = lowest density, a configuration that fails validation ranked last, ties averaged): L1 3.12, L2 2.39, L3 2.23, L4 2.25

| Pair (a vs b) | Both valid | of which b lower | Only a valid | Only b valid | Neither valid | a ranked better | b ranked better | Sign test p | Holm p | Wilcoxon p (invalid set above the highest density) | Holm p |
|---|---|---|---|---|---|---|---|---|---|---|---|
| L1 vs L2 | 46 | 36 | 10 | 3 | 1 | 19 | 39 | 0.01193 | 0.05964 | 0.01489 | 0.07447 |
| L1 vs L3 | 42 | 33 | 14 | 3 | 1 | 21 | 36 | 0.06274 | 0.2509 | 0.1705 | 0.6821 |
| L1 vs L4 | 55 | 44 | 1 | 4 | 0 | 8 | 48 | 4.69 × 10^-8 | 2.81 × 10^-7 | 2.04 × 10^-7 | 1.22 × 10^-6 |
| L2 vs L3 | 40 | 28 | 9 | 5 | 6 | 21 | 33 | 0.1337 | 0.401 | 0.3076 | 0.9227 |
| L2 vs L4 | 48 | 16 | 1 | 11 | 0 | 32 | 27 | 0.6029 | 1 | 0.9458 | 1 |
| L3 vs L4 | 44 | 11 | 1 | 15 | 0 | 31 | 26 | 0.5966 | 1 | 0.5808 | 1 |

## Encryption findings by kind

| Kind | L1 | L2 | L3 | L4 | Total | On data encrypted by default, by level |
|---|---|---|---|---|---|---|
| customer-managed key | 33 | 30 | 12 | 39 | 114 | 101 (27 / 30 / 11 / 33) |
| transport | 55 | 5 | 3 | 50 | 113 | 0 (0 / 0 / 0 / 0) |
| at rest | 30 | 0 | 2 | 24 | 56 | 27 (16 / 0 / 0 / 11) |

Encryption findings: 283; on data encrypted by default: 128 (45%); unclassified: {}

customer-managed key rules (L1, L2, L3, L4): aws-cloudwatch-log-group-customer-key [default on] [13, 9, 4, 15]; aws-s3-encryption-customer-key [default on] [3, 13, 6, 6]; CKV_AWS_173 [default on] [5, 2, 1, 4]; aws-ssm-secret-use-customer-key [default on] [3, 3, 0, 5]; CKV_AWS_191 [3, 0, 0, 3]; aws-ec2-volume-encryption-customer-key [3, 0, 0, 3]; aws-dynamodb-table-customer-key [default on] [3, 0, 0, 3]; aws-ecr-repository-customer-key [default on] [0, 2, 0, 0]; CKV_AWS_145 [default on] [0, 1, 0, 0]; CKV_AWS_241 [0, 0, 1, 0]

transport rules (L1, L2, L3, L4): CKV_AWS_103 [12, 1, 0, 10]; aws-elb-http-not-used [12, 0, 0, 10]; CKV2_AWS_20 [12, 0, 0, 10]; CKV_AWS_378 [10, 0, 0, 10]; CKV2_AWS_42 [3, 2, 1, 3]; aws-cloudfront-use-secure-tls-policy [3, 0, 1, 3]; CKV2_AWS_69 [2, 0, 0, 2]; CKV_AWS_31 [1, 0, 0, 2]; CKV_AWS_174 [0, 2, 0, 0]; aws-elb-use-secure-tls-policy [0, 0, 1, 0]

at rest rules (L1, L2, L3, L4): aws-ec2-enable-at-rest-encryption [7, 0, 1, 4]; aws-sqs-enable-queue-encryption [default on] [8, 0, 0, 4]; aws-sns-enable-topic-encryption [5, 0, 0, 5]; aws-s3-enable-bucket-encryption [default on] [4, 0, 0, 2]; aws-rds-encrypt-instance-storage-data [2, 0, 0, 4]; aws-dynamodb-enable-at-rest-encryption [default on] [3, 0, 0, 1]; aws-eks-encrypt-secrets [default on] [0, 0, 0, 3]; aws-rds-enable-performance-insights-encryption [default on] [1, 0, 0, 1]; CKV_AWS_240 [0, 0, 1, 0]

aws-eks-encrypt-secrets: Kubernetes versions each configuration names: ["r77 ['1.29']", "r157 ['1.29']", "r317 ['1.30']"]

## Load-balancer front ends

Configurations by how many of ['CKV2_AWS_20', 'CKV_AWS_103', 'CKV_AWS_378', 'aws-elb-http-not-used'] fire: {4: 20, 3: 2, 1: 1}; all four, by level: {'L1': 10, 'L4': 10}

Counting ['CKV2_AWS_20', 'CKV_AWS_103', 'aws-elb-http-not-used'] once per configuration removes 44 findings; means L1 70.7, L2 32.5, L3 30.4, L4 46.4; L1→L3 -57%; L3 below L4 34%; Dunn L3–L4 p = 0.00463

Ingress findings on load-balancer security groups (resource name begins 'alb' or 'lb'): L1 13, L2 5, L3 5, L4 12; elsewhere: L1 8, L2 11, L3 3, L4 6; resources matched: ['aws_security_group.alb', 'aws_security_group.alb_sg', 'aws_security_group.alb_sg[0]', 'aws_security_group_rule.alb_ingress_https', 'aws_vpc_security_group_ingress_rule.alb_http_ingress', 'aws_vpc_security_group_ingress_rule.alb_http_redirect_ipv4']

aws-elb-alb-not-public (uncategorised): L1 13, L2 6, L3 6, L4 12

## Findings both scanners reported

L1 283 of 661 (43%), L2 104 of 440 (24%), L3 57 of 298 (19%), L4 250 of 587 (43%); all levels 694 of 1986 (35%)

## What aws-iam-no-policy-wildcards flags

Unresolved references with a suffix, by shape: {'<ref>:*': 15, '<ref>/*': 3}; by the resource type referenced with that suffix: {'aws_cloudwatch_log_group:*': 15, 'aws_s3_bucket/*': 2, 'aws_cloudwatch_log_group/*': 1}

The same, by level (L1, L2, L3, L4): aws_cloudwatch_log_group/* [0, 0, 1, 0]; aws_cloudwatch_log_group:* [0, 7, 8, 0]; aws_s3_bucket/* [1, 0, 0, 1]

Literal ARNs containing *: {'arn:aws:logs:*:*:*': 5, 'arn:aws:logs:*:*:log-group:/ec2/production/*': 1, '/uploads/raw/*': 1}

Other IAM group, mean per KLOC L1 1.39, L2 2.54, L3 2.10, L4 0.59: H = 17.97, p = 4.46 × 10^-4, η²_H = 0.059, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.0255 | Yes |
| L1 – L3 | 0.0453 | Yes |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.00612 | Yes |
| L3 – L4 | 0.0119 | Yes |

Other IAM group without wildcard findings that show no *, mean per KLOC L1 1.22, L2 2.23, L3 1.83, L4 0.41: H = 17.54, p = 5.46 × 10^-4, η²_H = 0.057, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.114 | No |
| L1 – L3 | 0.0284 | Yes |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.0168 | Yes |
| L3 – L4 | 0.00322 | Yes |

Bare * alone, mean per KLOC L1 0.08, L2 0.66, L3 0.31, L4 0.06: H = 8.61, p = 0.035, η²_H = 0.022, n = 259

| Comparison | p (Bonferroni) | Significant |
|---|---|---|
| L1 – L2 | 0.202 | No |
| L1 – L3 | 0.592 | No |
| L1 – L4 | 1 | No |
| L2 – L3 | 1 | No |
| L2 – L4 | 0.0919 | No |
| L3 – L4 | 0.307 | No |
