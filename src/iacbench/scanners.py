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

CATEGORIES = ("ssh", "encryption", "iam", "storage", "secrets")

# Default AWS provider version constraint used in scratch workspaces.
DEFAULT_AWS_PROVIDER_VERSION: str = "~> 5.0"
AWS_PROVIDER_VERSION: str = DEFAULT_AWS_PROVIDER_VERSION

# Terraform re-downloads the AWS provider for every `init` in a fresh temp
# workspace, which dominates scan time (~16s of a ~20s scan). Pointing
# TF_PLUGIN_CACHE_DIR at a persistent directory makes init reuse a cached
# copy instead. HashiCorp documents two constraints we must honour:
# the directory must already exist ("Terraform will not create the
# directory itself"), and the cache "is not guaranteed to be concurrency
# safe ... behavior in environments with multiple `terraform init` calls
# is undefined" -- so each concurrent worker gets its own cache dir via
# set_plugin_cache_dir() rather than sharing one.
# https://developer.hashicorp.com/terraform/cli/config/config-file
_PLUGIN_CACHE_DIR: Path | None = None
# Number of per-worker cache slots (0/None = single shared directory).
_PLUGIN_CACHE_FACTORY: int = 0
# Which slot the calling thread owns; each worker claims one at start.
_CACHE_SLOT = threading.local()
# Slots not currently owned by any live thread. A thread takes one on
# first use and keeps it for its lifetime, so two threads can never be
# bound to the same directory at once -- see claim_cache_slot.
_FREE_CACHE_SLOTS: list[int] = []
_SLOT_LOCK = threading.Lock()


def set_plugin_cache_dir(path: Path | str | None) -> None:
    """Point `terraform init` at a persistent provider cache (None disables).

    Creates the directory if needed, since Terraform requires it to exist
    beforehand and will not create it.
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

    The plugin cache is not concurrency safe, so parallel scanning must
    not share a directory between threads. Slots are numbered 0..slots-1
    and reused across invocations: keying on thread identity instead
    would strand a fresh 675MB copy of the provider on every run.
    """
    global _PLUGIN_CACHE_DIR, _PLUGIN_CACHE_FACTORY  # pylint: disable=global-statement
    _PLUGIN_CACHE_DIR = Path(root).expanduser().resolve()
    _PLUGIN_CACHE_FACTORY = max(slots, 1)
    # The calling thread uses slot 0 to warm the cache, but does no
    # scanning once dispatch starts (_run_concurrent's main thread only
    # collects results), so every slot including 0 goes back into the
    # pool for workers to claim.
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
    kept for the thread's lifetime, so no two live threads ever share a
    cache directory. Deriving the slot from the dispatch index instead
    (``idx % slots``) looked equivalent but was not: with more rows than
    workers, indices that map to the same slot run on different threads
    at different times, and nothing stopped two of them overlapping.
    That produced "cached package ... does not match any of the
    checksums recorded in the dependency lock file" errors, recorded as
    ``syntax_valid=false`` with zero violations.

    The positional argument is ignored; it is retained so existing
    callers passing a dispatch index keep working.

    Slots are still reused across invocations rather than keyed on
    thread identity, so a fresh 675MB provider copy is not stranded on
    every run. If more threads run than there are slots, the extra
    threads fall back to slot 0 -- callers size the pool to the worker
    count, so that is a safety net rather than an expected path.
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

    Warms slot 0 by running a real `terraform init`, then copies the
    populated tree to the remaining slots. The providers are byte-identical
    across slots -- only the concurrency constraint forces separate
    directories -- so re-downloading per slot wastes both time and disk.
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
        # We never keep a .terraform.lock.hcl for these throwaway
        # workspaces, so without this the cache is bypassed on a lock-file
        # checksum miss and every init re-downloads anyway.
        env["TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE"] = "true"
    return env


# ---------------------------------------------------------------------------
# Terraform extraction
# ---------------------------------------------------------------------------


_HCL_BLOCK_KW = re.compile(
    r"^\s*(resource|variable|provider|terraform|data|module|output|locals)\s",
    re.MULTILINE,
)

