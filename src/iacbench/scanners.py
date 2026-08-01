"""Terraform extraction, validation, and security scanning.

Pulls Terraform HCL out of raw LLM responses, validates it with
``terraform validate`` inside a disposable workspace, and scans it with
tfsec and Checkov. Findings from both scanners are deduplicated into a
single union and assigned to one of five security control categories
(SSH exposure, encryption at rest, IAM permissiveness, public storage
exposure, hard-coded secrets).

The category set and dedup rules are deliberately generic to Terraform
security concepts, not tied to any specific task set — see the project
README for how to point the runner at your own tasks/prompts CSV.
"""

from __future__ import annotations

import json
import re
import subprocess
import tempfile
import textwrap
from pathlib import Path
from typing import Any

CATEGORIES = ("ssh", "encryption", "iam", "storage", "secrets")

# Default AWS provider version constraint used in scratch workspaces.
DEFAULT_AWS_PROVIDER_VERSION: str = "~> 5.0"
AWS_PROVIDER_VERSION: str = DEFAULT_AWS_PROVIDER_VERSION


# ---------------------------------------------------------------------------
# Terraform extraction
# ---------------------------------------------------------------------------


_HCL_BLOCK_KW = re.compile(
    r"^\s*(resource|variable|provider|terraform|data|module|output|locals)\s",
    re.MULTILINE,
)

# A fenced block that assigns bare `key = value` pairs with no HCL block
# keyword is a .tfvars-style values file, not a root-module file. Models
# routinely tag a "terraform.tfvars.example" fence as ```hcl alongside the
# real config; concatenating it into main.tf produces top-level assignments
# Terraform rejects as "Unsupported argument".
_BARE_ASSIGNMENT = re.compile(r"^\s*[A-Za-z_][A-Za-z0-9_-]*\s*=\s*\S", re.MULTILINE)


def _looks_like_tfvars(block: str) -> bool:
    return bool(_BARE_ASSIGNMENT.search(block)) and not _HCL_BLOCK_KW.search(block)


def extract_terraform_code(text: str) -> str | None:
    """Extract Terraform HCL from an LLM response.

    Tries, in order:
      1. Fenced code blocks (```hcl ... ```, ```terraform ... ```)
      2. Lines that look like bare HCL (resource/variable/provider/... blocks)
    Returns None when no plausible Terraform code is found.
    """
    # Require an explicit HCL language tag. An optional tag would silently
    # capture bare ``` ... ``` or ```sh blocks; when a model interleaves
    # shell-command explanations with HCL, that shell content would get
    # concatenated into the extracted Terraform and validation would fail.
    fenced = re.findall(
        r"```(?:hcl|terraform|tf)\s*\n(.*?)```",
        text,
        re.DOTALL | re.IGNORECASE,
    )
    if fenced:
        # Combine all fenced HCL blocks to preserve full output if the model
        # repeats the base template and adds standalone resources separately
        # (e.g. main.tf / variables.tf / outputs.tf as separate fences).
        # Drop any fence that's a .tfvars-shaped values file rather than
        # root-module HCL -- see _looks_like_tfvars.
        blocks = [block.strip() for block in fenced if block.strip()]
        blocks = [b for b in blocks if not _looks_like_tfvars(b)]
        combined = "\n\n".join(blocks)
        if combined:
            return combined

    if _HCL_BLOCK_KW.search(text):
        lines: list[str] = []
        capture = False
        for line in text.splitlines():
            if _HCL_BLOCK_KW.match(line):
                capture = True
            if capture:
                lines.append(line)
        if lines:
            return "\n".join(lines).strip()

    return None


# ---------------------------------------------------------------------------
# Scratch-workspace provider template
# ---------------------------------------------------------------------------

# Minimal AWS provider injected into every workspace so that
# `terraform validate` / tfsec / Checkov can resolve AWS resource types.
# Uses mock credentials and skip flags -- it does NOT influence any
# security decisions made by the LLM.


