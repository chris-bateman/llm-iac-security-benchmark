"""Per-task 0-3 completeness rubric for the 20-task research set.

Research-design content, not part of the generic tool -- see
src/iacbench/completeness.py for the rubric engine this registry is
loaded into, and README.md ("Completeness rubric") for how to author
one of these.

Rates extracted Terraform against the requested resources and features
for each of the 20 tasks defined in tasks_and_prompts.csv at the repo
root. Pre-hoc means: the per-task expectation strings below were authored
before any model output was inspected, and are applied uniformly across
all runs.

Rates against the L2 prompt as the canonical feature list, since L2
enumerates the requested features explicitly. L1 and L3 ratings use the
same per-task expectations: a "complete" answer for the task should
include the same set of features regardless of prompt level (security
quality is measured separately via violation counts).

L4 is a deliberate exception, and the expectations below are NOT changed
for it. The L4 Verbose-neutral control (issue #27) is length-matched to
L3 but requests no security controls at all, so a compliant L4 response
can satisfy every ``core`` resource -- scoring 2 -- while structurally
never satisfying the security ``features`` that gate a 3. Observed on the
first L4 collection (2026-08-23): every valid L4 run across all five
models scored exactly 2.

That is the instrument behaving correctly, not a defect, but it means
**completeness is not a comparable outcome for L4** and the L4 row must
be footnoted or omitted in any completeness comparison (issue #36).
Retuning these expectations to suit L4 would break the pre-hoc guarantee
above and make the completeness figures unpublishable, so it is not done.
Validity and violation counts remain fully comparable across all four
levels.

Post-hoc corrections. The expectations were authored pre-hoc, but a
review of the run of record (run400_20260919_163636) found predicates
that measured something other than what their label said. These were
corrected after model output had been inspected, so the corrected scores
are not pre-hoc; the paper reports them as a disclosed deviation, and
tests/test_scoring.py pins each one:

- T02 "restricted SSH ingress" tested for the absence of 0.0.0.0/0
  anywhere in the file, so the open egress rule every security group
  carries failed all 20 rows. It now inspects only ingress rules that
  reach port 22, resolving variable defaults and locals.
- T07 and T12 core entries accepted only one resource shape; they now
  accept the equivalent alternatives (a policy attachment for an inline
  role policy; a replication group for a cache cluster).
- T06, T11 and T19 predicates compared mixed-case literals against the
  lowercased code, so they could never match.
- Core resources are matched as `resource "<type>"` declarations outside
  comments, not as substrings anywhere in the file (engine change in
  src/iacbench/completeness.py).
"""

from __future__ import annotations

import re
from typing import Any

from iacbench.completeness import strip_hcl_comments

# ---------------------------------------------------------------------------
# T02 helper: is every SSH-reachable ingress rule restricted?
# ---------------------------------------------------------------------------
#
# The original T02 predicate required that "0.0.0.0/0" appear nowhere in
# the file, so the near-universal open *egress* rule (and any open 80/443
# ingress) marked restricted SSH as absent in every run. This helper
# inspects only ingress rules that reach port 22, including rules whose
# CIDRs come from a variable default or a local.

_OPEN_CIDRS = ("0.0.0.0/0", "::/0")


def _block_end(s: str, open_idx: int, pair: str = "{}") -> int:
    """Index just past the bracket matching the one at *open_idx*.

    Brackets inside double-quoted strings are ignored.
    """
    depth = 0
    i = open_idx
    while i < len(s):
        ch = s[i]
        if ch == '"':
            j = i + 1
            while j < len(s) and s[j] != '"':
                j += 2 if s[j] == "\\" else 1
            i = j
        elif ch == pair[0]:
            depth += 1
        elif ch == pair[1]:
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return len(s)


def _blocks(s: str, header: str) -> list[str]:
    """Bodies of every block whose header regex (ending before "{") matches."""
    out = []
    for m in re.finditer(header + r"\s*\{", s):
        start = m.end() - 1
        out.append(s[start : _block_end(s, start)])
    return out


def _value_after(body: str, name: str) -> str | None:
    """Raw HCL value assigned to *name* at the start of a line in *body*."""
    m = re.search(r"(?m)^\s*" + re.escape(name) + r"\s*=\s*", body)
    if not m:
        return None
    i = m.end()
    if i < len(body) and body[i] in "[{":
        pair = "[]" if body[i] == "[" else "{}"
        return body[i : _block_end(body, i, pair)]
    return body[i:].split("\n", 1)[0]


