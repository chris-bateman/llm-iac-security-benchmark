"""Recording which code and which scanners produced a run.

Violation counts depend on the generated code and on the rule sets that
scored it. A scanner upgrade between two runs moves the numbers with no
change to models or prompts, and the run directory holds findings, not
the rules that produced them.

results.csv likewise does not record the code revision that measured it.

This module writes scanner versions and the git revision into the run
directory up front.
"""

from __future__ import annotations

import json
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# Version flag and timeout in seconds for each scanner. terraform needs
# -json for a machine-readable version, and checkov is slow to start.
VERSION_COMMANDS: dict[str, tuple[list[str], int]] = {
    "terraform": (["terraform", "version", "-json"], 30),
    "tfsec": (["tfsec", "--version"], 30),
    "checkov": (["checkov", "--version"], 120),
}


def _run(cmd: list[str], timeout: int, *, accept_stderr: bool = True) -> str | None:
    """Return a command's output, or None if it did not succeed.

    A non-zero exit yields None; otherwise `git rev-parse` outside a
    repository would record "fatal: not a git repository" as the commit.

    accept_stderr covers the version probes, where tfsec prints its
    version to stderr. It is off for git, whose stderr carries only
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

    terraform -json output is parsed down to its version field; the other
    two print a single line. A None means the tool could not be queried.
    It is recorded, since the run may have proceeded under
    --skip-preflight with the tool missing.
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

    A commit identifies the code only if the working tree matched it, so
    `dirty` records whether there were uncommitted edits.
    """
    rev = _run(
        ["git", "-C", str(repo_root), "rev-parse", "HEAD"], 30, accept_stderr=False
    )
    if rev is None:
        return {"commit": None, "dirty": None}
    # A clean tree prints nothing, so _run returns None for it, the same as
    # for a failed command. The exit code is read directly here.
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
    appending into a shared directory, so the file accumulates a list.
    Each model's entry records its toolchain, so a scanner upgraded
    midway through a collection stays visible.

    A re-scan passes filename="rescan-provenance.json" so its toolchain is
    kept apart from the collection's.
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
