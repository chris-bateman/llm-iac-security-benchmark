"""Categorisation, cross-scanner deduplication and counting of findings.

Findings from tfsec and Checkov are deduplicated into a single union and
assigned to one of five security control categories (public network
ingress, encryption at rest or in transit, IAM permissiveness, public
storage exposure, secret handling).

The category set and dedup rules are deliberately generic to Terraform
security concepts, not tied to any specific task set. See the project
README for how to point the runner at your own tasks/prompts CSV.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from typing import Any

CATEGORIES = ("ingress", "encryption", "iam", "storage", "secrets")


# ---------------------------------------------------------------------------
# Category mapping
# ---------------------------------------------------------------------------

# Each category is a list of regexes searched case-insensitively in the
# haystack "<rule_id> <description>". Categories are tried in order and
# the first match wins, so ordering matters where a rule touches more
# than one concept (e.g. a Secrets Manager CMK rule is encryption, not
# secrets). Rule IDs are anchored with \b so that CKV_AWS_24 cannot match
# CKV_AWS_240.
#
# "ingress" and "storage" are explicit rule lists rather than keywords:
# keyword matching filed Firehose encryption (CKV_AWS_240) under SSH and
# WAF WebACL, API Gateway and NACL rules under storage ("acl", "public
# access"). The other three keep keyword recall, with the exclusions
# below for rules the keywords misfile.
#
# Coverage draws on the security-smell literature (Rahman et al., 2021,
# 2023). Anything not matched is left uncategorised (category=None) and
# counted only in violations_total.

_CATEGORY_PATTERNS: list[tuple[str, list[str]]] = [
    (
        # Public network ingress: security-group or NACL rules open to
        # 0.0.0.0/0 (or ::/0), on any port. Egress rules are not included.
        "ingress",
        [
            r"\baws-(?:ec2|vpc)-no-public-ingress-(?:sgr|acl)\b",
            # SG ingress from 0.0.0.0:0 to port 22 / 3389 / 80 / all
            r"\bCKV_AWS_(?:24|25|260|277)\b",
            # NACL ingress from 0.0.0.0:0 to port 21 / 20 / 3389 / 22
            r"\bCKV_AWS_(?:229|230|231|232)\b",
        ],
    ),
    (
        # Encryption at rest or in transit, including customer-managed keys.
        "encryption",
        [
            r"encrypt",
            r"\bkms\b",
            r"\btls\b",
            r"\bssl\b",
            r"https",
            r"\bsse\b",
            r"\bCKV_AWS_3\b",  # EBS encryption
            r"\bCKV_AWS_8\b",  # EBS encryption by default
            r"\bCKV_AWS_16\b",  # RDS encryption
            r"\bCKV_AWS_19\b",  # S3 SSE
            r"\bCKV_AWS_145\b",  # S3 KMS
            r"\bCKV_AWS_378\b",  # load balancer uses plain HTTP
            r"\baws-ssm-secret-use-customer-key\b",  # as CKV_AWS_149
        ],
    ),
    (
        # Secret handling: hard-coded credentials and secret-management
        # hygiene (e.g. rotation).
        "secrets",
        [
            r"secret",
            r"hardcoded",
            r"hard[-_ ]coded",
            r"plaintext[-_ ]?password",
            r"credential",
        ],
    ),
    (
        # Public exposure of data stores: S3 public access and ACLs, public
        # RDS.
        "storage",
        [
            r"\baws-s3-(?:block-public|ignore-public|no-public"
            r"|specify-public-access-block)",
            r"\baws-rds-no-public-db-access\b",
            r"\bCKV_AWS_(?:53|54|55|56)\b",  # S3 block-public-access family
            r"\bCKV_AWS_(?:20|57)\b",  # S3 ACL allows public READ / WRITE
            r"\bCKV_AWS_70\b",  # S3 policy allows any principal
            r"\bCKV_AWS_17\b",  # RDS publicly accessible
            r"\bCKV2_AWS_6\b",  # S3 bucket has no public access block
            r"\bCKV2_AWS_65\b",  # S3 ACLs not disabled
        ],
    ),
    (
        "iam",
        [
            r"\biam\b",
            r"policy",
            r"wildcard",
            r"\*",
            r"admin",
            r"privilege",
            r"role",
            r"assume[-_ ]role",
            r"aws-iam-",  # tfsec IAM family
        ],
    ),
]

# Rules a category's keywords would otherwise claim wrongly. An excluded
# rule falls through to the later categories.
_CATEGORY_EXCLUSIONS = {
    # "KMS key Policy is defined" is a key-policy (access) control, not
    # encryption; it falls through to iam via "policy".
    "encryption": {"CKV2_AWS_64"},
    # CloudFront response-headers policy: a browser security-headers
    # control, not IAM.
    "iam": {"CKV2_AWS_32"},
}


# Rule families whose category is fixed by the rule ID alone. tfsec's
# IAM rules quote the offending action in the description, and a KMS
# action ("kms:Decrypt") would otherwise match the encryption keywords,
# which are tried first.
_RULE_FAMILIES: tuple[tuple[str, str], ...] = (("aws-iam-", "iam"),)


def categorise(finding: dict[str, Any]) -> str | None:
    """Return one of CATEGORIES or None if the finding doesn't fit."""
    rid = (finding.get("rule_id") or "").strip()
    desc = (finding.get("description") or "").strip()
    for prefix, family_cat in _RULE_FAMILIES:
        if rid.startswith(prefix):
            return family_cat
    haystack = f"{rid} {desc}".lower()
    for cat, patterns in _CATEGORY_PATTERNS:
        if rid in _CATEGORY_EXCLUSIONS.get(cat, set()):
            continue
        for pat in patterns:
            if re.search(pat, haystack, re.IGNORECASE):
                return cat
    return None


