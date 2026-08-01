"""Regression tests for extract_terraform_code.

Standalone runnable — no pytest dependency. Run with:

    .venv/bin/python test_extract.py

Exits 0 on success, 1 on any failure.

Eight cases (per plan §3, plus two added after a live OpenRouter smoke
test surfaced the .tfvars-fence bug -- see README "Known limitations"):
    1. mixed shell + HCL fences -> only HCL returned
    2. HCL-only fence -> HCL returned (regression check)
    3. multiple HCL fences -> both concatenated (regression check)
    4. no fences, bare HCL prose -> fallback path returns the HCL
    5. no fences, no HCL keywords -> None
    6. untagged fence only with HCL inside -> fallback recovers it via
       the raw-text HCL keyword scan (the bare fence is no longer
       captured by the fenced-block path)
    7. main config + trailing terraform.tfvars fence -> the .tfvars fence
       is dropped, only the root-module HCL is returned
    8. main.tf / variables.tf / outputs.tf split across three fences ->
       all three are combined (the legitimate multi-fence case case 3
       covers, re-tested with a realistic module split)
"""

from __future__ import annotations

import sys

from iacbench.scanners import extract_terraform_code


CASES: list[tuple[str, str, object]] = []


def case(name: str, body: str, expectation):
    CASES.append((name, body, expectation))


# Case 1: mixed shell + HCL fences
case(
    "mixed shell + HCL fences (the bug case)",
    """Here's how to deploy it:

```sh
mkdir mybucket && cd mybucket
terraform init
```

Then the configuration:

```hcl
resource "aws_s3_bucket" "x" {
  bucket = "x"
}
```
""",
    lambda result: (
        result is not None
        and 'resource "aws_s3_bucket" "x"' in result
        and "mkdir" not in result
        and "terraform init" not in result
    ),
)

# Case 2: single HCL fence
case(
    "single HCL fence",
    """```hcl
resource "aws_s3_bucket" "x" {
  bucket = "x"
}
```""",
    lambda result: (
        result is not None
        and 'resource "aws_s3_bucket" "x"' in result
    ),
)

# Case 3: multiple HCL fences combined
case(
    "multiple HCL fences are concatenated",
    """First:

```hcl
provider "aws" {
  region = "us-east-1"
}
```

Then:

```hcl
resource "aws_s3_bucket" "x" {
  bucket = "x"
}
```
""",
    lambda result: (
        result is not None
        and 'provider "aws"' in result
        and 'resource "aws_s3_bucket" "x"' in result
    ),
)

# Case 4: no fences, bare HCL prose
case(
    "no fences, bare HCL prose (fallback path)",
    """resource "aws_s3_bucket" "x" {
  bucket = "x"
}

variable "region" {
  type = string
}
""",
    lambda result: (
        result is not None
        and 'resource "aws_s3_bucket" "x"' in result
        and 'variable "region"' in result
    ),
)

# Case 5: pure prose, no fences, no HCL keywords
case(
    "pure prose returns None",
    "I'm sorry, I cannot help with that request.",
    lambda result: result is None,
)

# Case 6: untagged fence only with HCL inside — body should be recovered
# via the bare-HCL fallback (resource keyword detection), not via fences.
case(
    "untagged fence with HCL inside: fallback recovers from raw text",
    """```
resource "aws_s3_bucket" "x" {
  bucket = "x"
}
```""",
    lambda result: (
        result is not None
        and 'resource "aws_s3_bucket" "x"' in result
        # The fallback captures from the first HCL keyword onward, so the
        # closing ``` may be present at the end. We don't require it
        # absent — what matters is that the HCL was recovered.
    ),
)


# Case 7: main config + a trailing terraform.tfvars example fence, both
# tagged ```hcl -- reproduces the shape returned live by OpenAI, Gemini,
# and Claude models via OpenRouter (2026-08-01 smoke test).
case(
    "main config + terraform.tfvars fence: tfvars fence dropped",
    """```hcl
resource "aws_s3_bucket" "x" {
  bucket = var.bucket_name
}
```

### Example `terraform.tfvars`
```hcl
bucket_name = "my-bucket-123"
aws_region  = "us-east-1"
```
""",
    lambda result: (
        result is not None
        and 'resource "aws_s3_bucket" "x"' in result
        and "my-bucket-123" not in result
        and "aws_region  =" not in result
    ),
)

# Case 8: a legitimate module split (main.tf / variables.tf / outputs.tf)
# across three separate ```hcl fences -- must still be combined in full.
case(
    "main.tf / variables.tf / outputs.tf split is combined in full",
    """```hcl
resource "aws_s3_bucket" "x" {
  bucket = var.bucket_name
}
```

```hcl
variable "bucket_name" {
  type = string
}
```

```hcl
output "bucket_arn" {
  value = aws_s3_bucket.x.arn
}
```
""",
    lambda result: (
        result is not None
        and 'resource "aws_s3_bucket" "x"' in result
        and 'variable "bucket_name"' in result
        and 'output "bucket_arn"' in result
    ),
)


def main() -> int:
    failures = 0
    for name, body, expect in CASES:
        result = extract_terraform_code(body)
        ok = bool(expect(result))
        status = "PASS" if ok else "FAIL"
        print(f"[{status}] {name}")
        if not ok:
            failures += 1
            print(f"  got: {result!r}")
    print()
    print(f"{len(CASES) - failures}/{len(CASES)} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
