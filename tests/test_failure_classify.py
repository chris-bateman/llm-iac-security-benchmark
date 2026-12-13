"""Tests for classify_validate_failure.

Runs on its own, without pytest:

    .venv/bin/python tests/test_failure_classify.py

Exits 0 on success, 1 on any failure. Cases 1-3, 7 and 9 use error text
captured from the 2026-08-01 OpenRouter smoke tests (llama-4-scout,
gpt-5.3-codex, qwen3-coder-next) run for issue #8; case 5 is Terraform
output reproduced locally; the rest are synthetic.
"""

from __future__ import annotations

import sys

from iacbench.scanners import classify_validate_failure

CASES: list[tuple[str, list[str], str | None]] = []


def case(name: str, errors: list[str], expected: str | None):
    CASES.append((name, errors, expected))


# Case 1: real capture, llama-4-scout. Duplicate `acl` argument inside one
# resource block, wrapped in Terraform's generic init-failure prefix. The
# wrapper text must not shadow the specific error.
case(
    "attribute redefined (real capture, wrapped in init-failed prefix)",
    [
        "terraform init failed: Error: Terraform encountered problems during "
        "initialisation, including problems\nwith the configuration, described "
        "below.\n\nThe Terraform configuration must be valid before "
        "initialization so that\nTerraform can determine which modules and "
        "providers need to be installed.\n\n\nError: Attribute redefined\n\n  "
        'on main.tf line 49, in resource "aws_s3_bucket" "log_bucket":\n  49:'
        '   acl = "private"\n\nThe argument "acl" was already set at '
        "main.tf:37,3-6. Each argument may be\nset only once."
    ],
    "schema.argument",
)

# Case 2: real capture, qwen3-coder-next. Duplicate data source.
case(
    "duplicate data source (real capture)",
    [
        "terraform init failed: Error: Terraform encountered problems during "
        "initialisation, including problems\nwith the configuration, described "
        "below.\n\nThe Terraform configuration must be valid before "
        "initialization so that\nTerraform can determine which modules and "
        "providers need to be installed.\n\n\nError: Duplicate data "
        '"aws_caller_identity" configuration\n\n  on provider.tf line 10:\n  '
        '10: data "aws_caller_identity" "current" {}\n\nA aws_caller_identity '
        'data resource named "current" was already declared at\n'
        "main.tf:194,1-37. Resource names must be unique per type in each "
        "module."
    ],
    "schema.resource",
)

# Case 3: real capture, qwen3-coder-next. Duplicate resource declaration.
case(
    "duplicate resource (real capture)",
    [
        "terraform init failed: Error: Terraform encountered problems during "
        "initialisation, including problems\nwith the configuration, described "
        "below.\n\nThe Terraform configuration must be valid before "
        "initialization so that\nTerraform can determine which modules and "
        "providers need to be installed.\n\n\nError: Duplicate resource "
        '"aws_s3_bucket_public_access_block" configuration\n\n  on main.tf '
        'line 137:\n 137: resource "aws_s3_bucket_public_access_block" '
        '"marketing_assets" {\n\nA aws_s3_bucket_public_access_block resource '
        'named "marketing_assets" was\nalready declared at main.tf:59,1-64. '
        "Resource names must be unique per type\nin each module."
    ],
    "schema.resource",
)

# Case 4: synthetic. Unsupported block type, no init wrapper (as returned
# by `terraform validate`).
case(
    "unsupported block type (validate-stage, no init wrapper)",
    ["Error: Unsupported block type"],
    "schema.block",
)

# Case 5: Terraform output reproduced locally (a resource referencing an
# unconfigured provider alias): the wording for a missing provider.
case(
    "missing required provider is a runtime fault",
    [
        "Error: Missing required provider\n\nThis configuration requires "
        "provider registry.terraform.io/hashicorp/aws, but\nthat provider "
        "isn't available. You may be able to install it automatically by\n"
        "running:\n  terraform init"
    ],
    "runtime",
)

# Case 6: empty errors list.
case("empty errors list returns None", [], None)

# Case 7 (real capture, qwen3-coder-next, T01/L3): a single failed run
# reporting 10 errors across several categories. The result lists each
# distinct category once, in first-seen order. "Invalid resource type"
# classifies as schema.resource: an invented resource type refers to a
# schema entry that does not exist.
case(
    "multi-category failure reports every distinct category, deduped, in first-seen order",
    [
        "Error: Reference to undeclared input variable",
        "Error: Missing required argument",
        "Error: Unsupported block type",
        "Error: Unsupported block type",
        "Error: Reference to undeclared input variable",
        "Error: Invalid resource type",
        "Error: Missing required argument",
        "Error: Missing required argument",
        "Error: Unsupported argument",
        "Error: Unsupported argument",
    ],
    "schema.variable;schema.argument;schema.block;schema.resource",
)

# Case 8: unrecognised error text falls back to "syntax".
case(
    "unrecognised error text falls back to syntax",
    ["Error: some completely novel Terraform error message"],
    "syntax",
)

# Case 9 (real capture, qwen3-coder-next, T01/L1, results/pilot5_20260801
# r73): a reference to an input variable the config never declares. It is
# schema.variable, as for an undeclared resource (cases 2/3).
case(
    "reference to undeclared input variable is schema.variable, not syntax",
    [
        "Error: Reference to undeclared input variable\n\n  on main.tf line "
        '22, in resource "aws_s3_bucket" "static_assets":\n  22:   bucket = '
        '"${var.environment}-static-assets"\n\nAn input variable with the '
        'name "environment" has not been declared.\nThis variable can be '
        'declared with a variable "environment" {} block.'
    ],
    "schema.variable",
)

CASES.append(
    (
        "hallucinated local module is a schema fault, not a runtime one",
        [
            "terraform init failed: Error: Unreadable module directory\n\n"
            "Unable to evaluate directory symlink: lstat modules: no such "
            "file or directory\n\nError: Unreadable module directory\n\n"
            'The directory  could not be read for module "s3_read_role" at '
            "main.tf:223"
        ],
        # Surfaces at init, so without a dedicated pattern it falls to the
        # generic "terraform init failed" wrapper and reads as an
        # environment fault, although the model referenced a directory it
        # never wrote.
        "schema.resource",
    )
)

CASES.append(
    (
        "invented resource type is a schema fault, not a grammar one",
        ["Error: Invalid resource type"],
        "schema.resource",
    )
)

CASES.append(
    (
        "an init-stage environment fault still reads as runtime",
        [
            "terraform init failed: could not install provider registry.terraform.io/hashicorp/aws"
        ],
        # The module patterns sit above the generic wrapper; this checks they
        # do not shadow runtime faults.
        "runtime",
    )
)


def main() -> int:
    failures = 0
    for name, errors, expected in CASES:
        result = classify_validate_failure(errors)
        ok = result == expected
        status = "PASS" if ok else "FAIL"
        print(f"[{status}] {name}")
        if not ok:
            failures += 1
            print(f"  expected: {expected!r}, got: {result!r}")
    print()
    print(f"{len(CASES) - failures}/{len(CASES)} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
