"""Recording which code and which scanners produced a run.

Violation counts are a joint product of the generated code and the rule
sets that scored it. A scanner upgrade between two runs therefore moves
the numbers without anything about the models or the prompts having
changed, and the difference is indistinguishable after the fact from a
real effect -- the run directory holds findings, not the rules that
produced them.

The same applies to the code: results.csv records what was measured but
not the revision that measured it, so a later reader cannot tell whether
an analysis change landed before or after a given collection.

This module writes both into the run directory up front, so a run
documents its own toolchain rather than relying on a reader
reconstructing it from file timestamps.
"""

from __future__ import annotations

import json
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# Each scanner is asked for its version with the flag it actually
# supports; they do not agree on one. terraform needs -json to print a
# machine-readable version, and checkov is slow enough to start that it
# gets a longer deadline than the other two.
VERSION_COMMANDS: dict[str, tuple[list[str], int]] = {
    "terraform": (["terraform", "version", "-json"], 30),
    "tfsec": (["tfsec", "--version"], 30),
    "checkov": (["checkov", "--version"], 120),
}


def _run(cmd: list[str], timeout: int, *, accept_stderr: bool = True) -> str | None:
    """Return a command's output, or None if it did not succeed.

    A non-zero exit yields None. Without that check a failing command's
    error text is returned as though it were the answer, which for `git
    rev-parse` outside a repository means recording "fatal: not a git
    repository" as the commit hash.

    accept_stderr covers the version probes, where tfsec prints its
    version to stderr; it is off for git, whose stderr carries only
    diagnostics.
    """
    if shutil.which(cmd[0]) is None:
        return None
    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, check=False
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    out = proc.stdout
    if not out.strip() and accept_stderr:
        out = proc.stderr
    out = out.strip()
    return out or None


def tool_versions() -> dict[str, str | None]:
    """Version string for each scanner, or None where it is unavailable.

    terraform -json is parsed down to its version field so the record
    holds a bare version rather than an embedded JSON document; the other
    two print a single line already. A None means the tool could not be
    interrogated, which is recorded rather than omitted -- an absent key
    would read as "not checked" where the run may in fact have proceeded
    under --skip-preflight with the tool missing.
    """
    versions: dict[str, str | None] = {}
    for name, (cmd, timeout) in VERSION_COMMANDS.items():
        raw = _run(cmd, timeout)
        if raw and name == "terraform":
            try:
                raw = json.loads(raw).get("terraform_version") or raw
            except (json.JSONDecodeError, AttributeError):
                pass
        versions[name] = raw.splitlines()[0].strip() if raw else None
    return versions


def git_revision(repo_root: Path) -> dict[str, Any]:
    """The repo's HEAD commit and whether the tree was modified.

    `dirty` is the load-bearing field: a commit alone identifies the code
    only if the working tree matched it, and an uncommitted edit to
    analysis or scanning is exactly the case where a reader needs to know
    the commit is not the whole story.
    """
    rev = _run(
        ["git", "-C", str(repo_root), "rev-parse", "HEAD"], 30, accept_stderr=False
    )
    if rev is None:
        return {"commit": None, "dirty": None}
    # A clean tree prints nothing, so _run returns None for it. That is the
    # same value a failed command gives, hence the exit code is read
    # directly here rather than inferring cleanliness from empty output.
    try:
        proc = subprocess.run(
            ["git", "-C", str(repo_root), "status", "--porcelain"],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        dirty = bool(proc.stdout.strip()) if proc.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        dirty = None
    return {"commit": rev.strip(), "dirty": dirty}


def collect(repo_root: Path, *, provider: str, model: str) -> dict[str, Any]:
    """Assemble the provenance record for one run."""
    return {
        "collected_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "provider": provider,
        "model": model,
        "git": git_revision(repo_root),
        "tool_versions": tool_versions(),
    }


def write(
    output_dir: Path, record: dict[str, Any], *, filename: str = "provenance.json"
) -> Path:
    """Write a provenance file, keeping any record already in the directory.

    A 400-configuration matrix is collected as one invocation per model
    appending into a shared directory, so the file accumulates a list:
    each model's entry records the toolchain that served it, and a
    scanner upgraded midway through a collection stays visible instead of
    being overwritten by the last writer.

    A re-scan passes filename="rescan-provenance.json": it re-scores
    without generating, so its toolchain is recorded apart from the
    collection's rather than appearing as one more collection invocation.
    """
    path = output_dir / filename
    existing: list[dict[str, Any]] = []
    if path.exists():
        try:
            loaded = json.loads(path.read_text())
            existing = loaded if isinstance(loaded, list) else [loaded]
        except (json.JSONDecodeError, OSError):
            existing = []
    existing.append(record)
    path.write_text(json.dumps(existing, indent=2) + "\n")
    return path
