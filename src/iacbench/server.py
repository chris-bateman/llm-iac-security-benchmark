"""Serve a results directory tree of generated reports over plain HTTP.

Rebuilds index.html once at startup if the directory is writable (see
report.build_index), then serves the directory as static files — no
application server, no database, just Python's standard-library HTTP
server bound to one directory. Point a browser at http://<host>:<port>/
to browse every run that has a report.html.

If the results directory is mounted read-only (e.g. `docker run -v
results:/results:ro`), the index rebuild is skipped and whatever
index.html was baked in on the host (via `iacbench-report
--index-root`) is served as-is — run that on the host before mounting
read-only, or drop the `:ro` to let the container keep it fresh.

Usage:
    iacbench-serve --results results
    iacbench-serve --results results --port 9000
"""

from __future__ import annotations

import argparse
import functools
import http.server
import os
import sys
from pathlib import Path

from iacbench.report import build_index


def main() -> int:
    """Entry point for the `iacbench-serve` console script."""
    p = argparse.ArgumentParser(
        description="Serve a directory of iacbench reports over HTTP."
    )
    p.add_argument(
        "--results",
        type=Path,
        default=Path("results"),
        help="Root directory containing one subdirectory per run (default: results)",
    )
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8000)
    args = p.parse_args()

    if not args.results.exists():
        args.results.mkdir(parents=True)
        print(
            f"created {args.results} (no runs yet — see README for how to generate one)"
        )
    elif not args.results.is_dir():
        raise SystemExit(f"not a directory: {args.results}")

    if os.access(args.results, os.W_OK):
        index_path = build_index(args.results)
        print(f"wrote {index_path}")
    else:
        print(
            f"{args.results} is not writable — serving its existing index.html "
            "as-is (regenerate with 'iacbench-report --index-root' on the host "
            "if it's stale)"
        )

    handler = functools.partial(
        http.server.SimpleHTTPRequestHandler, directory=str(args.results)
    )
    httpd = http.server.ThreadingHTTPServer((args.host, args.port), handler)
    print(f"serving {args.results} at http://{args.host}:{args.port}/")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
