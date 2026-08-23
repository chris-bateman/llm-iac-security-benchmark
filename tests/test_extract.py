"""Regression tests for extract_terraform_code.

Standalone runnable — no pytest dependency. Requires the `terraform`
binary on PATH, since extraction now validates candidates against
`terraform validate` rather than pattern-matching fence shapes (see
issue #8). Run with:

    .venv/bin/python test_extract.py

Exits 0 on success, 1 on any failure.

extract_terraform_code returns a (code, extraction_method,
validate_result) tuple, where validate_result is the terraform validate
dict for the chosen candidate when one validated and None otherwise
(issue #53 -- the pipeline consumes it instead of re-validating the same
bytes). Cases
1-8 are the original pattern-matching regression set (per plan §3, plus
two added after a live OpenRouter smoke test surfaced the .tfvars-fence
bug -- see README "Known limitations"), re-checked against the new
validate-and-pick extractor so behaviour is a superset, not a
regression:
    1. mixed shell + HCL fences -> only HCL returned
    2. HCL-only fence -> HCL returned (regression check)
    3. multiple HCL fences -> both concatenated (regression check)
    4. no fences, bare HCL prose -> fallback path returns the HCL
    5. no fences, no HCL keywords -> None, method "none"
    6. untagged fence only with HCL inside -> fallback recovers it via
       the raw-text HCL keyword scan (the bare fence is no longer
       captured by the fenced-block path)
    7. main config + trailing terraform.tfvars fence -> the .tfvars fence
       is dropped, only the root-module HCL is returned
    8. main.tf / variables.tf / outputs.tf split across three fences ->
       all three are combined (the legitimate multi-fence case case 3
       covers, re-tested with a realistic module split)

Case 9 is new (issue #8): two HCL-tagged fences that each look like a
plausible complete config alone but conflict when concatenated (same
resource declared twice, as opposed to a real main.tf/variables.tf
split). This is modelled on the failure mode issue #8 describes as the
first one observed (qwen3-coder-30b, pre-fix smoke test) -- the original
raw response wasn't captured, so this reproduces the *shape* of that
failure synthetically rather than replaying real captured text.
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
        result[0] is not None
        and 'resource "aws_s3_bucket" "x"' in result[0]
        and "mkdir" not in result[0]
        and "terraform init" not in result[0]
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
        result[0] is not None and 'resource "aws_s3_bucket" "x"' in result[0]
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
        result[0] is not None
        and 'provider "aws"' in result[0]
        and 'resource "aws_s3_bucket" "x"' in result[0]
        and result[1] == "combined_fences"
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
        result[0] is not None
        and 'resource "aws_s3_bucket" "x"' in result[0]
        and 'variable "region"' in result[0]
    ),
)

# Case 5: pure prose, no fences, no HCL keywords
case(
    "pure prose returns None",
    "I'm sorry, I cannot help with that request.",
    lambda result: result == (None, "none", None),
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
        result[0] is not None
        and 'resource "aws_s3_bucket" "x"' in result[0]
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

variable "bucket_name" {
  type = string
}
```

### Example `terraform.tfvars`
```hcl
bucket_name = "my-bucket-123"
aws_region  = "us-east-1"
```
""",
    lambda result: (
        result[0] is not None
        and 'resource "aws_s3_bucket" "x"' in result[0]
        and "my-bucket-123" not in result[0]
        and "aws_region  =" not in result[0]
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
        result[0] is not None
        and 'resource "aws_s3_bucket" "x"' in result[0]
        and 'variable "bucket_name"' in result[0]
        and 'output "bucket_arn"' in result[0]
        and result[1] == "combined_fences"
    ),
)

