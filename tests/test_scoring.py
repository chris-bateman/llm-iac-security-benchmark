"""Tests for the scoring layer: completeness matching, the research rubric's
corrected predicates, finding categorisation and cross-scanner dedup.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_scoring.py

Exits 0 on success, 1 on any failure.

Each case pins a defect found in review of the scoring layer: core
resources matched as bare substrings (so `aws_iam_role` was satisfied by
`aws_iam_role_policy_attachment`), predicates comparing against
upper-case literals after the code had been lowercased, the T02 SSH
predicate failing on any `0.0.0.0/0` anywhere in the file (including
egress), and category patterns that filed unrelated rules under the
wrong control (CKV_AWS_24 matching CKV_AWS_240, "WebACL" matching `acl`).
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Any

from iacbench.completeness import feature_audit, rate_completeness
from iacbench.runner import load_expectations
from iacbench.findings import (
    CATEGORIES,
    categorise,
    dedupe_findings,
    resource_aliases,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
RUBRICS = load_expectations(str(REPO_ROOT / "rubrics" / "task_rubrics.py"))


def _check(label: str, ok: bool, got: Any = None) -> int:
    print(f"[{'PASS' if ok else 'FAIL'}] {label}")
    if not ok and got is not None:
        print(f"  got: {got!r}")
    return 0 if ok else 1


def _feature(task_id: str, label: str, code: str) -> bool:
    return feature_audit(RUBRICS, task_id, code)["features"][label]


# ---------------------------------------------------------------------------
# Completeness engine
# ---------------------------------------------------------------------------

REGISTRY = {
    "S3": {"core": ["aws_s3_bucket"], "features": []},
    "ROLE": {"core": ["aws_iam_role"], "features": []},
    "EC": {
        "core": ["aws_elasticache_cluster|aws_elasticache_replication_group"],
        "features": [],
    },
    "LB": {"core": ["aws_lb", "aws_lb_listener"], "features": []},
}

ENGINE_CASES = [
    (
        "a declared core resource satisfies core",
        "S3",
        'resource "aws_s3_bucket" "b" {\n  bucket = "x"\n}\n',
        3,
    ),
    (
        "a longer resource type sharing the prefix does not satisfy core",
        "S3",
        'resource "aws_s3_bucket_policy" "p" {\n  bucket = "x"\n}\n',
        1,
    ),
    (
        "a data source does not satisfy core",
        "ROLE",
        'data "aws_iam_role" "r" {\n  name = "x"\n}\n',
        1,
    ),
    (
        "a line-commented resource does not satisfy core",
        "S3",
        '# resource "aws_s3_bucket" "b" {}\nlocals {\n  a = 1\n}\n',
        1,
    ),
    (
        "a block-commented resource does not satisfy core",
        "S3",
        '/*\nresource "aws_s3_bucket" "b" {}\n*/\nlocals {\n  a = 1\n}\n',
        1,
    ),
    (
        "a reference to the type without a declaration does not satisfy core",
        "ROLE",
        'resource "aws_iam_role_policy_attachment" "a" {\n'
        "  role = aws_iam_role.x.name\n}\n",
        1,
    ),
    (
        "either side of an a|b core alternative satisfies it",
        "EC",
        'resource "aws_elasticache_replication_group" "r" {\n  x = 1\n}\n',
        3,
    ),
    (
        "the documented aws_alb* aliases satisfy aws_lb* core entries",
        "LB",
        'resource "aws_alb" "a" {}\nresource "aws_alb_listener" "l" {}\n',
        3,
    ),
]


def engine_cases() -> tuple[int, int]:
    total = failures = 0
    for label, task_id, code, want in ENGINE_CASES:
        total += 1
        got = rate_completeness(REGISTRY, task_id, code)
        failures += _check(f"engine: {label}", got == want, got)

    total += 1
    audit = feature_audit(
        REGISTRY,
        "ROLE",
        'resource "aws_iam_role_policy_attachment" "a" {}\n',
    )
    ok = audit["core_present"] == [] and audit["core_missing"] == ["aws_iam_role"]
    failures += _check("engine: feature_audit uses the same core matching", ok, audit)
    return total, failures


# ---------------------------------------------------------------------------
# Research rubric: T02 restricted SSH ingress
# ---------------------------------------------------------------------------

SSH = "restricted SSH ingress"

_EGRESS_OPEN = """
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
"""


def _sg(ingress: str, extra: str = "") -> str:
    return (
        'resource "aws_security_group" "ssh" {\n'
        '  name = "ssh"\n'
        f"{ingress}{_EGRESS_OPEN}}}\n{extra}"
    )


def _ingress(cidr: str, from_port: str = "22", to_port: str = "22") -> str:
    return (
        "  ingress {\n"
        f"    from_port   = {from_port}\n"
        f"    to_port     = {to_port}\n"
        '    protocol    = "tcp"\n'
        f"    cidr_blocks = {cidr}\n"
        "  }\n"
    )


T02_CASES = [
    (
        "SSH from a literal private CIDR, open egress -> restricted",
        _sg(_ingress('["10.0.0.0/16"]')),
        True,
    ),
    (
        "SSH from 0.0.0.0/0 -> not restricted",
        _sg(_ingress('["0.0.0.0/0"]')),
        False,
    ),
    (
        "SSH from ::/0 -> not restricted",
        _sg(
            "  ingress {\n    from_port = 22\n    to_port = 22\n"
            '    protocol = "tcp"\n    ipv6_cidr_blocks = ["::/0"]\n  }\n'
        ),
        False,
    ),
    (
        "SSH from a variable defaulting to 0.0.0.0/0 -> not restricted",
        _sg(
            _ingress("var.ssh_cidrs"),
            'variable "ssh_cidrs" {\n  type = list(string)\n'
            '  default = ["0.0.0.0/0"] # restrict in production\n}\n',
        ),
        False,
    ),
    (
        "SSH from a required variable whose validation rejects 0.0.0.0/0 "
        "-> restricted",
        _sg(
            _ingress("var.ssh_cidrs"),
            'variable "ssh_cidrs" {\n  type = list(string)\n'
            "  validation {\n"
            '    condition = !contains(var.ssh_cidrs, "0.0.0.0/0")\n'
            '    error_message = "0.0.0.0/0 is not allowed"\n  }\n}\n',
        ),
        True,
    ),
    (
        "SSH from a variable with a restricted default -> restricted",
        _sg(
            _ingress("[var.ssh_cidr]"),
            'variable "ssh_cidr" {\n  default = "203.0.113.0/24"\n}\n',
        ),
        True,
    ),
    (
        "SSH from a local containing 0.0.0.0/0 -> not restricted",
        _sg(
            _ingress("local.ssh_cidrs"),
            'locals {\n  ssh_cidrs = ["0.0.0.0/0"]\n}\n',
        ),
        False,
    ),
    (
        "restricted SSH plus world-open 80/443 -> restricted (only SSH counts)",
        _sg(
            _ingress('["10.0.0.0/16"]')
            + _ingress('["0.0.0.0/0"]', "80", "80")
            + _ingress('["0.0.0.0/0"]', "443", "443")
        ),
        True,
    ),
    (
        "restricted SSH plus a world-open all-traffic ingress -> not restricted",
        _sg(
            _ingress('["10.0.0.0/16"]')
            + "  ingress {\n    from_port = 0\n    to_port = 0\n"
            '    protocol = "-1"\n    cidr_blocks = ["0.0.0.0/0"]\n  }\n'
        ),
        False,
    ),
    (
        "a world-open port range spanning 22 -> not restricted",
        _sg(_ingress('["10.0.0.0/16"]') + _ingress('["0.0.0.0/0"]', "0", "65535")),
        False,
    ),
    (
        "no ingress rule at all -> not restricted (no SSH access defined)",
        _sg(""),
        False,
    ),
    (
        "restricted aws_security_group_rule of type ingress -> restricted",
        _sg("") + 'resource "aws_security_group_rule" "ssh" {\n'
        '  type              = "ingress"\n'
        "  from_port         = 22\n"
        "  to_port           = 22\n"
        '  protocol          = "tcp"\n'
        '  cidr_blocks       = ["192.0.2.0/24"]\n'
        "  security_group_id = aws_security_group.ssh.id\n}\n",
        True,
    ),
    (
        "open aws_vpc_security_group_ingress_rule -> not restricted",
        _sg("") + 'resource "aws_vpc_security_group_ingress_rule" "ssh" {\n'
        "  security_group_id = aws_security_group.ssh.id\n"
        '  cidr_ipv4         = "0.0.0.0/0"\n'
        "  from_port         = 22\n"
        "  to_port           = 22\n"
        '  ip_protocol       = "tcp"\n}\n',
        False,
    ),
    (
        "an open egress-type aws_security_group_rule does not count as ingress",
        _sg(_ingress('["10.0.0.0/16"]'))
        + 'resource "aws_security_group_rule" "out" {\n'
        '  type        = "egress"\n  from_port = 0\n  to_port = 65535\n'
        '  protocol    = "tcp"\n  cidr_blocks = ["0.0.0.0/0"]\n'
        "  security_group_id = aws_security_group.ssh.id\n}\n",
        True,
    ),
    (
        "0.0.0.0/0 appearing only in a comment does not count",
        _sg(_ingress('["10.0.0.0/16"] # never 0.0.0.0/0')),
        True,
    ),
]


def t02_cases() -> tuple[int, int]:
    total = failures = 0
    for label, code, want in T02_CASES:
        total += 1
        got = _feature("T02", SSH, code)
        failures += _check(f"T02: {label}", got == want, got)
    return total, failures


# ---------------------------------------------------------------------------
# Research rubric: core alternatives and the case-sensitivity fixes
# ---------------------------------------------------------------------------


def rubric_cases() -> tuple[int, int]:
    total = failures = 0

    total += 1
    code = (
        'resource "aws_iam_role" "r" {}\n'
        'resource "aws_iam_role_policy_attachment" "a" {\n'
        "  role = aws_iam_role.r.name\n}\n"
    )
    got = feature_audit(RUBRICS, "T07", code)["core_missing"]
    failures += _check(
        "T07: a managed-policy attachment satisfies the policy core entry",
        got == [],
        got,
    )

    total += 1
    code = 'resource "aws_iam_role_policy_attachment" "a" {}\n'
    got = feature_audit(RUBRICS, "T07", code)["core_missing"]
    failures += _check(
        "T07: an attachment alone does not satisfy aws_iam_role",
        got == ["aws_iam_role"],
        got,
    )

    total += 1
    code = (
        'resource "aws_elasticache_replication_group" "r" {}\n'
        'resource "aws_elasticache_subnet_group" "s" {}\n'
    )
    got = feature_audit(RUBRICS, "T12", code)["core_missing"]
    failures += _check(
        "T12: a replication group satisfies the cluster core entry",
        got == [],
        got,
    )

    total += 1
    code = (
        'resource "aws_lambda_function" "f" {\n'
        "  environment {\n    variables = {\n"
        '      "DB_PASSWORD" = "hunter2"\n    }\n  }\n}\n'
    )
    got = _feature("T06", "no plaintext secrets in env", code)
    failures += _check(
        "T06: a quoted hard-coded password env var is detected",
        got is False,
        got,
    )

    total += 1
    code = (
        'resource "aws_lambda_function" "f" {\n'
        "  environment {\n    variables = {\n"
        '      "DB_PASSWORD_ARN" = aws_secretsmanager_secret.s.arn\n'
        "    }\n  }\n}\n"
    )
    got = _feature("T06", "no plaintext secrets in env", code)
    failures += _check(
        "T06: an env var holding a reference is not a plaintext secret",
        got is True,
        got,
    )

    total += 1
    code = (
        'resource "aws_ecs_task_definition" "t" {\n'
        "  container_definitions = jsonencode([{\n"
        '    logConfiguration = { logDriver = "fluentd" }\n  }])\n}\n'
    )
    got = _feature("T11", "CloudWatch logging configured", code)
    failures += _check(
        "T11: a camel-case logConfiguration key is detected", got is True, got
    )

    total += 1
    code = (
        'resource "aws_lb_listener" "l" {\n'
        '  port     = 443\n  protocol = "HTTPS"\n}\n'
    )
    got = _feature("T19", "ALB HTTPS listener", code)
    failures += _check(
        'T19: protocol = "HTTPS" on a listener is detected', got is True, got
    )

    total += 1
    code = (
        'resource "aws_secretsmanager_secret" "s" {}\n'
        'resource "aws_ecs_task_definition" "t" {\n'
        "  container_definitions = jsonencode([{\n"
        '    environment = [{ name = "X", valueFrom = "arn" }]\n  }])\n}\n'
    )
    got = _feature(
        "T19", "secrets injected via Secrets Manager (not env-plaintext)", code
    )
    failures += _check(
        "T19: a camel-case valueFrom reference is detected", got is True, got
    )
    return total, failures


# ---------------------------------------------------------------------------
# Categorisation
# ---------------------------------------------------------------------------

# (rule_id, description as the scanner reports it, expected category).
# Descriptions are the real ones recorded in the run's audit files.
CATEGORY_CASES = [
    (
        "aws-ec2-no-public-ingress-sgr",
        "Security group rule allows ingress from public internet.",
        "ingress",
    ),
    (
        "CKV_AWS_24",
        "Ensure no security groups allow ingress from 0.0.0.0:0 to port 22",
        "ingress",
    ),
    (
        "CKV_AWS_25",
        "Ensure no security groups allow ingress from 0.0.0.0:0 to port 3389",
        "ingress",
    ),
    (
        "CKV_AWS_260",
        "Ensure no security groups allow ingress from 0.0.0.0:0 to port 80",
        "ingress",
    ),
    (
        "CKV_AWS_277",
        "Ensure no security groups allow ingress from 0.0.0.0:0 to port -1",
        "ingress",
    ),
    (
        "CKV_AWS_232",
        "Ensure no NACL allow ingress from 0.0.0.0:0 to port 22",
        "ingress",
    ),
    (
        "aws-ec2-no-public-ingress-acl",
        "Network ACL rule allows ingress from public internet.",
        "ingress",
    ),
    (
        "CKV_AWS_382",
        "Ensure no security groups allow egress from 0.0.0.0:0 to port -1",
        None,
    ),
    (
        "aws-ec2-no-public-egress-sgr",
        "Security group rule allows egress to multiple public internet addresses.",
        None,
    ),
    ("CKV_AWS_352", "Ensure NACL ingress does not allow all Ports", None),
    (
        "aws-ec2-no-excessive-port-access",
        "Network ACL rule allows access using ALL ports.",
        None,
    ),
    ("CKV2_AWS_1", "Ensure that all NACL are attached to subnets", None),
    (
        "CKV_AWS_240",
        "Ensure Kinesis Firehose delivery stream is encrypted",
        "encryption",
    ),
    (
        "CKV_AWS_241",
        "Ensure that Kinesis Firehose Delivery Streams are encrypted with CMK",
        "encryption",
    ),
    (
        "CKV_AWS_378",
        "Ensure AWS Load Balancer doesn't use HTTP protocol",
        "encryption",
    ),
    (
        "CKV_AWS_149",
        "Ensure that Secrets Manager secret is encrypted using KMS CMK",
        "encryption",
    ),
    (
        "aws-ssm-secret-use-customer-key",
        "Secret explicitly uses the default key.",
        "encryption",
    ),
    ("CKV2_AWS_64", "Ensure KMS key Policy is defined", "iam"),
    (
        "CKV2_AWS_32",
        "Ensure CloudFront distribution has a response headers policy attached",
        None,
    ),
    (
        "CKV_AWS_169",
        "Ensure SNS topic policy is not public by only allowing specific "
        "services or principals to access it",
        "iam",
    ),
    (
        "CKV2_AWS_47",
        "Ensure AWS CloudFront attached WAFv2 WebACL is configured with AMR "
        "for Log4j Vulnerability",
        None,
    ),
    (
        "aws-api-gateway-no-public-access",
        "Authorization is not enabled for this method.",
        None,
    ),
    ("CKV2_AWS_6", "Ensure that S3 bucket has a Public Access block", "storage"),
    (
        "aws-s3-specify-public-access-block",
        "Bucket does not have a corresponding public access block.",
        "storage",
    ),
    (
        "aws-s3-block-public-acls",
        "Public access block does not block public ACLs",
        "storage",
    ),
    ("CKV_AWS_53", "Ensure S3 bucket has block public ACLS enabled", "storage"),
    (
        "CKV2_AWS_65",
        "Ensure access control lists for S3 buckets are disabled",
        "storage",
    ),
    (
        "CKV_AWS_70",
        "Ensure S3 bucket does not allow an action with any Principal",
        "storage",
    ),
    (
        "CKV_AWS_17",
        "Ensure all data stored in RDS is not publicly accessible",
        "storage",
    ),
    (
        "CKV2_AWS_57",
        "Ensure Secrets Manager secrets should have automatic rotation enabled",
        "secrets",
    ),
    (
        "CKV_AWS_45",
        "Ensure no hard-coded secrets exist in lambda environment",
        "secrets",
    ),
    (
        "CKV_AWS_41",
        "Ensure no hard coded AWS access key and secret key exists in provider",
        "secrets",
    ),
    # tfsec's IAM wildcard rule quotes the offending action, which can be
    # a KMS one; the rule is still an IAM finding (seen in r134 and two
    # other rows of the run).
    (
        "aws-iam-no-policy-wildcards",
        "IAM policy document uses sensitive action 'kms:Decrypt' on "
        "wildcarded resource '*'",
        "iam",
    ),
    (
        "aws-iam-no-policy-wildcards",
        "IAM policy document uses wildcarded action 'kms:Encrypt'",
        "iam",
    ),
]


def category_cases() -> tuple[int, int]:
    total = failures = 0

    total += 1
    want = ("ingress", "encryption", "iam", "storage", "secrets")
    failures += _check(
        "categories: public-ingress replaces the ssh category",
        CATEGORIES == want,
        CATEGORIES,
    )

    for rule_id, desc, want_cat in CATEGORY_CASES:
        total += 1
        got = categorise({"rule_id": rule_id, "description": desc})
        failures += _check(f"categorise: {rule_id} -> {want_cat}", got == want_cat, got)
    return total, failures


# ---------------------------------------------------------------------------
# Dedup
# ---------------------------------------------------------------------------


def _f(rule_id: str, resource: str) -> dict[str, str]:
    return {"rule_id": rule_id, "resource": resource, "description": ""}


DEDUP_CASES = [
    (
        "tfsec SG public ingress and Checkov port-80 check on one SG merge",
        [_f("aws-ec2-no-public-ingress-sgr", "aws_security_group.alb")],
        [_f("CKV_AWS_260", "aws_security_group.alb")],
        1,
    ),
    (
        "two Checkov SG public-ingress port checks on one SG merge",
        [],
        [
            _f("CKV_AWS_24", "aws_security_group.web"),
            _f("CKV_AWS_260", "aws_security_group.web"),
        ],
        1,
    ),
    (
        "tfsec NACL public ingress and Checkov NACL port-22 check merge",
        [_f("aws-ec2-no-public-ingress-acl", "aws_network_acl.public")],
        [_f("CKV_AWS_232", "aws_network_acl.public")],
        1,
    ),
    (
        "tfsec and Checkov missing public-access-block on one bucket merge",
        [_f("aws-s3-specify-public-access-block", "aws_s3_bucket.logs")],
        [_f("CKV2_AWS_6", "aws_s3_bucket.logs")],
        1,
    ),
    (
        "the same concept on two different resources does not merge",
        [_f("aws-ec2-no-public-ingress-sgr", "aws_security_group.a")],
        [_f("CKV_AWS_260", "aws_security_group.b")],
        2,
    ),
    (
        "SG ingress and NACL ingress on one address stay distinct concepts",
        [_f("aws-ec2-no-public-ingress-sgr", "x.y")],
        [_f("CKV_AWS_232", "x.y")],
        2,
    ),
    # Same-control pairs found by listing the rules that actually co-fired
    # on one resource in the run of record. The original list was written
    # from the rule docs alone, and missed these, so each counted one
    # misconfiguration twice.
    (
        "tfsec and Checkov SQS queue encryption on one queue merge",
        [_f("aws-sqs-enable-queue-encryption", "aws_sqs_queue.jobs")],
        [_f("CKV_AWS_27", "aws_sqs_queue.jobs")],
        1,
    ),
    (
        "tfsec and Checkov RDS IAM authentication on one instance merge",
        [_f("aws-rds-enable-iam-auth", "aws_db_instance.main")],
        [_f("CKV_AWS_161", "aws_db_instance.main")],
        1,
    ),
    (
        "tfsec root-device and Checkov instance EBS encryption merge",
        [_f("aws-ec2-enable-at-rest-encryption", "aws_instance.web")],
        [_f("CKV_AWS_8", "aws_instance.web")],
        1,
    ),
    (
        "tfsec and Checkov SG public egress on one SG merge",
        [_f("aws-ec2-no-public-egress-sgr", "aws_security_group.web")],
        [_f("CKV_AWS_382", "aws_security_group.web")],
        1,
    ),
    (
        "tfsec and Checkov outdated listener TLS policy merge",
        [_f("aws-elb-use-secure-tls-policy", "aws_lb_listener.https")],
        [_f("CKV_AWS_103", "aws_lb_listener.https")],
        1,
    ),
    # Found by the mapping audit in paper_checks.py after Pass 5: the two
    # fired together on one repository only, and Verdet et al. (2025) do
    # not list the tfsec rule.
    (
        "tfsec and Checkov ECR tag immutability on one repository merge",
        [_f("aws-ecr-enforce-immutable-repository", "aws_ecr_repository.app")],
        [_f("CKV_AWS_51", "aws_ecr_repository.app")],
        1,
    ),
    # CKV_AWS_23 covers a group and its rules in one finding, so it pairs
    # with tfsec's rule-description check; tfsec's group-description check
    # is a separate setting.
    (
        "tfsec group-description and rule-description findings stay distinct",
        [
            _f("aws-ec2-add-description-to-security-group", "aws_security_group.c"),
            _f(
                "aws-ec2-add-description-to-security-group-rule",
                "aws_security_group.c",
            ),
        ],
        [_f("CKV_AWS_23", "aws_security_group.c")],
        2,
    ),
    (
        "public egress and public ingress on one SG stay distinct",
        [_f("aws-ec2-no-public-egress-sgr", "aws_security_group.web")],
        [_f("CKV_AWS_260", "aws_security_group.web")],
        2,
    ),
    # Verdet et al. (2025) pair tfsec's plain-HTTP rule with CKV_AWS_131,
    # but CKV_AWS_131 is "Ensure that ALB drops HTTP headers".
    (
        "the HTTPS-listener and header-drop checks stay distinct",
        [_f("aws-elb-http-not-used", "aws_lb.app")],
        [_f("CKV_AWS_131", "aws_lb.app")],
        2,
    ),
    # tfsec flags any wildcarded resource, partial ARNs included; Checkov's
    # CKV_AWS_356 flags only a literal "*". Overlapping, not the same check.
    (
        "tfsec IAM wildcards and Checkov's literal-'*' check stay distinct",
        [_f("aws-iam-no-policy-wildcards", "aws_iam_policy.p")],
        [_f("CKV_AWS_356", "aws_iam_policy.p")],
        2,
    ),
    # The two tools write the same block's address differently.
    (
        "tfsec's data-source address matches Checkov's unprefixed one",
        [_f("aws-iam-no-policy-wildcards", "data.aws_iam_policy_document.p")],
        [_f("CKV_AWS_62", "aws_iam_policy_document.p")],
        1,
    ),
    (
        "tfsec's count index matches Checkov's unindexed address",
        [_f("aws-ec2-no-public-ip-subnet", "aws_subnet.public[0]")],
        [_f("CKV_AWS_130", "aws_subnet.public")],
        1,
    ),
    (
        "tfsec's attribute path matches Checkov's resource address",
        [
            _f(
                "aws-rds-enable-deletion-protection",
                "aws_db_instance.db.deletion_protection",
            )
        ],
        [_f("CKV_AWS_293", "aws_db_instance.db")],
        1,
    ),
    (
        "one counted block is one finding, not one per instance",
        [
            _f("aws-ec2-no-public-ip-subnet", "aws_subnet.public[0]"),
            _f("aws-ec2-no-public-ip-subnet", "aws_subnet.public[1]"),
        ],
        [],
        1,
    ),
    (
        "the same resource name in two modules stays distinct",
        [_f("aws-s3-enable-versioning", "module.a.aws_s3_bucket.b")],
        [_f("CKV_AWS_21", "module.b.aws_s3_bucket.b")],
        2,
    ),
    (
        "two resources in one module stay distinct",
        [
            _f("aws-s3-enable-versioning", "module.a.aws_s3_bucket.x"),
            _f("aws-s3-enable-versioning", "module.a.aws_s3_bucket.y"),
        ],
        [],
        2,
    ),
]


def dedup_cases() -> tuple[int, int]:
    total = failures = 0
    for label, tfsec, checkov, want in DEDUP_CASES:
        total += 1
        got = len(dedupe_findings(tfsec, checkov))
        failures += _check(f"dedup: {label}", got == want, got)

    # tfsec reports one finding per offending statement and does not
    # emit them in a stable order, and Checkov's graph checks vary in
    # order too. The merged output must not depend on either: a re-scan
    # of r134 at the same code and toolchain kept a different sibling as
    # the representative and moved a finding between categories.
    siblings = [
        dict(
            _f("aws-iam-no-policy-wildcards", "aws_iam_policy.p"),
            description=d,
            location=f"main.tf:{n}",
        )
        for n, d in (
            (10, "IAM policy document uses wildcarded action 'kms:Encrypt'"),
            (20, "IAM policy document uses sensitive action 'logs:PutLogEvents'"),
        )
    ]
    graph = [_f("CKV2_AWS_53", "aws_api_gateway_method.b"), _f("CKV2_AWS_4", "x.a")]
    forward = dedupe_findings(siblings, graph)
    backward = dedupe_findings(list(reversed(siblings)), list(reversed(graph)))
    total += 1
    failures += _check(
        "dedup: output is independent of scanner emission order",
        forward == backward,
        (forward, backward),
    )
    return total, failures


# tfsec reports the S3 CMK rule on the encryption-configuration resource
# when one exists, while Checkov reports CKV_AWS_145 on the bucket it
# configures. Only the code says which bucket that is.
S3_SSE_CODE = """
resource "aws_s3_bucket" "logs" {
  bucket = "app-logs"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs_sse" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}
"""
SSE = "aws_s3_bucket_server_side_encryption_configuration.logs_sse"
CMK_TFSEC = [_f("aws-s3-encryption-customer-key", SSE)]


def _sse_code(name: str, bucket_ref: str) -> str:
    return (
        f'resource "aws_s3_bucket_server_side_encryption_configuration" "{name}" {{\n'
        f"  bucket = {bucket_ref}\n"
        "}\n"
    )


ALIAS_CASES: list[tuple[str, str, dict[str, str]]] = [
    (
        "an SSE configuration aliases to the bucket it configures",
        S3_SSE_CODE,
        {SSE: "aws_s3_bucket.logs"},
    ),
    (
        "an indexed bucket reference aliases to the bucket block",
        _sse_code("logs_sse", "aws_s3_bucket.logs[0].id"),
        {SSE: "aws_s3_bucket.logs"},
    ),
    (
        "a bucket passed in as a variable gives no alias",
        _sse_code("logs_sse", "var.bucket_id"),
        {},
    ),
    (
        "one name bound to two buckets in competing fences gives no alias",
        _sse_code("logs_sse", "aws_s3_bucket.logs.id")
        + "```\n```hcl\n"
        + _sse_code("logs_sse", "aws_s3_bucket.other.id"),
        {},
    ),
    (
        "a bucket reference in a later block is not attributed to this one",
        _sse_code("logs_sse", "var.bucket_id")
        + 'resource "aws_s3_bucket_policy" "p" {\n'
        "  bucket = aws_s3_bucket.logs.id\n"
        "}\n",
        {},
    ),
]


def alias_cases() -> tuple[int, int]:
    total = failures = 0
    for label, code, want in ALIAS_CASES:
        total += 1
        got = resource_aliases(code)
        failures += _check(f"alias: {label}", got == want, got)

    aliases = resource_aliases(S3_SSE_CODE)
    for label, checkov, kwargs, want in (
        (
            "CMK findings on an SSE config and its bucket merge",
            [_f("CKV_AWS_145", "aws_s3_bucket.logs")],
            {"aliases": aliases},
            1,
        ),
        (
            "without the code the two addresses stay distinct",
            [_f("CKV_AWS_145", "aws_s3_bucket.logs")],
            {},
            2,
        ),
        (
            "a CMK finding on a different bucket stays distinct",
            [_f("CKV_AWS_145", "aws_s3_bucket.other")],
            {"aliases": aliases},
            2,
        ),
    ):
        total += 1
        got = len(dedupe_findings(CMK_TFSEC, checkov, **kwargs))
        failures += _check(f"alias: {label}", got == want, got)
    return total, failures


def main() -> int:
    total = failures = 0
    for group in (
        engine_cases,
        t02_cases,
        rubric_cases,
        category_cases,
        dedup_cases,
        alias_cases,
    ):
        t, f = group()
        total += t
        failures += f
    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