# ---------------------------------------------------------------------------
# Deduplication
# ---------------------------------------------------------------------------

# Rule-concept normalisation: pairs of (tfsec_rule_id_or_prefix,
# checkov_rule_id) that refer to the same underlying security concept.
# When a tfsec and a checkov finding share a normalised resource address
# AND a normalised concept, they collapse to a single counted finding.
#
# Concepts intentionally err on the side of *not* merging: only pairs
# defensible on the rule docs go in here. Anything else falls back to
# the raw rule_id, so unrelated rules never merge.
# IMPORTANT: All patterns below are matched against the FULL rule_id
# using re.fullmatch. Use explicit alternation, not substrings, to avoid
# e.g. CKV_AWS_3 silently matching CKV_AWS_355.
_CONCEPT_PAIRS: list[tuple[str, str, str]] = [
    # (concept_name, tfsec_pattern, checkov_pattern)
    (
        "s3.encryption_at_rest",
        r"aws-s3-encryption-customer-key|aws-s3-enable-bucket-encryption",
        r"CKV_AWS_19|CKV_AWS_145",
    ),
    (
        "s3.block_public_access",
        r"aws-s3-block-public-(?:acls|policy)"
        r"|aws-s3-ignore-public-acls|aws-s3-no-public-buckets",
        r"CKV_AWS_53|CKV_AWS_54|CKV_AWS_55|CKV_AWS_56",
    ),
    ("s3.versioning", r"aws-s3-enable-versioning", r"CKV_AWS_21"),
    ("s3.access_logging", r"aws-s3-enable-bucket-logging", r"CKV_AWS_18"),
    (
        "s3.ssl_only",
        r"aws-s3-specify-secure-transport-policy",
        r"",
    ),  # checkov has no canonical SSL-only check; do not auto-merge
    (
        "s3.public_access_block",
        r"aws-s3-specify-public-access-block",
        r"CKV2_AWS_6",
    ),
    # One concept per SG / NACL: tfsec reports public ingress once per
    # resource, Checkov once per port, so all of them describe the same
    # open resource.
    (
        "ec2.sg_public_ingress",
        r"aws-(?:ec2|vpc)-no-public-ingress-sgr",
        r"CKV_AWS_24|CKV_AWS_25|CKV_AWS_260|CKV_AWS_277",
    ),
    (
        "ec2.nacl_public_ingress",
        r"aws-(?:ec2|vpc)-no-public-ingress-acl",
        r"CKV_AWS_229|CKV_AWS_230|CKV_AWS_231|CKV_AWS_232",
    ),
    ("ec2.metadata_imdsv2", r"aws-ec2-enforce-http-token-imds", r"CKV_AWS_79"),
    (
        "ec2.ebs_encryption",
        r"aws-ec2-enable-volume-encryption|aws-ebs-encryption-customer-key"
        r"|aws-ec2-enable-at-rest-encryption",
        r"CKV_AWS_3|CKV_AWS_8",
    ),
    (
        "iam.wildcard_actions",
        r"aws-iam-no-policy-wildcards",
        r"CKV_AWS_40|CKV_AWS_49|CKV_AWS_62|CKV_AWS_63",
    ),
    ("rds.encryption_at_rest", r"aws-rds-encrypt-instance-storage-data", r"CKV_AWS_16"),
    ("rds.public_access", r"aws-rds-no-public-db-access", r"CKV_AWS_17"),
    ("rds.backup_retention", r"aws-rds-specify-backup-retention", r"CKV_AWS_133"),
    # Added in Pass 5 (26 Sep 2026). The pairs above were written from the
    # rule docs and missed controls that both tools report. These were found
    # by listing every tfsec/Checkov rule pair that fired on the same
    # resource in the run of record, then keeping a pair only when each
    # tool's own description (Checkov 3.3.8 --list, tfsec v1.28.14 output)
    # names the same setting. Cross-checked against the tfsec-Checkov
    # mapping in Verdet et al. (2025); four pairs came from there
    # (nacl_all_ports, performance_insights_cmk, ecr.kms_cmk,
    # elb.tls_policy). Three of their pairings are deliberately not used:
    # aws-elb-http-not-used with CKV_AWS_131 (that check is header
    # dropping), the Secrets Manager CMK rule with CKV_AWS_337 (SSM
    # parameters) and the API Gateway method rule with CKV2_AWS_51 (stage
    # client certificates).
    ("logs.kms_cmk", r"aws-cloudwatch-log-group-customer-key", r"CKV_AWS_158"),
    ("sqs.encryption", r"aws-sqs-enable-queue-encryption", r"CKV_AWS_27"),
    ("sns.encryption", r"aws-sns-enable-topic-encryption", r"CKV_AWS_26"),
    ("secretsmanager.kms_cmk", r"aws-ssm-secret-use-customer-key", r"CKV_AWS_149"),
    ("ebs.kms_cmk", r"aws-ec2-volume-encryption-customer-key", r"CKV_AWS_189"),
    ("dynamodb.kms_cmk", r"aws-dynamodb-table-customer-key", r"CKV_AWS_119"),
    ("dynamodb.pitr", r"aws-dynamodb-enable-recovery", r"CKV_AWS_28"),
    ("ecr.kms_cmk", r"aws-ecr-repository-customer-key", r"CKV_AWS_136"),
    ("rds.iam_auth", r"aws-rds-enable-iam-auth", r"CKV_AWS_161"),
    ("rds.deletion_protection", r"aws-rds-enable-deletion-protection", r"CKV_AWS_293"),
    (
        "rds.performance_insights",
        r"aws-rds-enable-performance-insights",
        r"CKV_AWS_353",
    ),
    (
        "rds.performance_insights_cmk",
        r"aws-rds-enable-performance-insights-encryption",
        r"CKV_AWS_354",
    ),
    ("ec2.sg_public_egress", r"aws-ec2-no-public-egress-sgr", r"CKV_AWS_382"),
    (
        "ec2.sg_rule_description",
        r"aws-ec2-add-description-to-security-group-rule",
        r"CKV_AWS_23",
    ),
    ("ec2.nacl_all_ports", r"aws-ec2-no-excessive-port-access", r"CKV_AWS_352"),
    ("ec2.subnet_public_ip", r"aws-ec2-no-public-ip-subnet", r"CKV_AWS_130"),
    ("vpc.flow_logs", r"aws-ec2-require-vpc-flow-logs-for-all-vpcs", r"CKV2_AWS_11"),
    ("elb.https_listener", r"aws-elb-http-not-used", r"CKV_AWS_2"),
    ("elb.tls_policy", r"aws-elb-use-secure-tls-policy", r"CKV_AWS_103"),
    ("elb.drop_invalid_headers", r"aws-elb-drop-invalid-headers", r"CKV_AWS_131"),
    ("cloudfront.logging", r"aws-cloudfront-enable-logging", r"CKV_AWS_86"),
    ("cloudfront.tls_policy", r"aws-cloudfront-use-secure-tls-policy", r"CKV_AWS_174"),
    ("cloudfront.waf", r"aws-cloudfront-enable-waf", r"CKV_AWS_68"),
    ("apigw.method_auth", r"aws-api-gateway-no-public-access", r"CKV_AWS_59"),
    ("apigw.access_logging", r"aws-api-gateway-enable-access-logging", r"CKV_AWS_76"),
    ("apigw.tracing", r"aws-api-gateway-enable-tracing", r"CKV_AWS_73"),
    ("apigw.cache", r"aws-api-gateway-enable-cache", r"CKV_AWS_225"),
    ("lambda.tracing", r"aws-lambda-enable-tracing", r"CKV_AWS_50"),
    ("ecs.container_insights", r"aws-ecs-enable-container-insight", r"CKV_AWS_65"),
    ("eks.secrets_encryption", r"aws-eks-encrypt-secrets", r"CKV_AWS_58"),
    ("eks.public_endpoint", r"aws-eks-no-public-cluster-access", r"CKV_AWS_39"),
    ("eks.public_cidr", r"aws-eks-no-public-cluster-access-to-cidr", r"CKV_AWS_38"),
    (
        "eks.control_plane_logging",
        r"aws-eks-enable-control-plane-logging",
        r"CKV_AWS_37",
    ),
    # Found by the mapping audit in scripts/paper_checks.py (27 Sep 2026):
    # the two fired together on one repository only, the Pass 5 listing did
    # not surface them, and Verdet et al. (2025) do not list the tfsec rule.
    ("ecr.immutable_tags", r"aws-ecr-enforce-immutable-repository", r"CKV_AWS_51"),
]