# Case 9 (issue #8): two HCL-tagged fences that each look like a complete
# root module alone, but declare the same resource twice -- concatenating
# them (the old behaviour) produces a duplicate-resource error. The
# validate-and-pick extractor should fall back to the single fence that
# validates alone rather than the combined (broken) candidate.
case(
    "conflicting complementary fences: falls back to the fence that validates alone",
    """Here's the bucket configuration:

```hcl
resource "aws_s3_bucket" "data" {
  bucket = "my-data-bucket"
}

resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id
  versioning_configuration {
    status = "Enabled"
  }
}
```

And here's the complete configuration again with encryption added:

```hcl
resource "aws_s3_bucket" "data" {
  bucket = "my-data-bucket"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data" {
  bucket = aws_s3_bucket.data.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}
```
""",
    lambda result: (
        result[0] is not None
        and result[1] == "single_fence"
        and 'resource "aws_s3_bucket" "data"' in result[0]
        and result[0].count('resource "aws_s3_bucket" "data"') == 1
    ),
)


# Case 10: the model declares `data "aws_caller_identity" "current"` itself
# (routine when building account-scoped ARNs for IAM/KMS policies, which is
# exactly what the security-explicit prompt levels ask for). The scratch
# workspace injects the same data source, and Terraform requires resource
# names to be unique per type per module, so init fails for the whole
# module. Observed live on 2026-08-01 (openai/gpt-5.3-codex, T01/L2): the
# combined candidate was rejected and the extractor fell back to a fence
# holding only variable blocks, so a complete 246-line config was scored as
# missing its core resource. The template must skip any data block the
# generated code already declares.
case(
    "model's own aws_caller_identity doesn't collide with the injected one",
    """```hcl
data "aws_caller_identity" "current" {}

resource "aws_kms_key" "assets" {
  description         = "KMS key for the assets bucket"
  enable_key_rotation = true
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
      Action    = "kms:*"
      Resource  = "*"
    }]
  })
}

resource "aws_s3_bucket" "assets" {
  bucket = "my-assets-bucket"
}
```

```hcl
variable "aws_region" {
  type    = string
  default = "us-east-1"
}
```
""",
    lambda result: (
        result[0] is not None
        and result[1] == "combined_fences"
        and 'resource "aws_s3_bucket" "assets"' in result[0]
        and 'resource "aws_kms_key" "assets"' in result[0]
    ),
)


# Case 11: the main config is genuinely broken (a real model error), and the
# only other fence holds variables alone. A variables-only fence validates
# cleanly by itself but provisions nothing, so accepting it as the extracted
# config yields syntax_valid=true with zero violations -- a config that
# declares no infrastructure scored as a perfectly secure one. Observed live
# (openai/gpt-5.3-codex, T15/L2, 2026-08-01). The run must instead be
# reported as unvalidated, preserving the real failure.
case(
    "variables-only fence is not accepted as a standalone config",
    """```hcl
resource "aws_db_instance" "main" {
  allocated_storage   = 20
  engine              = "postgres"
  totally_not_a_real_argument = true
}
```

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "db_password" {
  type      = string
  sensitive = true
}
```
""",
    lambda result: (
        result[0] is not None
        and result[1] == "combined_fences_unvalidated"
        and 'resource "aws_db_instance" "main"' in result[0]
        # An unvalidated path must carry no validation result, so the
        # pipeline re-validates and records the real failure detail
        # rather than inheriting a stale pass (issue #53).
        and result[2] is None
    ),
)


# Case 12 (issue #53): a candidate that validates must return the validation
# result it was selected with, so the pipeline can consume it instead of
# running an identical second terraform init + validate on the same bytes.
# The reused dict has to be a genuine passing result -- valid is True -- or
# the caching change would alter a recorded value.
case(
    "validated extraction returns its validation result for reuse",
    """```hcl
resource "aws_s3_bucket" "cache" {
  bucket = "my-cache-bucket"
}
```
""",
    lambda result: (
        result[0] is not None
        and result[1] == "combined_fences"
        and isinstance(result[2], dict)
        and result[2].get("valid") is True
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
