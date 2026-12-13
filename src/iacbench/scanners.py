"""Terraform extraction, validation, and security scanning.

Pulls Terraform HCL out of raw LLM responses, validates it with
``terraform validate`` inside a disposable workspace, and scans it with
tfsec and Checkov. The findings are deduplicated and categorised by
iacbench.findings.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
import textwrap
import shutil
import threading
from pathlib import Path
from typing import Any

from iacbench.environment import environment_failure

# Default AWS provider version constraint used in scratch workspaces.
DEFAULT_AWS_PROVIDER_VERSION: str = "~> 5.0"
AWS_PROVIDER_VERSION: str = DEFAULT_AWS_PROVIDER_VERSION

# Terraform re-downloads the AWS provider for every `init` in a fresh temp
# workspace, which dominates scan time (~16s of a ~20s scan). Pointing
# TF_PLUGIN_CACHE_DIR at a persistent directory makes init reuse a cached
# copy. The directory must already exist ("Terraform will not create the
# directory itself"), and the cache "is not guaranteed to be concurrency
# safe ... behavior in environments with multiple `terraform init` calls
# is undefined", so each concurrent worker gets its own cache dir via
# set_plugin_cache_slots().
# https://developer.hashicorp.com/terraform/cli/config/config-file
_PLUGIN_CACHE_DIR: Path | None = None
# Number of per-worker cache slots (0/None = single shared directory).
_PLUGIN_CACHE_FACTORY: int = 0
# Which slot the calling thread owns; each worker claims one at start.
_CACHE_SLOT = threading.local()
# Slots not currently owned by any live thread. A thread takes one on
# first use and keeps it for its lifetime; see claim_cache_slot.
_FREE_CACHE_SLOTS: list[int] = []
_SLOT_LOCK = threading.Lock()


def set_plugin_cache_dir(path: Path | str | None) -> None:
    """Point `terraform init` at a persistent provider cache (None disables).

    Creates the directory if needed; Terraform requires it to exist.
    """
    global _PLUGIN_CACHE_DIR, _PLUGIN_CACHE_FACTORY  # pylint: disable=global-statement
    _PLUGIN_CACHE_FACTORY = 0
    if path is None:
        _PLUGIN_CACHE_DIR = None
        return
    cache = Path(path).expanduser().resolve()
    cache.mkdir(parents=True, exist_ok=True)
    _PLUGIN_CACHE_DIR = cache


def set_plugin_cache_slots(root: Path | str, slots: int) -> None:
    """Use one cache directory per worker slot beneath *root*.

    The plugin cache is not concurrency safe, so threads do not share a
    directory. Slots are numbered 0..slots-1 and reused across
    invocations; keying on thread identity would strand a fresh 675MB
    copy of the provider on every run.
    """
    global _PLUGIN_CACHE_DIR, _PLUGIN_CACHE_FACTORY  # pylint: disable=global-statement
    _PLUGIN_CACHE_DIR = Path(root).expanduser().resolve()
    _PLUGIN_CACHE_FACTORY = max(slots, 1)
    # The calling thread uses slot 0 to warm the cache but does no scanning
    # once dispatch starts (_run_concurrent's main thread only collects
    # results), so every slot including 0 goes back into the pool.
    _CACHE_SLOT.index = 0
    with _SLOT_LOCK:
        _FREE_CACHE_SLOTS[:] = list(reversed(range(_PLUGIN_CACHE_FACTORY)))


def _worker_cache_dir(slot: int) -> Path:
    """Cache directory for *slot*, created if needed."""
    assert _PLUGIN_CACHE_DIR is not None
    cache = _PLUGIN_CACHE_DIR / f"worker{slot:02d}"
    cache.mkdir(parents=True, exist_ok=True)
    return cache


def claim_cache_slot(_hint: int = 0) -> None:
    """Bind the calling thread to a cache slot it alone owns.

    The slot is taken from a free pool on the thread's first call and
    kept for the thread's lifetime, so no two live threads share a cache
    directory. Deriving the slot from the dispatch index (``idx % slots``)
    fails when there are more rows than workers: indices that map to the
    same slot run on different threads at different times and can
    overlap. That produced "cached package ... does not match any of the
    checksums recorded in the dependency lock file" errors, recorded as
    ``syntax_valid=false`` with zero violations.

    The positional argument is ignored; existing callers pass a dispatch
    index.

    Slots are reused across invocations, so a fresh 675MB provider copy
    is not stranded on every run. If more threads run than there are
    slots, the extra threads use slot 0; callers size the pool to the
    worker count.
    """
    if not _PLUGIN_CACHE_FACTORY:
        return
    if getattr(_CACHE_SLOT, "index", None) is not None:
        return
    with _SLOT_LOCK:
        _CACHE_SLOT.index = _FREE_CACHE_SLOTS.pop() if _FREE_CACHE_SLOTS else 0


def _active_plugin_cache_dir() -> Path | None:
    """The cache directory for the calling thread, created if needed."""
    if _PLUGIN_CACHE_FACTORY:
        return _worker_cache_dir(getattr(_CACHE_SLOT, "index", 0))
    return _PLUGIN_CACHE_DIR


def warm_plugin_cache(count: int = 1) -> None:
    """Populate worker caches up front, downloading the provider only once.

    Warms slot 0 by running `terraform init`, then copies the populated
    tree to the remaining slots. The providers are byte-identical across
    slots, so the provider is downloaded once.
    """
    count = max(count, 1)
    if _PLUGIN_CACHE_FACTORY is None or count == 1:
        validate_terraform("")
        return

    first = _worker_cache_dir(0)
    _CACHE_SLOT.index = 0
    validate_terraform("")
    for slot in range(1, count):
        target = _worker_cache_dir(slot)
        for child in first.iterdir():
            dest = target / child.name
            if dest.exists():
                continue
            if child.is_dir():
                shutil.copytree(child, dest, symlinks=True)
            else:
                shutil.copy2(child, dest)


def _terraform_env() -> dict[str, str]:
    """Environment for terraform subprocesses, with the plugin cache set."""
    env = os.environ.copy()
    cache = _active_plugin_cache_dir()
    if cache is not None:
        env["TF_PLUGIN_CACHE_DIR"] = str(cache)
        # No .terraform.lock.hcl is kept for these throwaway workspaces;
        # without this the cache is bypassed on a lock-file checksum miss
        # and every init re-downloads.
        env["TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE"] = "true"
    return env


# ---------------------------------------------------------------------------
# Terraform extraction
# ---------------------------------------------------------------------------


_HCL_BLOCK_KW = re.compile(
    r"^\s*(resource|variable|provider|terraform|data|module|output|locals)\s",
    re.MULTILINE,
)

# Narrower than _HCL_BLOCK_KW: matches a fence that declares a resource,
# not one that only declares inputs/outputs.
_HCL_RESOURCE_KW = re.compile(r"^\s*resource\s", re.MULTILINE)

# A fenced block that assigns bare `key = value` pairs with no HCL block
# keyword is a .tfvars-style values file. Models often tag a
# "terraform.tfvars.example" fence as ```hcl next to the config;
# concatenated into main.tf it gives top-level assignments that Terraform
# rejects as "Unsupported argument".
_BARE_ASSIGNMENT = re.compile(r"^\s*[A-Za-z_][A-Za-z0-9_-]*\s*=\s*\S", re.MULTILINE)


def _looks_like_tfvars(block: str) -> bool:
    return bool(_BARE_ASSIGNMENT.search(block)) and not _HCL_BLOCK_KW.search(block)


def _bare_hcl_fallback(text: str) -> str | None:
    """Recover HCL from unfenced or untagged prose via keyword scanning."""
    if not _HCL_BLOCK_KW.search(text):
        return None
    lines: list[str] = []
    capture = False
    for line in text.splitlines():
        if _HCL_BLOCK_KW.match(line):
            capture = True
        if capture:
            lines.append(line)
    if not lines:
        return None
    result = "\n".join(lines).strip()
    return result or None


def _fence_candidates(text: str) -> list[str]:
    """Return de-tfvars'd, deduped HCL fence bodies, in appearance order."""
    fenced = re.findall(
        r"```(?:hcl|terraform|tf)\s*\n(.*?)```",
        text,
        re.DOTALL | re.IGNORECASE,
    )
    blocks = [block.strip() for block in fenced if block.strip()]
    blocks = [b for b in blocks if not _looks_like_tfvars(b)]
    seen: set[str] = set()
    out = []
    for b in blocks:
        if b not in seen:
            seen.add(b)
            out.append(b)
    return out