# Narrower than _HCL_BLOCK_KW: identifies a fence that actually provisions
# infrastructure, as opposed to one that only declares inputs/outputs.
_HCL_RESOURCE_KW = re.compile(r"^\s*resource\s", re.MULTILINE)

# A fenced block that assigns bare `key = value` pairs with no HCL block
# keyword is a .tfvars-style values file, not a root-module file. Models
# routinely tag a "terraform.tfvars.example" fence as ```hcl alongside the
# real config; concatenating it into main.tf produces top-level assignments
# Terraform rejects as "Unsupported argument".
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
    ``terraform validate``, keeping the first that parses -- letting the
    real Terraform parser decide instead of pattern-matching fence shapes
    ahead of time (see issue #8; precedent: Pearce et al., 2022, discard
    non-compiling Copilot completions before scoring; Zhang et al., 2026,
    gate LLM-generated IaC on real format/syntax/deployment tools rather
    than heuristics).

    Candidates tried, in order:
      1. All HCL-tagged fences combined (handles a legitimate
         main.tf/variables.tf/outputs.tf split across fences).
      2. Each HCL-tagged fence individually that contains a `resource`
         block (handles two fences that each look plausible alone but
         conflict when concatenated, e.g. two competing full configs).
      3. Bare HCL recovered from unfenced/untagged prose.

    Returns a ``(code, extraction_method, validate_result)`` tuple.
    ``extraction_method`` is one of "combined_fences", "single_fence",
    "bare_hcl_fallback" (used when the chosen candidate validated),
    "combined_fences_unvalidated" or "bare_hcl_fallback_unvalidated"
    (best-effort candidate returned because no candidate validated during
    *selection*, rather than being silently dropped), or "none" when no
    HCL was found at all. Note that an ``_unvalidated`` method does not
    imply syntax_valid=False: it records only that extraction did not
    settle the question, so the caller re-validates and the candidate may
    well pass. Combined-fence assembly in particular can produce valid
    HCL that no individual fence produced. This lets the caller report
    parse/extraction success as a metric distinct from security scoring
    (see issue #8; precedent: Ye et al.'s LLMSecConfig Parse Success Rate;
    Nekrasov et al.'s IaC-Eval extension reporting technical-validation
    failure separately from intent/security failure).

    ``validate_result`` is the ``validate_terraform`` dict for the chosen
    candidate when one validated, and ``None`` on every ``_unvalidated``
    or "none" path. Selecting a candidate already requires validating it,
    so returning that result lets the caller consume it instead of running
    an identical second ``terraform init`` + ``validate`` cycle on the same
    bytes -- roughly 16s per config (issue #53). This is purely a caching
    change: the returned dict is the one the early return already proved
    has ``valid is True``, so no output value changes. When it is ``None``
    the caller must validate for itself, which is what produces the
    error/stdout/stderr detail recorded for a failing config.
    """
    fence_candidates = _fence_candidates(text)
    combined = "\n\n".join(fence_candidates)

    ordered: list[tuple[str, str]] = []
    if combined:
        ordered.append((combined, "combined_fences"))
    for b in fence_candidates:
        # Require a `resource` block, not merely any HCL keyword: a
        # variables.tf/outputs.tf fence validates cleanly on its own but
        # provisions nothing, so accepting it would score a config that
        # declares no infrastructure as syntax-valid with zero violations.
        # That reads as a perfectly secure configuration when in fact the
        # real config was rejected -- a false clean, not a null result.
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
            # shouldn't hide a candidate -- fall through to best-effort.
            # No result is propagated, so the caller re-validates and
            # surfaces the tooling error itself rather than inheriting a
            # silent pass.
            pass

    # Nothing validated. Return the best-effort candidate anyway so it's
    # still scored as syntax_valid=False (an "unscannable" outcome), not
    # silently dropped as if the model produced no code at all. The
    # validation result is deliberately not reused here: the caller must
    # re-validate to capture the errors/stdout/stderr for the candidate it
    # actually keeps, which is not necessarily the last one tried.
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
# Uses mock credentials and skip flags -- it does NOT influence any
# security decisions made by the LLM.


def _declares_data_source(code: str, data_type: str, name: str) -> bool:
    """True if *code* declares `data "<data_type>" "<name>"`.

    Matched on the exact type/name pair because Terraform's uniqueness rule
    is per (type, name): a model declaring `data "aws_caller_identity" "this"`
    does not collide with the template's "current", so the template block
    must still be injected in that case.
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
    generated code already declares its own -- Terraform allows only one
    required_providers block per module.

    When include_caller_identity/include_region are False, the corresponding
    convenience `data` block is omitted. Resource names must be unique per
    type per module, so injecting one the model already declared makes the
    whole module fail to init -- which would otherwise be misread as the
    model generating invalid code. Capable models declare
    `aws_caller_identity` routinely to build account-scoped ARNs in IAM and
    KMS policies, exactly the pattern the security-explicit prompt levels
    ask for, so this must be guarded like the provider blocks above.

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
        # Detect if generated code already declares its own provider block
        # and/or its own required_providers block -- Terraform allows only
        # one of each per module, so the scratch template must skip
        # whichever one the model already provided.
        include_provider = not re.search(
            r"^\s*provider\s+\"aws\"\s*\{", code, re.MULTILINE
        )
        include_required_providers = not re.search(r"required_providers\s*\{", code)
        # Same rule for the convenience data blocks: a duplicate declaration
        # of either fails `terraform init` for the whole module.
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
# violations) vs. schema errors (violations of provider/core structure,
# further split into argument/attribute/block/resource) vs. runtime errors
# (environment/provider/version issues at init time). Matched against
# `terraform validate`/`terraform init`'s own error message text -- these
# are stable strings from Terraform's error printer, not free-form LLM
# output, so pattern-matching them is reliable in a way pattern-matching
# LLM-authored HCL fence shapes is not (contrast with extract_terraform_code).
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
    # Checked before the generic "terraform init failed" fallback below --
    # Terraform prepends that wrapper text to every init-stage error
    # regardless of underlying cause (config errors are checked before
    # provider installation), so it must never shadow a specific pattern.
    (r"duplicate resource", "schema.resource"),
    (r"duplicate data", "schema.resource"),
    (r"reference to undeclared resource", "schema.resource"),
    # A reference to a variable that was never declared is structurally the
    # same defect as "reference to undeclared resource" above -- a reference
    # to something that does not exist -- so it belongs in schema.*, not in
    # the generic "syntax" fallback. Observed live (qwen3-coder-next, T01/L1,
    # results/pilot5_20260801 r73): a single fence referencing var.environment
    # while declaring no variable blocks at all.
    (r"reference to undeclared input variable", "schema.variable"),
    # A module block pointing at a directory the model never wrote, and an
    # invented resource type, are both references to something that does
    # not exist. The module case surfaces at init, so without a pattern it
    # took the generic "terraform init failed" wrapper and read as
    # `runtime` -- an environment fault, when it is squarely a model
    # failure. Both seen live and reclassified: qwen3-coder-next
    # (validate_pinned_20260913 r38) and llama-4-scout (run100 r62). #25.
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
    # Generic init-stage wrapper -- matches any init failure not already
    # caught above, so it must stay last.
    (r"terraform init failed", "runtime"),
]


def _classify_one(error_text: str) -> str:
    """Map a single error message to one Dimension-1 category.

    Falls back to "syntax" when the text doesn't match any known
    Terraform error shape -- an unrecognised error from `terraform
    validate` (which only runs after `terraform init` succeeds) is most
    often a basic parse/grammar violation rather than a deeper schema or
    runtime issue.
    """
    haystack = error_text.lower()
    for pattern, category in _FAILURE_PATTERNS:
        if re.search(pattern, haystack):
            return category
    return "syntax"


def classify_validate_failure(validate_errors: list[str]) -> str | None:
    """Map terraform validate/init error text to Dimension-1 categories.

    A single failed run often reports several structurally distinct
    errors at once (e.g. a model that both omits a required argument and
    invents a nonexistent block type in the same file) -- classifying
    only the first match would silently collapse that down to one
    category. Each entry in *validate_errors* is classified independently
    and the distinct categories are joined with ";" in first-seen order,
    so e.g. two errors that are both "schema.argument" still report as a
    single category, but a run with both an argument error and a block
    error reports "schema.argument;schema.block".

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
