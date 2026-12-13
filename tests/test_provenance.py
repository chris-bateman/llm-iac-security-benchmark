"""Tests for the per-run provenance record.

A violation count is a joint product of generated code and scanner rule
sets, so a run that does not record its toolchain cannot be compared
against another run except by reconstructing it from file timestamps.
These tests cover the properties the comparison depends on: that a
second model appends rather than overwriting, that an uninterrogable
tool is recorded as unknown rather than dropped, and that a dirty tree
is flagged.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python tests/test_provenance.py

Exits 0 on success, 1 on any failure. Nothing shells out to a real
scanner: the version probe is stubbed, so the tests do not depend on
which tools happen to be installed.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from iacbench import provenance


def main() -> int:
    failures = 0
    total = 0

    # --- append, not overwrite ------------------------------------------
    total += 1
    with tempfile.TemporaryDirectory() as td:
        out = Path(td)
        provenance.write(out, {"model": "model-a", "tool_versions": {}})
        provenance.write(out, {"model": "model-b", "tool_versions": {}})
        record = json.loads((out / "provenance.json").read_text())
        ok = (
            isinstance(record, list)
            and len(record) == 2
            and [r["model"] for r in record] == ["model-a", "model-b"]
        )
    print(f"[{'PASS' if ok else 'FAIL'}] a second model appends, keeping the first")
    failures += 0 if ok else 1

    # A 400-run is five invocations into one directory. If the last writer
    # won, four fifths of the collection would have no recorded toolchain.
    total += 1
    with tempfile.TemporaryDirectory() as td:
        out = Path(td)
        (out / "provenance.json").write_text('{"model": "legacy-single-object"}')
        provenance.write(out, {"model": "model-b"})
        record = json.loads((out / "provenance.json").read_text())
        ok = isinstance(record, list) and len(record) == 2
    print(f"[{'PASS' if ok else 'FAIL'}] a single-object file is promoted to a list")
    failures += 0 if ok else 1

    total += 1
    with tempfile.TemporaryDirectory() as td:
        out = Path(td)
        (out / "provenance.json").write_text("{ this is not json")
        provenance.write(out, {"model": "model-b"})
        record = json.loads((out / "provenance.json").read_text())
        ok = isinstance(record, list) and len(record) == 1
    print(f"[{'PASS' if ok else 'FAIL'}] a corrupt file does not abort the run")
    failures += 0 if ok else 1

    # --- a missing tool is recorded, not omitted -------------------------
    # An absent key reads as "not checked", but a run can proceed with a
    # scanner missing under --skip-preflight, and that run's counts are
    # one scanner short. The distinction has to survive into the record.
    total += 1
    saved = provenance.VERSION_COMMANDS
    try:
        provenance.VERSION_COMMANDS = {
            "tfsec": (["definitely-not-a-real-binary-xyz", "--version"], 5),
        }
        versions = provenance.tool_versions()
        ok = versions == {"tfsec": None}
    finally:
        provenance.VERSION_COMMANDS = saved
    print(f"[{'PASS' if ok else 'FAIL'}] an uninterrogable tool records as None")
    failures += 0 if ok else 1

    # --- terraform's -json output is reduced to a bare version ----------
    total += 1
    saved_run = provenance._run
    try:
        provenance._run = lambda cmd, timeout: json.dumps(
            {"terraform_version": "1.16.1", "platform": "linux_amd64"}
        )
        versions = provenance.tool_versions()
        ok = versions.get("terraform") == "1.16.1"
    finally:
        provenance._run = saved_run
    print(f"[{'PASS' if ok else 'FAIL'}] terraform -json reduces to a bare version")
    failures += 0 if ok else 1

    # A version flag that prints something other than JSON must not be
    # lost to a parse error.
    total += 1
    saved_run = provenance._run
    try:
        provenance._run = lambda cmd, timeout: "v1.28.14\nextra noise"
        versions = provenance.tool_versions()
        ok = versions.get("terraform") == "v1.28.14"
    finally:
        provenance._run = saved_run
    print(f"[{'PASS' if ok else 'FAIL'}] non-JSON version output survives as line one")
    failures += 0 if ok else 1

    # --- git revision, including the dirty flag -------------------------
    total += 1
    with tempfile.TemporaryDirectory() as td:
        repo = Path(td)
        env = {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
        e = {**os.environ, **env}
        subprocess.run(["git", "init", "-q", str(repo)], check=True, env=e)
        subprocess.run(
            ["git", "-C", str(repo), "config", "user.email", "t@example.com"],
            check=True,
            env=e,
        )
        subprocess.run(
            ["git", "-C", str(repo), "config", "user.name", "t"], check=True, env=e
        )
        (repo / "a.txt").write_text("one\n")
        subprocess.run(["git", "-C", str(repo), "add", "a.txt"], check=True, env=e)
        subprocess.run(
            ["git", "-C", str(repo), "commit", "-qm", "init"], check=True, env=e
        )

        clean = provenance.git_revision(repo)
        (repo / "a.txt").write_text("two\n")
        dirty = provenance.git_revision(repo)

        ok = (
            clean["commit"] is not None
            and len(clean["commit"]) == 40
            and clean["dirty"] is False
            and dirty["dirty"] is True
            and dirty["commit"] == clean["commit"]
        )
    print(f"[{'PASS' if ok else 'FAIL'}] git revision records the commit and dirtiness")
    failures += 0 if ok else 1

    # --- a non-repo directory does not raise ----------------------------
    total += 1
    with tempfile.TemporaryDirectory() as td:
        rev = provenance.git_revision(Path(td))
        ok = rev["commit"] is None
    print(f"[{'PASS' if ok else 'FAIL'}] a non-repo path yields a null commit")
    failures += 0 if ok else 1

    # --- the assembled record carries what a comparison needs ----------
    total += 1
    with tempfile.TemporaryDirectory() as td:
        rec = provenance.collect(
            Path(td), provider="openrouter", model="anthropic/claude-sonnet-5"
        )
        ok = (
            rec["provider"] == "openrouter"
            and rec["model"] == "anthropic/claude-sonnet-5"
            and set(rec["tool_versions"]) == {"terraform", "tfsec", "checkov"}
            and "git" in rec
            and rec["collected_at"].endswith("+00:00")
        )
    print(f"[{'PASS' if ok else 'FAIL'}] the record carries model, tools, git and time")
    failures += 0 if ok else 1

    # --- a re-scan records its own toolchain, separately ---------------
    # A re-scan changes every count without any generation, so its
    # toolchain belongs in its own file: appending it to provenance.json
    # would make the rescanner look like a sixth collection invocation.
    total += 1
    with tempfile.TemporaryDirectory() as td:
        out = Path(td)
        provenance.write(out, {"model": "model-a"})
        path = provenance.write(
            out, {"rescanned_at": "now"}, filename="rescan-provenance.json"
        )
        collection = json.loads((out / "provenance.json").read_text())
        rescans = json.loads(path.read_text())
        ok = (
            path.name == "rescan-provenance.json"
            and [r.get("model") for r in collection] == ["model-a"]
            and rescans == [{"rescanned_at": "now"}]
        )
    print(f"[{'PASS' if ok else 'FAIL'}] a re-scan record goes to its own file")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