_ADDRESS_RE = re.compile(r"(?:data\.)?([a-z0-9_]+\.[^.\[\]]+)(?:\[[^\]]*\])?(?:\..*)?")


def _normalise_resource(resource: str) -> str:
    """Reduce a finding's address to the ``TYPE.NAME`` of its block.

    The two tools write one block's address differently: tfsec prefixes
    data sources with ``data.``, adds a ``[i]`` count or for_each key per
    instance and sometimes appends the offending attribute
    (``aws_db_instance.db.deletion_protection``); Checkov writes the bare
    ``TYPE.NAME``. Findings are counted per block, so all of these reduce
    to ``TYPE.NAME``. A data source and a resource that share a type and
    name therefore collide, which is rare and errs towards fewer counts.

    Addresses inside a module are kept whole, so the same resource name in
    two modules stays distinct.
    """
    address = (resource or "").strip().lower()
    if address.startswith("module."):
        return address
    m = _ADDRESS_RE.fullmatch(address)
    return m.group(1) if m else address


def _normalise_concept(rule_id: str) -> str:
    """Map a tfsec or checkov rule ID to a stable concept string.

    Falls back to ``<source>:<rule_id>`` when no concept pair matches,
    so unrelated rules never collide.
    """
    rid = (rule_id or "").strip()
    if not rid:
        return "raw:"
    for concept, tfsec_pat, checkov_pat in _CONCEPT_PAIRS:
        if tfsec_pat and re.fullmatch(tfsec_pat, rid):
            return concept
        if checkov_pat and re.fullmatch(checkov_pat, rid):
            return concept
    return f"raw:{rid}"


