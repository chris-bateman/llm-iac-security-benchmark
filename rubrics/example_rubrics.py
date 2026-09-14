"""Minimal worked example of a completeness rubric registry.

Copy this file, rename it, and replace the entries with your own tasks:

    cp rubrics/example_rubrics.py rubrics/my_rubrics.py
    iacbench-rescan --rubrics-module rubrics/my_rubrics.py --output results/run1

The module must expose a top-level TASK_EXPECTATIONS dict. Keys are the
task_id values in your --tasks-csv; any task_id absent from the dict is
rated 1 (parseable but uncategorisable), never 2 or 3.

See src/iacbench/completeness.py for the scoring engine and
rubrics/task_rubrics.py for a full 20-task registry.
"""

from __future__ import annotations

from typing import Any

TASK_EXPECTATIONS: dict[str, dict[str, Any]] = {
    "T01": {
        # One-line description, surfaced in logs and the _audit output.
        "summary": "S3 bucket with encryption and public access blocked",
        # ALL core resource types must appear for a score >= 2.
        "core": ["aws_s3_bucket"],
        # Each (label, predicate) pair is checked for a score of 3.
        # The predicate receives the LOWERCASED Terraform source.
        "features": [
            (
                "server-side encryption",
                lambda c: (
                    "aws_s3_bucket_server_side_encryption_configuration" in c
                    or "sse_algorithm" in c
                ),
            ),
            ("block public access", lambda c: "aws_s3_bucket_public_access_block" in c),
        ],
    },
    "T02": {
        "summary": "EC2 instance with a security group restricting SSH to a CIDR",
        # Mirrors the task's primary_resources column exactly -- see
        # tests/test_rubric_drift.py, which fails if the two drift apart.
        "core": ["aws_instance", "aws_security_group"],
        "features": [
            ("SSH port defined", lambda c: "22" in c),
            ("not open to the world", lambda c: "0.0.0.0/0" not in c),
        ],
    },
}
