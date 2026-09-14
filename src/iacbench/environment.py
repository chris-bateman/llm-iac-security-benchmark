"""Telling an environment fault apart from an invalid configuration.

`terraform init` contacts registry.terraform.io to resolve a provider
constraint even when the provider is already in the plugin cache, so a
transient network fault fails init for code that is perfectly valid.
Both failures look identical to the caller: init returns non-zero.

That ambiguity is not neutral with respect to the independent variable.
An unreachable registry records syntax_valid=false with zero violations,
and zero violations reads as a *more secure* configuration rather than
as an error -- so a network blip during an unattended run manufactures
apparent security in whichever cells it happens to land on (issue #54).

This module owns the distinction: `environment_failure` classifies a
stderr blob after the fact, and `registry_reachable` probes the registry
up front so a run aborts before generating rather than discovering the
fault hundreds of configurations later.
"""

from __future__ import annotations

import os
import re
import urllib.request
from pathlib import Path

REGISTRY_PROBE_URL = "https://registry.terraform.io/.well-known/terraform.json"

# Matched against `terraform init` stderr. Every pattern here names a
# fault in the machine or the network, never in the generated HCL.
ENVIRONMENT_PATTERNS = (
    r"could not connect to registry\.terraform\.io",
    r"failed to request discovery\s+document",
    r"no such host",
    r"connection refused",
    r"network is unreachable",
    r"i/o timeout",
    r"TLS handshake timeout",
    r"timeout while waiting for plugin",
    r"502 Bad Gateway",
    r"503 Service Unavailable",
)


def environment_failure(stderr: str | None) -> str | None:
    """Return the matched environment-fault pattern, or None.

    Distinguishes "the machine could not reach the registry" from "the
    generated code is invalid". Both fail `terraform init` identically,
    but only the second is a result. Terraform hard-wraps its error text
    mid-sentence, so whitespace is normalised before matching and the
    discovery-document pattern spans a whitespace run.
    """
    if not stderr:
        return None
    haystack = " ".join(stderr.split())
    for pattern in ENVIRONMENT_PATTERNS:
        if re.search(pattern, haystack, re.IGNORECASE):
            return pattern
    return None


def registry_reachable(timeout: int = 15) -> str | None:
    """Return an error string if the Terraform registry is unreachable.

    Used as a preflight so a run aborts before generating, and as a
    re-check after an environment failure is seen mid-run.
    """
    try:
        with urllib.request.urlopen(  # nosec B310 - fixed https URL
            REGISTRY_PROBE_URL, timeout=timeout
        ) as response:
            if response.status != 200:
                return f"registry returned HTTP {response.status}"
            return None
    except Exception as exc:  # pylint: disable=broad-exception-caught
        return f"{type(exc).__name__}: {exc}"


def load_dotenv(path: Path | None = None) -> list[str]:
    """Load KEY=VALUE pairs from a .env file into os.environ.

    Nothing in the pipeline loaded .env, so OPENROUTER_API_KEY had to be
    exported by hand before every run. Forgetting meant the generation
    step failed for every row while the matrix still completed, writing
    syntax_valid=false with zero violations throughout -- the same
    bias shape as an unreachable registry (issue #54).

    Existing environment variables win, so an explicit export still
    overrides the file. Returns the names of the variables set.
    """
    target = path or Path.cwd() / ".env"
    if not target.is_file():
        return []
    loaded = []
    for line in target.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip()
        value = value.strip().strip("'\"")
        # A blank value would satisfy a presence check while still
        # failing every call, so treat it as absent.
        if key and value and key not in os.environ:
            os.environ[key] = value
            loaded.append(key)
    return loaded