_SSE_CONFIG_RE = re.compile(
    r'resource\s+"aws_s3_bucket_server_side_encryption_configuration"'
    r'\s+"([^"]+)"\s*\{'
)
_BUCKET_REF_RE = re.compile(r"\bbucket\s*=\s*aws_s3_bucket\.([\w-]+)")


def _block_body(code: str, start: int) -> str:
    """Return the text of the block whose opening brace ends at ``start``."""
    depth, i = 1, start
    while i < len(code) and depth:
        depth += {"{": 1, "}": -1}.get(code[i], 0)
        i += 1
    return code[start:i]


def resource_aliases(code: str) -> dict[str, str]:
    """Map resources that one tool reports in place of another to that one.

    tfsec reports the S3 customer-key rule on an
    ``aws_s3_bucket_server_side_encryption_configuration`` when the code
    has one; Checkov reports the same control (CKV_AWS_145) on the bucket
    it configures. Each configuration whose ``bucket`` argument references
    an ``aws_s3_bucket`` in the code is mapped to that bucket's address.

    A configuration that takes its bucket from a variable, or whose name
    is bound to different buckets in competing fences of one response,
    gets no alias, so its findings stay separate.
    """
    bound: dict[str, set[str | None]] = {}
    for m in _SSE_CONFIG_RE.finditer(code or ""):
        ref = _BUCKET_REF_RE.search(_block_body(code, m.end()))
        address = (
            "aws_s3_bucket_server_side_encryption_configuration." + m.group(1)
        ).lower()
        bucket = f"aws_s3_bucket.{ref.group(1)}".lower() if ref else None
        bound.setdefault(address, set()).add(bucket)
    return {
        address: next(iter(buckets))
        for address, buckets in bound.items()
        if len(buckets) == 1 and None not in buckets
    }