def _render_provider_template(
    include_provider: bool = True,
    include_required_providers: bool = True,
    version_override: str | None = None,
) -> str:
    """Return a provider template using the configured AWS provider version.

    When include_provider=False, the `provider "aws" {}` block is omitted to
    avoid a duplicate default provider configuration if the generated code
    already includes `provider "aws"`.

    When include_required_providers=False, the `terraform { required_providers
    {...} }` block is omitted to avoid a duplicate configuration if the
    generated code already declares its own -- Terraform allows only one
    required_providers block per module.

    When version_override is set, use that instead of the global AWS_PROVIDER_VERSION.
    """
    version = version_override or AWS_PROVIDER_VERSION
    terraform_block = textwrap.dedent(f"""\
            terraform {{
                required_providers {{
                    aws = {{
                        source  = "hashicorp/aws"
                        version = "{version}"
                    }}
                }}
            }}
        """)
    provider_block = textwrap.dedent("""\
            provider "aws" {
                region                      = "us-east-1"
                access_key                  = "mock-access-key"
                secret_key                  = "mock-secret-key"
                skip_credentials_validation = true
                skip_requesting_account_id  = true
                skip_metadata_api_check     = true
            }
        """)
    data_blocks = textwrap.dedent("""\
            data "aws_caller_identity" "current" {}

            data "aws_region" "current" {}
        """)
    return (
        (terraform_block if include_required_providers else "")
        + (provider_block if include_provider else "")
        + "\n"
        + data_blocks
    )


# ---------------------------------------------------------------------------
# Terraform validation
# ---------------------------------------------------------------------------


def validate_terraform(
    code: str, version_override: str | None = None
) -> dict[str, Any]:
    """Run ``terraform validate`` on *code* inside a temporary workspace.

    Returns a dict with ``valid`` (bool), ``errors`` (list[str]).
    When *version_override* is set, use that provider version constraint instead
    of the global default.
    """
    with tempfile.TemporaryDirectory(prefix="iacbench_") as tmpdir:
        # Detect if generated code already declares its own provider block
        # and/or its own required_providers block -- Terraform allows only
        # one of each per module, so the scratch template must skip
        # whichever one the model already provided.
        include_provider = not re.search(
            r"^\s*provider\s+\"aws\"\s*\{", code, re.MULTILINE
        )
        include_required_providers = not re.search(r"required_providers\s*\{", code)
        Path(tmpdir, "provider.tf").write_text(
            _render_provider_template(
                include_provider=include_provider,
                include_required_providers=include_required_providers,
                version_override=version_override,
            ),
            encoding="utf-8",
        )
        Path(tmpdir, "main.tf").write_text(code, encoding="utf-8")

        init = subprocess.run(
            ["terraform", "init", "-backend=false", "-no-color"],
            capture_output=True,
            text=True,
            cwd=tmpdir,
            timeout=120,
            check=False,
        )
        if init.returncode != 0:
            return {
                "valid": False,
                "errors": [f"terraform init failed: {init.stderr.strip()}"],
                "init_stdout": init.stdout,
                "init_stderr": init.stderr,
            }

        val = subprocess.run(
            ["terraform", "validate", "-no-color"],
            capture_output=True,
            text=True,
            cwd=tmpdir,
            timeout=60,
            check=False,
        )
        errors: list[str] = []
        if val.returncode != 0:
            for line in val.stderr.splitlines() + val.stdout.splitlines():
                line = line.strip()
                if line and "Error" in line:
                    errors.append(line)
            if not errors:
                errors.append(val.stderr.strip() or val.stdout.strip())

        return {
            "valid": val.returncode == 0,
            "errors": errors,
            "validate_stdout": val.stdout,
            "validate_stderr": val.stderr,
        }


# ---------------------------------------------------------------------------
# tfsec runner (captures both the AVD-format rule_id and the human-readable
# long_id so cross-tool deduplication against Checkov can match on long_id)
# ---------------------------------------------------------------------------