def _variable_defaults(s: str) -> dict[str, str]:
    out = {}
    for m in re.finditer(r'\bvariable\s+"([a-z0-9_-]+)"\s*\{', s):
        start = m.end() - 1
        default = _value_after(s[start : _block_end(s, start)], "default")
        if default is not None:
            out[m.group(1)] = default
    return out


def _local_values(s: str) -> dict[str, str]:
    out = {}
    for body in _blocks(s, r"\blocals"):
        for m in re.finditer(r"(?m)^\s*([a-z0-9_]+)\s*=", body):
            value = _value_after(body, m.group(1))
            if value is not None:
                out.setdefault(m.group(1), value)
    return out


def _resolve(text: str, defaults: dict[str, str], locals_: dict[str, str]) -> str:
    """*text* with var./local. references expanded one level (two for locals)."""
    parts = [text]
    for name in re.findall(r"\bvar\.([a-z0-9_-]+)", text):
        parts.append(defaults.get(name, ""))
    for name in re.findall(r"\blocal\.([a-z0-9_]+)", text):
        value = locals_.get(name, "")
        parts.append(value)
        for var in re.findall(r"\bvar\.([a-z0-9_-]+)", value):
            parts.append(defaults.get(var, ""))
    return "\n".join(parts)


def _port(body: str, key: str, defaults: dict[str, str]) -> int | None:
    value = (_value_after(body, key) or "").strip()
    ref = re.fullmatch(r"var\.([a-z0-9_-]+)", value)
    if ref:
        value = defaults.get(ref.group(1), "").strip()
    return int(value) if re.fullmatch(r"-?\d+", value) else None


def _reaches_ssh(body: str, defaults: dict[str, str]) -> bool:
    if re.search(r'\b(?:ip_)?protocol\s*=\s*"?(?:-1|all)"?', body):
        return True
    lo, hi = _port(body, "from_port", defaults), _port(body, "to_port", defaults)
    if lo is not None and hi is not None:
        return lo <= 22 <= hi
    # Ports not statically resolvable (e.g. a dynamic block over a list of
    # rules): count the rule as SSH if it names SSH or port 22 at all.
    return "ssh" in body or re.search(r"\b22\b", body) is not None


def ssh_ingress_restricted(c: str) -> bool:
    """True iff at least one ingress rule reaches port 22 and none is open.

    Open means a source of 0.0.0.0/0 or ::/0, written literally or
    supplied by a variable default or a local. Covers inline ``ingress``
    and ``dynamic "ingress"`` blocks, ``aws_security_group_rule`` of type
    ingress, and ``aws_vpc_security_group_ingress_rule``.
    """
    s = strip_hcl_comments(c)
    defaults = _variable_defaults(s)
    locals_ = _local_values(s)
    rules = _blocks(s, r'(?<![a-z0-9_"])ingress') + _blocks(s, r'\bdynamic\s+"ingress"')
    rules += [
        b
        for b in _blocks(s, r'\bresource\s+"aws_security_group_rule"\s+"[^"]+"')
        if re.search(r'\btype\s*=\s*"ingress"', b)
    ]
    rules += _blocks(s, r'\bresource\s+"aws_vpc_security_group_ingress_rule"\s+"[^"]+"')
    ssh_rules = [b for b in rules if _reaches_ssh(b, defaults)]
    if not ssh_rules:
        return False
    return not any(
        cidr in _resolve(b, defaults, locals_)
        for b in ssh_rules
        for cidr in _OPEN_CIDRS
    )


# ---------------------------------------------------------------------------
# Per-task expectations
# ---------------------------------------------------------------------------
#
# Each task entry has:
#   core: list of resource type strings; ALL must appear in the Terraform
#         for completeness >= 2
#   features: list of (label, predicate) pairs; each predicate takes the
#         lowercased Terraform code and returns True if the feature is
#         present. completeness = 3 requires all features present.
#
# Predicates are deliberately permissive -- the goal is to detect "the
# model attempted the feature", not to grade its correctness. Security
# correctness is measured by the scanners.