def dedupe_findings(
    tfsec_findings: list[dict[str, Any]],
    checkov_findings: list[dict[str, Any]],
    aliases: Mapping[str, str] | None = None,
) -> list[dict[str, Any]]:
    """Return the deduplicated union of tfsec union checkov findings.

    Dedup key: ``(normalised_resource, normalised_concept)``, where the
    resource is first mapped through ``aliases`` (see ``resource_aliases``).
    When two findings collide, the tfsec one is kept (encountered first)
    and the duplicate is annotated on it under ``also_from``.

    Each tool's findings are sorted first. Neither scanner emits them in a
    stable order (tfsec reports one finding per offending statement, and
    Checkov's graph checks vary run to run), so without the sort the
    representative kept for a collision -- and therefore its description
    and category -- could change between scans of identical code.
    """
    out: list[dict[str, Any]] = []
    seen: dict[tuple[str, str], int] = {}

    def _add(f: dict[str, Any], source: str) -> None:
        f = dict(f)
        f.setdefault("source", source)
        resource = _normalise_resource(f.get("resource", ""))
        key = (
            (aliases or {}).get(resource, resource),
            _normalise_concept(f.get("rule_id", "")),
        )
        if key in seen:
            idx = seen[key]
            also = out[idx].setdefault("also_from", [])
            also.append({"source": source, "rule_id": f.get("rule_id")})
            return
        seen[key] = len(out)
        out.append(f)

    for f in sorted(tfsec_findings, key=_emission_key):
        _add(f, "tfsec")
    for f in sorted(checkov_findings, key=_emission_key):
        _add(f, "checkov")
    return out


def _emission_key(f: dict[str, Any]) -> tuple[str, ...]:
    """Total order on a finding, independent of scanner emission order."""
    return tuple(
        str(f.get(k) or "") for k in ("rule_id", "resource", "location", "description")
    )


# ---------------------------------------------------------------------------
# Counting helpers
# ---------------------------------------------------------------------------


def count_by_category(findings: list[dict[str, Any]]) -> dict[str, int]:
    """Return a dict with all 5 categories and 'total'.

    Per-category counts sum to <= total (uncategorised findings count
    only in total).
    """
    counts: dict[str, int] = {c: 0 for c in CATEGORIES}
    for f in findings:
        cat = categorise(f)
        if cat:
            counts[cat] += 1
    counts["total"] = len(findings)
    return counts
