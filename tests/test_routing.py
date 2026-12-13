#!/usr/bin/env python3
"""Routing must be pinned, and the pin must be recorded.

Unpinned, one slug can be served at differing quantisation -- fp8 on one
provider, bf16 on another -- which varies with neither the model nor the
prompt factor and so confounds the model effect. Pinning alone is not
enough: without recording what actually served each call, a pin that
silently stopped holding is indistinguishable from one that held.
"""

from __future__ import annotations

import sys

from iacbench.pipeline import build_csv_row
from iacbench.routing import OPENROUTER_PROVIDER_ORDER, openrouter_routing


def main() -> int:
    failures = 0
    total = 0

    # allow_fallbacks governs only backup providers; `order` is what
    # selects the primary. A policy without `order` leaves default load
    # balancing in charge, so every matrix model must name one.
    total += 1
    missing = [
        model
        for model in OPENROUTER_PROVIDER_ORDER
        if not openrouter_routing(model).get("order")
    ]
    ok = not missing
    print(f"[{'PASS' if ok else 'FAIL'}] every matrix model pins an explicit order")
    if not ok:
        print(f"  unpinned: {missing}")
    failures += 0 if ok else 1

    # A fallback would silently substitute a different endpoint, possibly
    # at another quantisation, which is the failure the pin exists to stop.
    total += 1
    allowing = [
        model
        for model in OPENROUTER_PROVIDER_ORDER
        if openrouter_routing(model).get("allow_fallbacks") is not False
    ]
    ok = not allowing
    print(f"[{'PASS' if ok else 'FAIL'}] no model allows silent fallback")
    if not ok:
        print(f"  allows fallback: {allowing}")
    failures += 0 if ok else 1

    # The two open-weight models are the ones whose endpoints differ in
    # numerical precision, so their pins must name the quantisation.
    total += 1
    quantised = ("meta-llama/llama-4-scout", "qwen/qwen3-coder-next")
    ok = all(
        "/" in openrouter_routing(model)["order"][0]
        for model in quantised
        if model in OPENROUTER_PROVIDER_ORDER
    )
    print(
        f"[{'PASS' if ok else 'FAIL'}] open-weight pins name a quantised endpoint tag"
    )
    failures += 0 if ok else 1

    # The pin is only auditable if what served the call reaches the row.
    total += 1
    scan = {
        "extraction_method": "fenced_hcl",
        "syntax_valid": True,
        "failure_category": None,
        "completeness": 3,
        "counts": {
            "total": 0,
            "ingress": 0,
            "encryption": 0,
            "iam": 0,
            "storage": 0,
            "secrets": 0,
        },
        "n_loc": 10,
        "n_resources": 1,
    }
    row = build_csv_row(
        "r01",
        "m",
        "L1",
        "Baseline",
        "T01",
        "simple",
        "d",
        scan,
        "raw/r01.tf",
        1.0,
        "DeepInfra",
    )
    ok = row.get("served_by") == "DeepInfra"
    print(f"[{'PASS' if ok else 'FAIL'}] the serving provider reaches the CSV row")
    if not ok:
        print(f"  got: {row.get('served_by')!r}")
    failures += 0 if ok else 1

    print()
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