def extract_terraform_code(
    text: str,
) -> tuple[str | None, str, dict[str, Any] | None]:
    """Extract Terraform HCL from an LLM response.

    Builds a set of candidate root-module bodies and validates each with
    ``terraform validate``, keeping the first that parses (see issue #8;
    precedent: Pearce et al., 2022, discard non-compiling Copilot
    completions before scoring; Zhang et al., 2026, gate LLM-generated
    IaC on format, syntax and deployment tools).

    Candidates tried, in order:
      1. All HCL-tagged fences combined (handles a legitimate
         main.tf/variables.tf/outputs.tf split across fences).
      2. Each HCL-tagged fence individually that contains a `resource`
         block (handles two fences that each look plausible alone but
         conflict when concatenated, e.g. two competing full configs).
      3. Bare HCL recovered from unfenced/untagged prose.

    Returns a ``(code, extraction_method, validate_result)`` tuple.
    ``extraction_method`` is one of "combined_fences", "single_fence",
    "bare_hcl_fallback" (the chosen candidate validated),
    "combined_fences_unvalidated" or "bare_hcl_fallback_unvalidated"
    (best-effort candidate returned because no candidate validated during
    selection), or "none" when no HCL was found. An ``_unvalidated``
    method does not imply syntax_valid=False: the caller re-validates and
    the candidate may pass. Combined-fence assembly can produce valid HCL
    that no individual fence produced. This lets the caller report
    parse/extraction success as a metric distinct from security scoring
    (see issue #8; precedent: Ye et al.'s LLMSecConfig Parse Success Rate;
    Nekrasov et al.'s IaC-Eval extension reporting technical-validation
    failure separately from intent/security failure).

    ``validate_result`` is the ``validate_terraform`` dict for the chosen
    candidate when one validated, and ``None`` on every ``_unvalidated``
    or "none" path. The caller uses it to skip a second ``terraform init``
    + ``validate`` on the same bytes, about 16s per config (issue #53).
    When it is ``None`` the caller validates for itself, which records the
    error/stdout/stderr detail for a failing config.
    """
    fence_candidates = _fence_candidates(text)
    combined = "\n\n".join(fence_candidates)

    ordered: list[tuple[str, str]] = []
    if combined:
        ordered.append((combined, "combined_fences"))
    for b in fence_candidates:
        # Require a `resource` block: a variables.tf/outputs.tf fence
        # validates on its own but provisions nothing, and accepting it
        # would score a config with no infrastructure as syntax-valid with
        # zero violations, a false clean.
        if b != combined and _HCL_RESOURCE_KW.search(b):
            ordered.append((b, "single_fence"))
    bare = _bare_hcl_fallback(text)
    if bare:
        ordered.append((bare, "bare_hcl_fallback"))

    for candidate, method in ordered:
        try:
            result = validate_terraform(candidate)
            if result.get("valid"):
                return candidate, method, result
        except Exception:  # pylint: disable=broad-exception-caught
            # A validate-tooling failure (e.g. terraform binary missing)
            # does not hide a candidate. No result is propagated, so the
            # caller re-validates and surfaces the tooling error itself.
            pass

    # Nothing validated. Return the best-effort candidate so it is scored
    # as syntax_valid=False (an "unscannable" outcome) and not dropped as
    # if the model produced no code. The validation result is not reused:
    # the caller re-validates to capture the errors/stdout/stderr for the
    # candidate it keeps, which is not necessarily the last one tried.
    if combined:
        return combined, "combined_fences_unvalidated", None
    if bare:
        return bare, "bare_hcl_fallback_unvalidated", None
    return None, "none", None