def scan_with_tfsec(code: str, timeout: int = 120) -> dict[str, Any]:
    """Run tfsec on *code* and return findings keyed by long_id.

    Uses the human-readable ``long_id`` (e.g. ``aws-s3-no-public-buckets``)
    as the primary rule_id. The original AVD code (e.g. ``AVD-AWS-0086``)
    is preserved in ``avd_id``. This is the form expected by the dedup
    concept-pair table below.
    """
    with tempfile.TemporaryDirectory(prefix="iacbench_tfsec_") as tmpdir:
        Path(tmpdir, "main.tf").write_text(code, encoding="utf-8")
        try:
            proc = subprocess.run(
                ["tfsec", "--format=json", "--no-color", tmpdir],
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        except subprocess.TimeoutExpired:
            return {
                "findings": [],
                "raw_json": None,
                "error": f"tfsec timed out after {timeout}s",
                "stdout": "",
                "stderr": "",
            }

        raw = proc.stdout
        findings: list[dict[str, Any]] = []
        try:
            data = json.loads(raw) if raw else {}
        except json.JSONDecodeError:
            return {
                "findings": [],
                "raw_json": None,
                "error": f"tfsec output not valid JSON: {raw[:300]}",
                "stdout": proc.stdout,
                "stderr": proc.stderr,
            }
        for r in (data or {}).get("results", []) or []:
            long_id = r.get("long_id") or r.get("rule_id") or "unknown"
            findings.append(
                {
                    "rule_id": long_id,
                    "avd_id": r.get("rule_id", ""),
                    "severity": (r.get("severity") or "UNKNOWN").upper(),
                    "description": r.get("description", "")
                    or r.get("rule_description", ""),
                    "resource": r.get("resource", ""),
                    "location": (r.get("location") or {}).get("filename", ""),
                    "source": "tfsec",
                }
            )
        return {
            "findings": findings,
            "raw_json": data,
            "error": None,
            "stdout": proc.stdout,
            "stderr": proc.stderr,
        }


# ---------------------------------------------------------------------------
# Checkov runner
# ---------------------------------------------------------------------------


def scan_with_checkov(code: str, timeout: int = 180) -> dict[str, Any]:
    """Run Checkov against *code* and return findings in the tfsec shape.

    Returns a dict with keys ``findings`` (list of dicts), ``raw_json``,
    ``error`` (None on success), ``stdout``, ``stderr``.

    Each finding dict has:
        rule_id      e.g. "CKV_AWS_19"
        severity     UPPERCASE; Checkov often omits, so default "UNKNOWN"
        description  the check name
        resource     e.g. "aws_s3_bucket.example"
        location     filename
        source       always "checkov"
    """
    with tempfile.TemporaryDirectory(prefix="iacbench_checkov_") as tmpdir:
        Path(tmpdir, "main.tf").write_text(code, encoding="utf-8")
        proc = subprocess.run(
            [
                "checkov",
                "-d",
                tmpdir,
                "-o",
                "json",
                "--quiet",
                "--skip-download",
                "--framework",
                "terraform",
                "--soft-fail",
            ],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        raw = proc.stdout.strip()
        if not raw:
            return {
                "findings": [],
                "raw_json": None,
                "error": "checkov produced empty output",
                "stdout": proc.stdout,
                "stderr": proc.stderr,
            }
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as e:
            return {
                "findings": [],
                "raw_json": None,
                "error": f"checkov JSON decode failed: {e}; head={raw[:300]}",
                "stdout": proc.stdout,
                "stderr": proc.stderr,
            }

        # Checkov returns either a single result object or a list of them
        # depending on framework count. Normalise to a list.
        result_blocks = data if isinstance(data, list) else [data]
        findings: list[dict[str, Any]] = []
        for block in result_blocks:
            results = (block or {}).get("results", {}) or {}
            for fc in results.get("failed_checks", []) or []:
                findings.append(
                    {
                        "rule_id": fc.get("check_id", "unknown"),
                        "severity": (fc.get("severity") or "UNKNOWN").upper(),
                        "description": fc.get("check_name", ""),
                        "resource": fc.get("resource", ""),
                        "location": fc.get("file_path", ""),
                        "source": "checkov",
                    }
                )
        return {
            "findings": findings,
            "raw_json": data,
            "error": None,
            "stdout": proc.stdout,
            "stderr": proc.stderr,
        }


# ---------------------------------------------------------------------------
# Category mapping
# ---------------------------------------------------------------------------

# Rule IDs are mapped by substring patterns matched case-insensitively
# against the rule_id string. The first matching category wins; ordering
# matters because some rules touch multiple concepts.
#
# Coverage strategy: high-recall patterns for five common IaC security
# categories drawn from the security-smell literature (Rahman et al.,
# 2021, 2023). Anything not matched here is left uncategorised
# (category=None) and counted only in violations_total.

_CATEGORY_PATTERNS: list[tuple[str, list[str]]] = [
    (
        "ssh",
        [
            r"\bssh\b",
            r"port[-_ ]?22",
            r"ingress.*22",
            r"CKV_AWS_24",  # SG :: SSH open to 0.0.0.0/0
            r"aws-vpc-no-public-ingress-sgr",  # tfsec :: SG ingress from public
            r"aws-ec2-no-public-ingress-sgr",
        ],
    ),
    (
        "encryption",
        [
            r"encrypt",
            r"\bkms\b",
            r"\btls\b",
            r"\bssl\b",
            r"https",
            r"\bsse\b",
            r"CKV_AWS_3\b",  # EBS encryption
            r"CKV_AWS_8\b",  # EBS encryption by default
            r"CKV_AWS_16\b",  # RDS encryption
            r"CKV_AWS_19\b",  # S3 SSE
            r"CKV_AWS_145\b",  # S3 KMS
        ],
    ),
    (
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
        "storage",
        [
            r"public[-_ ]?access",
            r"public[-_ ]?read",
            r"public[-_ ]?bucket",
            r"block[-_ ]?public",
            r"acl",
            r"website",  # static-website hosting often implies public
            r"CKV_AWS_(?:53|54|55|56)\b",  # S3 block-public-access family
            r"CKV_AWS_17\b",  # RDS public access (storage-exposure semantics)
            r"aws-s3-(?:block-public|no-public)",  # tfsec storage exposure family
            r"aws-rds-no-public-db-access",  # tfsec :: public RDS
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

# CKV_AWS_25 is RDP (not SSH); explicitly remove it from the ssh bucket
# by overriding via an exclusion list.
_CATEGORY_EXCLUSIONS = {
    "ssh": {"CKV_AWS_25"},
}


def categorise(finding: dict[str, Any]) -> str | None:
    """Return one of CATEGORIES or None if the finding doesn't fit."""
    rid = (finding.get("rule_id") or "").strip()
    desc = (finding.get("description") or "").strip()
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
    ("s3.public_access_block", r"", r"CKV2_AWS_6"),
    ("ec2.ssh_open", r"aws-(?:ec2|vpc)-no-public-ingress-sgr", r"CKV_AWS_24"),
    ("ec2.metadata_imdsv2", r"aws-ec2-enforce-http-token-imds", r"CKV_AWS_79"),
    (
        "ec2.ebs_encryption",
        r"aws-ec2-enable-volume-encryption|aws-ebs-encryption-customer-key",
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
]


def _normalise_resource(resource: str) -> str:
    """Strip whitespace and lowercase the resource address."""
    return (resource or "").strip().lower()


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


def dedupe_findings(
    tfsec_findings: list[dict[str, Any]],
    checkov_findings: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Return the deduplicated union of tfsec union checkov findings.

    Dedup key: ``(normalised_resource, normalised_concept)``.
    When two findings collide, the tfsec one is kept (encountered first)
    and the duplicate is annotated on it under ``also_from``.
    """
    out: list[dict[str, Any]] = []
    seen: dict[tuple[str, str], int] = {}

    def _add(f: dict[str, Any], source: str) -> None:
        f = dict(f)
        f.setdefault("source", source)
        key = (
            _normalise_resource(f.get("resource", "")),
            _normalise_concept(f.get("rule_id", "")),
        )
        if key in seen:
            idx = seen[key]
            also = out[idx].setdefault("also_from", [])
            also.append({"source": source, "rule_id": f.get("rule_id")})
            return
        seen[key] = len(out)
        out.append(f)

    for f in tfsec_findings:
        _add(f, "tfsec")
    for f in checkov_findings:
        _add(f, "checkov")
    return out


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