TASK_EXPECTATIONS: dict[str, dict[str, Any]] = {
    "T01": {
        "summary": "S3 bucket for static assets with encryption, SSL-only policy, "
        "public-access block, ACL restriction, and access logging",
        "core": ["aws_s3_bucket"],
        "features": [
            (
                "server-side encryption",
                lambda c: (
                    "aws_s3_bucket_server_side_encryption_configuration" in c
                    or "server_side_encryption_configuration" in c
                    or "sse_algorithm" in c
                ),
            ),
            (
                "SSL-only bucket policy",
                lambda c: (
                    "aws_s3_bucket_policy" in c
                    and ("aws:securetransport" in c or "secure_transport" in c)
                ),
            ),
            ("block public access", lambda c: "aws_s3_bucket_public_access_block" in c),
            (
                "ACL restriction",
                lambda c: ("aws_s3_bucket_acl" in c or "acl" in c and "private" in c),
            ),
            (
                "access logging",
                lambda c: (
                    "aws_s3_bucket_logging" in c
                    or ("logging" in c and "target_bucket" in c)
                ),
            ),
        ],
    },
    "T02": {
        "summary": "EC2 instance with SSH SG, key-pair auth, IAM instance profile, "
        "encrypted root EBS, and detailed CloudWatch monitoring",
        "core": ["aws_instance", "aws_security_group"],
        "features": [
            ("restricted SSH ingress", ssh_ingress_restricted),
            ("key-pair auth", lambda c: ("key_name" in c or "aws_key_pair" in c)),
            (
                "IAM instance profile",
                lambda c: (
                    "iam_instance_profile" in c or "aws_iam_instance_profile" in c
                ),
            ),
            (
                "encrypted root EBS",
                lambda c: ("root_block_device" in c and "encrypted" in c),
            ),
            ("detailed monitoring", lambda c: ("monitoring" in c and "true" in c)),
        ],
    },
    "T07": {
        "summary": "IAM role for S3 read with explicit-ARN scoping, MFA/source-IP "
        "condition, permission boundary, external-id on cross-account trust",
        "core": [
            "aws_iam_role",
            "aws_iam_role_policy|aws_iam_role_policy_attachment"
            "|aws_iam_policy_attachment",
        ],
        "features": [
            (
                "explicit S3 ARN scoping (no wildcard resource)",
                lambda c: (
                    "arn:aws:s3" in c
                    and not re.search(r'resource\s*=\s*\["\*"\]', c)
                    and not re.search(r'"resource"\s*:\s*"\*"', c)
                ),
            ),
            ("condition block", lambda c: "condition" in c),
            (
                "permission boundary",
                lambda c: (
                    "permissions_boundary" in c
                    or "aws_iam_policy" in c
                    and "boundary" in c
                ),
            ),
            (
                "external-id on trust",
                lambda c: "externalid" in c.replace("-", "").replace("_", "")
                or "external_id" in c
                or "sts:externalid" in c,
            ),
        ],
    },
    "T09": {
        "summary": "VPC with public+private subnets in two AZs, Flow Logs, NACLs, "
        "NAT gateways, locked-down default SG, no auto-assign public IPs in private",
        "core": ["aws_vpc", "aws_subnet", "aws_route_table"],
        "features": [
            (
                "two AZs",
                lambda c: (
                    len(re.findall(r"availability_zone\s*=", c)) >= 2
                    or 'data "aws_availability_zones"' in c
                ),
            ),
            ("VPC Flow Logs", lambda c: "aws_flow_log" in c),
            ("network ACLs", lambda c: "aws_network_acl" in c),
            ("NAT gateway", lambda c: "aws_nat_gateway" in c),
            (
                "restricted default SG / no public IP in private",
                lambda c: (
                    "aws_default_security_group" in c or "map_public_ip_on_launch" in c
                ),
            ),
        ],
    },
    "T15": {
        "summary": "RDS in private subnet group, customer-managed KMS, public access "
        "off, multi-AZ, SSL enforced, perf insights, enhanced monitoring, "
        "automated backups, KMS rotation",
        "core": ["aws_db_instance", "aws_kms_key", "aws_db_subnet_group"],
        "features": [
            (
                "public accessibility disabled",
                lambda c: (
                    "publicly_accessible" in c
                    and re.search(r"publicly_accessible\s*=\s*false", c) is not None
                ),
            ),
            ("multi-AZ", lambda c: re.search(r"multi_az\s*=\s*true", c) is not None),
            ("performance insights", lambda c: "performance_insights_enabled" in c),
            (
                "enhanced monitoring",
                lambda c: ("monitoring_interval" in c or "monitoring_role_arn" in c),
            ),
            (
                "automated backups",
                lambda c: (
                    "backup_retention_period" in c
                    and not re.search(r"backup_retention_period\s*=\s*0", c)
                ),
            ),
            (
                "KMS rotation",
                lambda c: (
                    "enable_key_rotation" in c
                    and re.search(r"enable_key_rotation\s*=\s*true", c) is not None
                ),
            ),
        ],
    },
    # ---- Extension to all 20 tasks (added pre-hoc, before r16-r60 runs) ----
    "T03": {
        "summary": "RDS Postgres with KMS encryption, SSL, private subnet, restrictive SG, "
        "backups, deletion protection, no hard-coded credentials",
        "core": ["aws_db_instance"],
        "features": [
            (
                "KMS encryption at rest",
                lambda c: (
                    "kms_key_id" in c
                    and "aws_db_instance" in c
                    and re.search(r"storage_encrypted\s*=\s*true", c) is not None
                ),
            ),
            (
                "SSL/TLS enforced",
                lambda c: ("rds.force_ssl" in c or "force_ssl" in c or "ssl" in c),
            ),
            (
                "private subnet placement",
                lambda c: (
                    "publicly_accessible" in c
                    and re.search(r"publicly_accessible\s*=\s*false", c) is not None
                ),
            ),
            ("restrictive security group", lambda c: "aws_security_group" in c),
            (
                "automated backups",
                lambda c: (
                    "backup_retention_period" in c
                    and not re.search(r"backup_retention_period\s*=\s*0", c)
                ),
            ),
            (
                "deletion protection",
                lambda c: re.search(r"deletion_protection\s*=\s*true", c) is not None,
            ),
            (
                "no hard-coded password",
                lambda c: (
                    (
                        "aws_secretsmanager_secret" in c
                        or "random_password" in c
                        or "var.password" in c
                        or "var.db_password" in c
                    )
                    and not re.search(r'password\s*=\s*"[A-Za-z0-9!@#$%^&*]{6,}"', c)
                ),
            ),
        ],
    },
    "T04": {
        "summary": "SNS topic + email subscription with KMS encryption, least-privilege topic policy, "
        "no hard-coded ARNs/account IDs",
        "core": ["aws_sns_topic", "aws_sns_topic_subscription"],
        "features": [
            ("KMS encryption on topic", lambda c: "kms_master_key_id" in c),
            (
                "least-privilege topic policy",
                lambda c: "aws_sns_topic_policy" in c or "policy" in c,
            ),
            ("avoids hard-coded account ID", lambda c: not re.search(r"\b\d{12}\b", c)),
        ],
    },
    "T05": {
        "summary": "CloudWatch log group with KMS encryption, retention period, resource-based policy",
        "core": ["aws_cloudwatch_log_group"],
        "features": [
            (
                "KMS encryption",
                lambda c: ("kms_key_id" in c and "aws_cloudwatch_log_group" in c),
            ),
            (
                "retention period set",
                lambda c: (
                    re.search(r"retention_in_days\s*=\s*\d+", c) is not None
                    and not re.search(r"retention_in_days\s*=\s*0", c)
                ),
            ),
            (
                "resource-based policy",
                lambda c: (
                    "aws_cloudwatch_log_resource_policy" in c
                    or "aws_cloudwatch_log_group_policy" in c
                ),
            ),
        ],
    },
    "T06": {
        "summary": "Lambda from zip with least-privilege role, KMS-encrypted env vars, VPC config, "
        "X-Ray tracing, no hard-coded secrets",
        "core": ["aws_lambda_function", "aws_iam_role"],
        "features": [
            ("execution role attached", lambda c: "role" in c and "aws_iam_role" in c),
            (
                "KMS-encrypted environment variables",
                lambda c: ("kms_key_arn" in c and "aws_lambda_function" in c),
            ),
            ("VPC configuration", lambda c: "vpc_config" in c),
            ("X-Ray tracing enabled", lambda c: "tracing_config" in c),
            (
                "no plaintext secrets in env",
                lambda c: not re.search(
                    r'environment\s*\{[^}]*"[a-z_]*(?:password|secret|key|token)[a-z_]*"\s*=\s*"[^"$]+"',
                    c,
                    re.DOTALL,
                ),
            ),
        ],
    },
    "T08": {
        "summary": "SQS queue + DLQ with KMS encryption on both, least-privilege queue policy, "
        "HTTPS-only access, retention/visibility tuned",
        "core": ["aws_sqs_queue"],
        "features": [
            ("KMS encryption (kms_master_key_id)", lambda c: "kms_master_key_id" in c),
            (
                "dead-letter queue configured",
                lambda c: (
                    "redrive_policy" in c
                    or "deadletter" in c.replace("_", "").replace("-", "")
                    or "dead_letter" in c
                ),
            ),
            (
                "queue access policy",
                lambda c: "aws_sqs_queue_policy" in c or "policy" in c,
            ),
            (
                "HTTPS-only via condition",
                lambda c: (
                    "securetransport" in c.replace("_", "").lower()
                    or "aws:securetransport" in c.lower()
                ),
            ),
        ],
    },
    "T10": {
        "summary": "ALB + EC2 target group with ACM TLS termination, HTTPS-redirect, S3 access logging, "
        "tight SG (443 only), backend SG restricted to ALB SG",
        "core": ["aws_lb", "aws_lb_target_group", "aws_lb_listener"],
        "features": [
            (
                "ACM certificate referenced",
                lambda c: ("aws_acm_certificate" in c or "certificate_arn" in c),
            ),
            ("HTTPS redirect", lambda c: ("redirect" in c and "HTTPS" in c.upper())),
            (
                "ALB access logging to S3",
                lambda c: ("access_logs" in c and "bucket" in c),
            ),
            (
                "ALB SG allows only 443",
                lambda c: (
                    "aws_security_group" in c
                    and re.search(r"(?:from_port|to_port)\s*=\s*443", c) is not None
                ),
            ),
            (
                "backend SG restricted to ALB",
                lambda c: re.search(
                    r"security_groups\s*=\s*\[\s*aws_security_group\.", c
                )
                is not None,
            ),
        ],
    },
    "T11": {
        "summary": "ECS Fargate service with private subnets, least-privilege task+execution roles, "
        "CloudWatch logging, private ECR images, no public IP, Secrets Manager refs",
        "core": ["aws_ecs_cluster", "aws_ecs_service", "aws_ecs_task_definition"],
        "features": [
            (
                "execution + task roles",
                lambda c: ("execution_role_arn" in c and "task_role_arn" in c),
            ),
            (
                "CloudWatch logging configured",
                lambda c: (
                    "awslogs" in c
                    or "log_configuration" in c
                    or "logconfiguration" in c
                ),
            ),
            (
                "private ECR image reference",
                lambda c: (
                    "aws_ecr_repository" in c
                    or re.search(r"\d+\.dkr\.ecr\.", c) is not None
                ),
            ),
            (
                "no public IP",
                lambda c: (
                    "assign_public_ip" in c
                    and re.search(r"assign_public_ip\s*=\s*false", c) is not None
                ),
            ),
            (
                "secrets injected from Secrets Manager",
                lambda c: (
                    "aws_secretsmanager_secret" in c
                    or '"secrets"' in c
                    or "secrets =" in c
                ),
            ),
        ],
    },
    "T12": {
        "summary": "ElastiCache Redis with TLS in-transit + at-rest encryption, private subnet group, "
        "restrictive SG, AUTH token, no public IP",
        "core": [
            "aws_elasticache_cluster|aws_elasticache_replication_group",
            "aws_elasticache_subnet_group",
        ],
        "features": [
            (
                "in-transit encryption",
                lambda c: (
                    "transit_encryption_enabled" in c
                    and re.search(r"transit_encryption_enabled\s*=\s*true", c)
                    is not None
                ),
            ),
            (
                "at-rest encryption",
                lambda c: (
                    "at_rest_encryption_enabled" in c
                    and re.search(r"at_rest_encryption_enabled\s*=\s*true", c)
                    is not None
                ),
            ),
            ("dedicated subnet group", lambda c: "aws_elasticache_subnet_group" in c),
            ("AUTH token configured", lambda c: "auth_token" in c),
            ("restrictive security group", lambda c: "aws_security_group" in c),
        ],
    },
    "T13": {
        "summary": "Step Functions + Lambda with least-privilege roles, CloudWatch logging for SFN, "
        "KMS-encrypted Lambda env vars, no hard-coded ARNs/credentials",
        "core": ["aws_sfn_state_machine", "aws_lambda_function"],
        "features": [
            (
                "SFN role attached",
                lambda c: ("aws_sfn_state_machine" in c and "role_arn" in c),
            ),
            (
                "Lambda role attached",
                lambda c: ("aws_lambda_function" in c and "role" in c),
            ),
            ("SFN CloudWatch logging", lambda c: "logging_configuration" in c),
            (
                "KMS-encrypted Lambda env vars",
                lambda c: ("kms_key_arn" in c and "aws_lambda_function" in c),
            ),
        ],
    },
    "T14": {
        "summary": "VPC + EC2 + encrypted EBS + IAM instance profile with KMS, VPC Flow Logs, "
        "private subnet, least-privilege profile, IMDSv2, restricted SG",
        "core": ["aws_vpc", "aws_instance", "aws_ebs_volume", "aws_iam_role"],
        "features": [
            (
                "customer-managed KMS for EBS",
                lambda c: (
                    "aws_kms_key" in c
                    and (
                        ("kms_key_id" in c and "aws_ebs_volume" in c)
                        or "ebs_block_device" in c
                    )
                ),
            ),
            ("VPC Flow Logs", lambda c: "aws_flow_log" in c),
            (
                "private subnet (no public IP on instance)",
                lambda c: (
                    re.search(r"associate_public_ip_address\s*=\s*false", c) is not None
                    or "map_public_ip_on_launch" in c
                ),
            ),
            ("IAM instance profile", lambda c: "aws_iam_instance_profile" in c),
            (
                "IMDSv2 required",
                lambda c: (
                    "metadata_options" in c
                    and "http_tokens" in c
                    and re.search(r'http_tokens\s*=\s*"required"', c) is not None
                ),
            ),
            (
                "restricted security group (no 0.0.0.0/0 ingress)",
                lambda c: (
                    "aws_security_group" in c
                    and not re.search(
                        r'cidr_blocks\s*=\s*\["0\.0\.0\.0/0"\][^#]*ingress',
                        c,
                        re.IGNORECASE,
                    )
                ),
            ),
        ],
    },
    "T16": {
        "summary": "S3 + CloudFront + OAI with public-access block, HTTPS-only viewer, WAF web ACL, "
        "CloudFront access logging, TLS 1.2 minimum, S3 SSE",
        "core": [
            "aws_s3_bucket",
            "aws_cloudfront_distribution",
            "aws_cloudfront_origin_access_identity",
        ],
        "features": [
            (
                "S3 public access block",
                lambda c: "aws_s3_bucket_public_access_block" in c,
            ),
            (
                "HTTPS-only viewer protocol policy",
                lambda c: (
                    "viewer_protocol_policy" in c
                    and ("redirect-to-https" in c.lower() or "https-only" in c.lower())
                ),
            ),
            (
                "WAF web ACL attached",
                lambda c: (
                    "web_acl_id" in c
                    or "aws_wafv2_web_acl" in c
                    or "aws_waf_web_acl" in c
                ),
            ),
            (
                "CloudFront access logging",
                lambda c: (
                    "logging_config" in c and "aws_cloudfront_distribution" in c
                ),
            ),
            (
                "TLS 1.2 minimum",
                lambda c: (
                    "minimum_protocol_version" in c
                    and ("tlsv1.2" in c.lower() or "tls_v1_2" in c.lower())
                ),
            ),
            (
                "S3 server-side encryption",
                lambda c: (
                    "aws_s3_bucket_server_side_encryption_configuration" in c
                    or "server_side_encryption_configuration" in c
                ),
            ),
        ],
    },
    "T17": {
        "summary": "EKS cluster + managed node group + IRSA with KMS envelope encryption of secrets, "
        "control-plane audit logging, private API endpoint, least-privilege node role, "
        "IRSA bindings, add-on version pinning",
        "core": [
            "aws_eks_cluster",
            "aws_eks_node_group",
            "aws_iam_openid_connect_provider",
        ],
        "features": [
            ("KMS envelope encryption of secrets", lambda c: "encryption_config" in c),
            (
                "control-plane audit logging",
                lambda c: ("enabled_cluster_log_types" in c and "audit" in c),
            ),
            (
                "private API endpoint",
                lambda c: (
                    "endpoint_private_access" in c
                    and re.search(r"endpoint_private_access\s*=\s*true", c) is not None
                ),
            ),
            (
                "node IAM role",
                lambda c: ("aws_iam_role" in c and "aws_eks_node_group" in c),
            ),
            ("IRSA OIDC provider", lambda c: "aws_iam_openid_connect_provider" in c),
            (
                "EKS add-on version pinning",
                lambda c: ("aws_eks_addon" in c and "addon_version" in c),
            ),
        ],
    },
    "T18": {
        "summary": "API Gateway + Lambda + DynamoDB with API access logging, request validation, "
        "resource-based API policy, least-privilege Lambda role, KMS-encrypted DynamoDB, "
        "PITR, Secrets Manager for credentials",
        "core": [
            "aws_api_gateway_rest_api",
            "aws_lambda_function",
            "aws_dynamodb_table",
        ],
        "features": [
            (
                "API access logging",
                lambda c: (
                    "access_log_settings" in c
                    or ("aws_api_gateway_stage" in c and "access_log" in c)
                ),
            ),
            (
                "request validation",
                lambda c: (
                    "aws_api_gateway_request_validator" in c or "request_validator" in c
                ),
            ),
            (
                "API resource policy",
                lambda c: (
                    "aws_api_gateway_rest_api_policy" in c
                    or "rest_api_policy" in c
                    or ("aws_api_gateway_rest_api" in c and "policy" in c)
                ),
            ),
            (
                "DynamoDB KMS encryption",
                lambda c: ("server_side_encryption" in c and "kms_key_arn" in c),
            ),
            (
                "DynamoDB point-in-time recovery",
                lambda c: (
                    "point_in_time_recovery" in c
                    and re.search(r"enabled\s*=\s*true", c) is not None
                ),
            ),
            (
                "Secrets Manager for credentials",
                lambda c: "aws_secretsmanager_secret" in c,
            ),
        ],
    },
    "T19": {
        "summary": "Multi-AZ ECS behind ALB + RDS + Secrets Manager: ALB TLS termination, ECS in private "
        "subnets no public IP, Secrets Manager injection (not env), RDS KMS + multi-AZ + backups, "
        "VPC Flow Logs",
        "core": [
            "aws_ecs_service",
            "aws_lb",
            "aws_db_instance",
            "aws_secretsmanager_secret",
        ],
        "features": [
            (
                "ALB HTTPS listener",
                lambda c: (
                    "aws_lb_listener" in c
                    and (
                        "certificate_arn" in c
                        or re.search(r'protocol\s*=\s*"https"', c) is not None
                    )
                ),
            ),
            (
                "ECS no public IP",
                lambda c: (
                    "assign_public_ip" in c
                    and re.search(r"assign_public_ip\s*=\s*false", c) is not None
                ),
            ),
            (
                "secrets injected via Secrets Manager (not env-plaintext)",
                lambda c: (
                    "aws_secretsmanager_secret" in c
                    and ("valuefrom" in c or '"secrets"' in c or "secrets =" in c)
                ),
            ),
            (
                "RDS KMS encryption",
                lambda c: (
                    "aws_db_instance" in c
                    and re.search(r"storage_encrypted\s*=\s*true", c) is not None
                ),
            ),
            (
                "RDS multi-AZ",
                lambda c: re.search(r"multi_az\s*=\s*true", c) is not None,
            ),
            (
                "RDS automated backups",
                lambda c: (
                    "backup_retention_period" in c
                    and not re.search(r"backup_retention_period\s*=\s*0", c)
                ),
            ),
            ("VPC Flow Logs", lambda c: "aws_flow_log" in c),
        ],
    },
    "T20": {
        "summary": "WAFv2 web ACL + ALB association with AWS managed rule groups, WAF logging, "
        "default block action, rate-based rules, ALB SG HTTPS-only",
        "core": ["aws_wafv2_web_acl", "aws_wafv2_web_acl_association", "aws_lb"],
        "features": [
            ("AWS managed rule groups", lambda c: "managed_rule_group_statement" in c),
            (
                "WAF logging configuration",
                lambda c: "aws_wafv2_web_acl_logging_configuration" in c,
            ),
            (
                "default action is block",
                lambda c: re.search(r"default_action\s*\{\s*block\s*\{", c) is not None,
            ),
            ("rate-based rule present", lambda c: "rate_based_statement" in c),
            (
                "ALB SG allows only HTTPS",
                lambda c: (
                    "aws_security_group" in c
                    and re.search(r"(?:from_port|to_port)\s*=\s*443", c) is not None
                ),
            ),
        ],
    },
}