# ---------------------------------------------------------------------------
# Scratch-workspace provider template
# ---------------------------------------------------------------------------

# Minimal AWS provider injected into every workspace so that
# `terraform validate` / tfsec / Checkov can resolve AWS resource types.
# Uses mock credentials and skip flags.


def _declares_data_source(code: str, data_type: str, name: str) -> bool:
    """True if *code* declares `data "<data_type>" "<name>"`.

    Matched on the type/name pair because Terraform's uniqueness rule is
    per (type, name): a model declaring `data "aws_caller_identity" "this"`
    does not collide with the template's "current", so the template block
    is still injected.
    """
    pattern = rf'^\s*data\s+"{re.escape(data_type)}"\s+"{re.escape(name)}"\s*\{{'
    return bool(re.search(pattern, code, re.MULTILINE))


def _render_provider_template(
    include_provider: bool = True,
    include_required_providers: bool = True,
    version_override: str | None = None,
    include_caller_identity: bool = True,
    include_region: bool = True,
) -> str:
    """Return a provider template using the configured AWS provider version.

    When include_provider=False, the `provider "aws" {}` block is omitted to
    avoid a duplicate default provider configuration if the generated code
    already includes `provider "aws"`.

    When include_required_providers=False, the `terraform { required_providers
    {...} }` block is omitted to avoid a duplicate configuration if the
    generated code already declares its own; Terraform allows only one
    required_providers block per module.

    When include_caller_identity/include_region are False, the corresponding
    convenience `data` block is omitted. Resource names must be unique per
    type per module, so injecting one the model already declared makes the
    whole module fail to init, which would be misread as invalid model
    output. Models declare `aws_caller_identity` routinely to build
    account-scoped ARNs in IAM and KMS policies, so it is guarded like the
    provider blocks above.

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
    blocks = [
        terraform_block if include_required_providers else "",
        provider_block if include_provider else "",
        "\n",
    ]
    if include_caller_identity:
        blocks.append('data "aws_caller_identity" "current" {}\n\n')
    if include_region:
        blocks.append('data "aws_region" "current" {}\n')
    return "".join(blocks)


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
        # Skip the template's provider and required_providers blocks when
        # the generated code declares its own; Terraform allows only one of
        # each per module.
        include_provider = not re.search(
            r"^\s*provider\s+\"aws\"\s*\{", code, re.MULTILINE
        )
        include_required_providers = not re.search(r"required_providers\s*\{", code)
        # Same for the convenience data blocks: a duplicate declaration of
        # either fails `terraform init` for the whole module.
        include_caller_identity = not _declares_data_source(
            code, "aws_caller_identity", "current"
        )
        include_region = not _declares_data_source(code, "aws_region", "current")
        Path(tmpdir, "provider.tf").write_text(
            _render_provider_template(
                include_provider=include_provider,
                include_required_providers=include_required_providers,
                version_override=version_override,
                include_caller_identity=include_caller_identity,
                include_region=include_region,
            ),
            encoding="utf-8",
        )
        Path(tmpdir, "main.tf").write_text(code, encoding="utf-8")

        init = subprocess.run(
            ["terraform", "init", "-backend=false", "-no-color", "-input=false"],
            capture_output=True,
            text=True,
            cwd=tmpdir,
            timeout=120,
            check=False,
            env=_terraform_env(),
        )
        if init.returncode != 0:
            return {
                "valid": False,
                "environment_error": environment_failure(init.stderr),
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
            env=_terraform_env(),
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
# Validation failure classification
# ---------------------------------------------------------------------------

# Dimension-1 categories from Nekrasov et al. (2025), "IaC Generation with
# LLMs: An Error Taxonomy...": syntax errors (basic language-rule
# violations), schema errors (violations of provider/core structure, split
# into argument/attribute/block/resource) and runtime errors
# (environment/provider/version issues at init time). Matched against the
# message text of `terraform validate` and `terraform init`, which comes
# from Terraform's error printer and is stable.
VALIDATE_FAILURE_CATEGORIES = (
    "schema.argument",
    "schema.attribute",
    "schema.block",
    "schema.resource",
    "schema.variable",
    "runtime",
    "syntax",
)

_FAILURE_PATTERNS: list[tuple[str, str]] = [
    # Checked before the generic "terraform init failed" fallback below:
    # Terraform prepends that wrapper text to every init-stage error whatever
    # the cause (config errors are checked before provider installation), so
    # it must not shadow a specific pattern.
    (r"duplicate resource", "schema.resource"),
    (r"duplicate data", "schema.resource"),
    (r"reference to undeclared resource", "schema.resource"),
    # A reference to a variable that was never declared is the same defect
    # as "reference to undeclared resource" above, so it belongs in
    # schema.*. Seen in qwen3-coder-next, T01/L1, results/pilot5_20260801
    # r73: a single fence referencing var.environment with no variable
    # blocks.
    (r"reference to undeclared input variable", "schema.variable"),
    # A module block pointing at a directory the model never wrote, and an
    # invented resource type, both reference something that does not exist.
    # The module case surfaces at init and would take the generic
    # "terraform init failed" wrapper, which classifies as `runtime` (an
    # environment fault). Seen in qwen3-coder-next (validate_pinned_20260913
    # r38) and llama-4-scout (run100 r62). See #25.
    (r"unreadable module directory", "schema.resource"),
    (r"unable to evaluate directory symlink", "schema.resource"),
    (r"invalid resource type", "schema.resource"),
    (r"unsupported argument", "schema.argument"),
    (r"missing required argument", "schema.argument"),
    (r"invalid (?:value|combination) for", "schema.argument"),
    (r"attribute redefined", "schema.argument"),
    (r"argument .* already set", "schema.argument"),
    (r"unsupported attribute", "schema.attribute"),
    (r"this object does not have an attribute", "schema.attribute"),
    (r"unsupported block type", "schema.block"),
    (r"missing required block", "schema.block"),
    (r"insufficient .* blocks", "schema.block"),
    (r"too many .* blocks", "schema.block"),
    (r"missing required provider", "runtime"),
    (r"provider .* isn't available", "runtime"),
    (r"could not (?:load plugin|find|install) provider", "runtime"),
    (r"unsupported terraform core version", "runtime"),
    # Generic init-stage wrapper: matches any init failure not caught
    # above, so it must stay last.
    (r"terraform init failed", "runtime"),
]


def _classify_one(error_text: str) -> str:
    """Map a single error message to one Dimension-1 category.

    Falls back to "syntax" when the text matches no known Terraform error
    shape. An unrecognised error from `terraform validate` (which runs
    only after `terraform init` succeeds) is most often a basic
    parse/grammar violation.
    """
    haystack = error_text.lower()
    for pattern, category in _FAILURE_PATTERNS:
        if re.search(pattern, haystack):
            return category
    return "syntax"


def classify_validate_failure(validate_errors: list[str]) -> str | None:
    """Map terraform validate/init error text to Dimension-1 categories.

    A failed run often reports several distinct errors at once (e.g. a
    missing required argument and an invented block type in the same
    file). Each entry in *validate_errors* is classified independently
    and the distinct categories are joined with ";" in first-seen order:
    two "schema.argument" errors give "schema.argument", an argument
    error and a block error give "schema.argument;schema.block".

    Returns None when *validate_errors* is empty (nothing to classify).
    """
    if not validate_errors:
        return None
    categories: list[str] = []
    for error_text in validate_errors:
        category = _classify_one(error_text)
        if category not in categories:
            categories.append(category)
    return ";".join(categories)


# ---------------------------------------------------------------------------
# tfsec runner (captures the AVD-format rule_id and the human-readable
# long_id; deduplication against Checkov matches on long_id)
# ---------------------------------------------------------------------------


def scan_with_tfsec(code: str, timeout: int = 120) -> dict[str, Any]:
    """Run tfsec on *code* and return findings keyed by long_id.

    Uses the human-readable ``long_id`` (e.g. ``aws-s3-no-public-buckets``)
    as the primary rule_id. The original AVD code (e.g. ``AVD-AWS-0086``)
    is kept in ``avd_id``. The dedup concept-pair table matches on the
    long_id.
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
