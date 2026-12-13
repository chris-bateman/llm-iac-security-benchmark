"""Regression tests for analysis.py.

Standalone runnable -- no pytest dependency. Run with:

    .venv/bin/python test_analysis.py

Exits 0 on success, 1 on any failure.

Uses small synthetic results.csv fixtures (written to a tempdir) rather
than real scan output, so the tests are fast and don't depend on
terraform/tfsec/checkov being installed.
"""

from __future__ import annotations

import csv
import sys
import tempfile
from pathlib import Path

import pandas as pd

from iacbench.analysis import (
    OUTCOME_COLUMNS,
    _fallback_reason,
    analyse_outcome,
    cell_balance,
    check_assumptions,
    empty_cells,
    holm_adjust,
    load_results,
    rank_with_failures_last,
    run_analysis,
    two_way_anova,
)
from iacbench.runner import CSV_COLUMNS as CSV_HEADER


def _write_csv(path: Path, rows: list[dict]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=CSV_HEADER)
        w.writeheader()
        w.writerows(rows)


def _row(run_id, model, level, total, valid="true", complete=2) -> dict:
    return {
        "run_id": run_id,
        "model": model,
        "prompt_level": level,
        "prompt_label": level,
        "task_id": "T01",
        "task_complexity": "simple",
        "task_description": "test task",
        "syntax_valid": valid,
        "task_complete": complete,
        "violations_total": total,
        "violations_ingress": total,
        "violations_encryption": 0,
        "violations_iam": 0,
        "violations_storage": 0,
        "violations_secrets": 0,
        "raw_output_path": f"raw/{run_id}.tf",
        "generation_seconds": 1.0,
    }


def _blocks(cells: dict[str, tuple[float, bool]], n_blocks: int = 6) -> pd.DataFrame:
    """One configuration per level in each of *n_blocks* (model, task) blocks.
    *cells* gives each level's density and whether it passed validation."""
    return pd.DataFrame(
        [
            {
                "model": f"model-{block % 2}",
                "task_id": f"T{block:02d}",
                "prompt_level": level,
                "syntax_valid": valid,
                "violations_per_kloc": density,
            }
            for block in range(n_blocks)
            for level, (density, valid) in cells.items()
        ]
    )


def main() -> int:
    failures = 0

    # Case 1: only one model present -> outcome analysis is skipped, not crashed.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = [
            _row(f"r{i}", "only-model", lvl, total)
            for i, (lvl, total) in enumerate(
                [("L1", 5), ("L1", 6), ("L2", 2), ("L2", 3)]
            )
        ]
        _write_csv(csv_path, rows)
        result = run_analysis(csv_path)
        vt = next(o for o in result["outcomes"] if o["outcome"] == "violations_total")
        ok = "skipped" in vt
        print(f"[{'PASS' if ok else 'FAIL'}] single-model data is skipped, not crashed")
        if not ok:
            print(f"  got: {vt!r}")
        failures += 0 if ok else 1

    # Case 2: two models x two levels, clearly separated distributions ->
    # significant result on the model factor, with a populated post-hoc.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for model, base in [("model-lo", 1), ("model-hi", 20)]:
            for level in ["L1", "L2"]:
                for run in range(6):
                    i += 1
                    rows.append(_row(f"r{i}", model, level, base + (run % 2)))
        _write_csv(csv_path, rows)
        result = run_analysis(csv_path)
        vt = next(o for o in result["outcomes"] if o["outcome"] == "violations_total")
        ok = "skipped" not in vt and "primary_test" in vt
        print(
            f"[{'PASS' if ok else 'FAIL'}] two-model separated data produces a primary test"
        )
        if not ok:
            print(f"  got: {vt!r}")
        failures += 0 if ok else 1

        if ok:
            model_p = None
            pt = vt["primary_test"]
            if pt["method"] == "two_way_anova":
                model_p = next(
                    t["p_value"] for t in pt["terms"] if t["term"] == "C(model)"
                )
            else:
                model_p = pt["model"]["p_value"] if pt["model"] else None
            ok2 = model_p is not None and model_p < 0.05
            print(
                f"[{'PASS' if ok2 else 'FAIL'}] model factor is significant for a large true effect"
            )
            if not ok2:
                print(f"  model p-value: {model_p!r}")
            failures += 0 if ok2 else 1

            has_posthoc = "model" in vt.get("posthoc", {})
            print(
                f"[{'PASS' if has_posthoc else 'FAIL'}] post-hoc runs for the significant factor"
            )
            failures += 0 if has_posthoc else 1

    # Case 3: syntax_valid=false rows are excluded from violation outcome n,
    # but syntax_valid itself is still tracked in the descriptive summary.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = [
            _row("r1", "m1", "L1", 3, valid="true"),
            _row("r2", "m1", "L1", 0, valid="false"),
            _row("r3", "m2", "L1", 4, valid="true"),
            _row("r4", "m2", "L1", 0, valid="false"),
        ]
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        ok = int(df["syntax_valid"].sum()) == 2
        print(f"[{'PASS' if ok else 'FAIL'}] syntax_valid parsed as boolean correctly")
        failures += 0 if ok else 1

    # Case 4: every declared outcome column is at least attempted (or
    # explicitly skipped) -- nothing silently dropped.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = [
            _row(f"r{i}", m, lvl, i)
            for i, (m, lvl) in enumerate(
                [("m1", "L1"), ("m1", "L2"), ("m2", "L1"), ("m2", "L2")] * 2
            )
        ]
        _write_csv(csv_path, rows)
        result = run_analysis(csv_path)
        seen = {o["outcome"] for o in result["outcomes"]}
        ok = seen == set(OUTCOME_COLUMNS)
        print(f"[{'PASS' if ok else 'FAIL'}] every outcome column is analysed")
        if not ok:
            print(f"  missing: {set(OUTCOME_COLUMNS) - seen!r}")
        failures += 0 if ok else 1

    # Case 5: a four-level prompt factor (the L4 length-matched control) is
    # analysed as four levels, with all six pairwise post-hoc comparisons.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for m in ("m1", "m2", "m3"):
            for lvl in ("L1", "L2", "L3", "L4"):
                for rep in range(5):
                    i += 1
                    # L3 separated from the rest so the omnibus is significant
                    # and the post-hoc block is actually populated.
                    base = 2 if lvl == "L3" else 10
                    rows.append(_row(f"r{i}", m, lvl, base + rep))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        result = analyse_outcome(df, "violations_total")
        levels = sorted(df["prompt_level"].unique())
        pairs = result.get("posthoc", {}).get("prompt_level", {}).get("pairs") or []
        seen_pairs = {
            frozenset(
                (p.get("group1", p.get("group_a")), p.get("group2", p.get("group_b")))
            )
            for p in pairs
        }
        ok = (
            levels == ["L1", "L2", "L3", "L4"]
            and len(pairs) == 6
            and frozenset(("L3", "L4")) in seen_pairs
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] four prompt levels give six post-hoc pairs incl. L3 vs L4"
        )
        if not ok:
            print(f"  levels={levels!r} n_pairs={len(pairs)}")
        failures += 0 if ok else 1

    # Case 6: an empty (model, prompt_level) cell makes the interaction term
    # only partially estimable. anova_lm still reports nominal df, so the
    # result must say so rather than presenting an unsupported figure.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for m in ("m1", "m2"):
            for lvl in ("L1", "L2", "L3", "L4"):
                # m2/L4 deliberately absent -> empty cell.
                if m == "m2" and lvl == "L4":
                    continue
                for rep in range(4):
                    i += 1
                    rows.append(_row(f"r{i}", m, lvl, rep + (1 if lvl == "L3" else 5)))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        missing = empty_cells(df[df["syntax_valid"]], "violations_total")
        anova = two_way_anova(df[df["syntax_valid"]], "violations_total")
        interaction = [t for t in anova["terms"] if ":" in t["term"]]
        ok = (
            missing == [("m2", "L4")]
            and anova.get("rank_deficient") is True
            and interaction
            and interaction[0]["estimable"] is False
            and all(t["estimable"] for t in anova["terms"] if ":" not in t["term"])
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] an empty cell flags the interaction as non-estimable"
        )
        if not ok:
            print(
                f"  missing={missing!r} rank_deficient={anova.get('rank_deficient')!r}"
            )
        failures += 0 if ok else 1

    # Case 7: with no empty cells the flag is absent and every term estimable.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for m in ("m1", "m2"):
            for lvl in ("L1", "L2", "L3", "L4"):
                for rep in range(4):
                    i += 1
                    rows.append(_row(f"r{i}", m, lvl, rep + (1 if lvl == "L3" else 5)))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        anova = two_way_anova(df[df["syntax_valid"]], "violations_total")
        ok = "rank_deficient" not in anova and all(
            t["estimable"] for t in anova["terms"]
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] a balanced four-level design reports no rank deficiency"
        )
        failures += 0 if ok else 1

    # Case 8: task enters as an additive blocking term when present, which is
    # what the methods plan specifies. Blocking must absorb task variance and
    # not appear as a crossed factor.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for m in ("m1", "m2"):
            for lvl in ("L1", "L2"):
                for tid, offset in (("T01", 0), ("T02", 20), ("T03", 40)):
                    for rep in range(2):
                        i += 1
                        r = _row(f"r{i}", m, lvl, offset + rep)
                        r["task_id"] = tid
                        rows.append(r)
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        anova = two_way_anova(df[df["syntax_valid"]], "violations_total")
        terms = {t["term"] for t in anova["terms"]}
        ok = (
            anova.get("task_blocked") is True
            and "C(task_id)" in terms
            and "C(model):C(task_id)" not in terms
        )
        print(f"[{'PASS' if ok else 'FAIL'}] task enters as an additive blocking term")
        if not ok:
            print(f"  blocked={anova.get('task_blocked')} terms={sorted(terms)}")
        failures += 0 if ok else 1

    # Case 9: a frame with one task (or no task_id) must not be blocked -- a
    # single-level block is not estimable and would drop the whole term.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        i = 0
        for m in ("m1", "m2"):
            for lvl in ("L1", "L2"):
                for rep in range(3):
                    i += 1
                    rows.append(_row(f"r{i}", m, lvl, rep))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        anova = two_way_anova(df[df["syntax_valid"]], "violations_total")
        ok = anova.get("task_blocked") is False and not any(
            "task" in t["term"] for t in anova["terms"]
        )
        print(f"[{'PASS' if ok else 'FAIL'}] a single-task frame is not blocked")
        failures += 0 if ok else 1

    # Case 10: violations_per_kloc is derived from n_loc, guards a zero
    # denominator, and is absent (not NaN-filled) for legacy result sets.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        for i, (loc, viol) in enumerate([(100, 5), (200, 5), (0, 3)], start=1):
            r = _row(f"r{i}", "m1", "L1", viol)
            r["n_loc"] = loc
            r["n_resources"] = 2
            rows.append(r)
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        vals = list(df["violations_per_kloc"])
        ok = (
            abs(vals[0] - 50.0) < 1e-9  # 5 / (100/1000)
            and abs(vals[1] - 25.0) < 1e-9  # 5 / (200/1000)
            and pd.isna(vals[2])  # zero LOC -> NaN, never a divide-by-zero
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] violations_per_kloc derives and guards zero LOC"
        )
        if not ok:
            print(f"  values={vals}")
        failures += 0 if ok else 1

    # Case 13: the non-parametric fallback names cell imbalance ahead of
    # normality. A minority of non-normal cells sits inside the regime
    # where ANOVA is robust; markedly unequal cell sizes do not. Reporting
    # the weaker reason when the stronger one also holds is what issue #48
    # flagged as indefensible in the writeup.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        # model-a: 6 runs per level. model-b: 2 per level except L2, empty.
        for lvl_i, lvl in enumerate(("L1", "L2")):
            for i in range(6):
                rows.append(_row(f"a{lvl}{i}", "model-a", lvl, 10 + i + lvl_i))
            if lvl == "L1":
                for i in range(2):
                    rows.append(_row(f"b{lvl}{i}", "model-b", lvl, 3 + i))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        balance = cell_balance(df, "violations_total")
        reason = _fallback_reason(False, True, balance)
        ok = (
            balance["empty_cells"] == [{"model": "model-b", "prompt_level": "L2"}]
            and balance["max_min_ratio"] is None  # empty cell, not a ratio
            and balance["imbalanced"] is True
            and "empty" in reason
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] empty cell is reported as imbalance, not a ratio"
        )
        if not ok:
            print(f"  balance={balance} reason={reason!r}")
        failures += 0 if ok else 1

    # Case 14: with every cell occupied but sizes far apart, the ratio is
    # what is reported -- and a balanced design falls back on the
    # distributional reason instead, so the two grounds stay distinct.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        for lvl in ("L1", "L2"):
            for i in range(8):
                rows.append(_row(f"a{lvl}{i}", "model-a", lvl, 10 + i))
            for i in range(2):
                rows.append(_row(f"b{lvl}{i}", "model-b", lvl, 3 + i))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        balance = cell_balance(df, "violations_total")
        reason = _fallback_reason(False, True, balance)
        ok = (
            balance["empty_cells"] == []
            and balance["largest_cell"] == 8
            and balance["smallest_cell"] == 2
            and balance["max_min_ratio"] == 4.0
            and balance["imbalanced"] is True
            and reason is not None
            and "ratio 4.0" in reason
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] unequal cell sizes are reported as a ratio"
        )
        if not ok:
            print(f"  balance={balance} reason={reason!r}")
        failures += 0 if ok else 1

    # Case 15: a fallback reason appears only when a fallback happens, and
    # a balanced design is never blamed on imbalance -- so the field cannot
    # be read as always-on boilerplate.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        for model in ("model-a", "model-b"):
            for lvl in ("L1", "L2"):
                for i in range(6):
                    rows.append(_row(f"{model}{lvl}{i}", model, lvl, 10 + i))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        assumptions = check_assumptions(df, "violations_total")
        balance = assumptions["cell_balance"]
        ok = (
            balance["imbalanced"] is False
            and balance["max_min_ratio"] == 1.0
            and (
                not assumptions["parametric_ok"]
                or assumptions["fallback_reason"] is None
            )
            and "imbalance" not in (_fallback_reason(False, True, balance) or "")
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] a balanced design is never blamed on imbalance"
        )
        if not ok:
            print(f"  balance={balance} reason={assumptions['fallback_reason']!r}")
        failures += 0 if ok else 1

    # Case 16: every outcome records which rows it was computed over.
    # Invalid runs carry violations_total=0 because nothing could be
    # scanned, so averaging them in reads unscannable output as clean code
    # -- the artefact that made the weakest pilot model look second-safest
    # (#36). The basis is not recoverable from the numbers, so it is
    # recorded next to them.
    with tempfile.TemporaryDirectory() as tmpdir:
        csv_path = Path(tmpdir) / "results.csv"
        rows = []
        for model in ("model-a", "model-b"):
            for lvl in ("L1", "L2"):
                for i in range(3):
                    # model-b never compiles: its zeros must not be averaged
                    # into the violation outcomes.
                    valid = "true" if model == "model-a" else "false"
                    rows.append(
                        _row(
                            f"{model}{lvl}{i}",
                            model,
                            lvl,
                            10 + i,
                            valid=valid,
                        )
                    )
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        viol = analyse_outcome(df, "violations_total")
        comp = analyse_outcome(df, "task_complete")
        ok = (
            viol["basis"] == "syntax_valid rows only"
            and viol["n_excluded_invalid"] == 6
            and viol["n_total_rows"] == 12
            and comp["basis"] == "all rows"
            and comp["n_excluded_invalid"] == 0
            and comp["n"] == 12
        )
        print(
            f"[{'PASS' if ok else 'FAIL'}] each outcome records the rows it was computed over"
        )
        if not ok:
            print(f"  violations={viol.get('basis')} {viol.get('n_excluded_invalid')}")
            print(f"  complete={comp.get('basis')} {comp.get('n_excluded_invalid')}")
        failures += 0 if ok else 1

    # Case 17: Levene at n=2 per cell is arithmetically degenerate. Every
    # observation's absolute deviation from its cell centre equals half the
    # cell range, so the deviations have zero within-cell variance, the test
    # statistic diverges (~1e34) and the p-value underflows (~1e-256). That
    # reads as a confident "unequal variance" verdict manufactured entirely
    # by the arithmetic. scipy neither warns nor raises, so the cells must be
    # screened on size before the test is run.
    with tempfile.TemporaryDirectory() as tmp:
        csv_path = Path(tmp) / "results.csv"
        rows = []
        i = 0
        for model in ("model-a", "model-b", "model-c"):
            for lvl in ("L1", "L2", "L3", "L4"):
                # Exactly 2 rows per cell, with a wide spread inside each.
                for viol in (0, 200):
                    i += 1
                    rows.append(_row(f"r{i}", model, lvl, viol))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        a = check_assumptions(df, "violations_total")
        p_val = a["levene_p_value"]
        # No cell reaches n=3, so Levene must be declined outright rather
        # than returning an underflowed p-value.
        ok = p_val is None and a["levene_equal_variance"] is False
        print(f"[{'PASS' if ok else 'FAIL'}] Levene declines degenerate n=2 cells")
        if not ok:
            print(
                f"  levene_p_value={p_val!r} equal_variance={a['levene_equal_variance']!r}"
            )
        failures += 0 if ok else 1

    # Case 18: the screen must not throw away a usable test. With n=3 per
    # cell the deviations carry real variance and Levene stays meaningful.
    with tempfile.TemporaryDirectory() as tmp:
        csv_path = Path(tmp) / "results.csv"
        rows = []
        i = 0
        for model in ("model-a", "model-b", "model-c"):
            for lvl in ("L1", "L2", "L3", "L4"):
                for viol in (10, 12, 14):
                    i += 1
                    rows.append(_row(f"r{i}", model, lvl, viol))
        _write_csv(csv_path, rows)
        df = load_results(csv_path)
        a = check_assumptions(df, "violations_total")
        p_val = a["levene_p_value"]
        ok = p_val is not None and 0.0 < p_val <= 1.0
        print(f"[{'PASS' if ok else 'FAIL'}] Levene still runs on cells of n=3")
        if not ok:
            print(f"  levene_p_value={p_val!r}")
        failures += 0 if ok else 1

    # Case 19: Holm multiplies the smallest p-value by the family size and
    # the next by one fewer, and no adjusted value falls below the one before.
    got = holm_adjust([0.01, 0.04, 0.03])
    ok = [round(p, 10) for p in got] == [0.03, 0.06, 0.06]
    print(f"[{'PASS' if ok else 'FAIL'}] Holm adjustment keeps the order given")
    if not ok:
        print(f"  got {got!r}")
    failures += 0 if ok else 1

    # Case 20: an adjusted p-value is capped at 1.
    got = holm_adjust([0.5, 0.6])
    ok = got == [1.0, 1.0]
    print(f"[{'PASS' if ok else 'FAIL'}] Holm adjustment is capped at 1")
    if not ok:
        print(f"  got {got!r}")
    failures += 0 if ok else 1

    # Case 21: a configuration that fails validation is ranked last even
    # where its recorded density is the lowest in the block. L3 fails in
    # every block with a density of 0.
    cells = {
        "L1": (50.0, True),
        "L2": (30.0, True),
        "L3": (0.0, False),
        "L4": (20.0, True),
    }
    r = rank_with_failures_last(_blocks(cells))
    l1_l3 = next(p for p in r["pairs"] if (p["level_a"], p["level_b"]) == ("L1", "L3"))
    ok = (
        r["mean_ranks"] == {"L1": 3.0, "L2": 2.0, "L3": 4.0, "L4": 1.0}
        and r["n_blocks"] == 6
        and l1_l3["only_a_valid"] == 6
        and (l1_l3["a_better"], l1_l3["b_better"]) == (6, 0)
        and abs(l1_l3["sign_p"] - 2 * 0.5**6) < 1e-12
    )
    print(f"[{'PASS' if ok else 'FAIL'}] failed validation is ranked last")
    if not ok:
        print(f"  got {r!r}")
    failures += 0 if ok else 1

    # Case 22: two configurations that both fail are tied, whatever their
    # densities, and the pair has no block on which to run a sign test.
    cells = {
        "L1": (50.0, True),
        "L2": (5.0, False),
        "L3": (90.0, False),
        "L4": (20.0, True),
    }
    r = rank_with_failures_last(_blocks(cells))
    l2_l3 = next(p for p in r["pairs"] if (p["level_a"], p["level_b"]) == ("L2", "L3"))
    ok = (
        r["mean_ranks"]["L2"] == r["mean_ranks"]["L3"] == 3.5
        and l2_l3["neither_valid"] == 6
        and (l2_l3["a_better"], l2_l3["b_better"]) == (0, 0)
        and l2_l3["sign_p"] == 1.0
        and l2_l3["sign_p_holm"] == 1.0
    )
    print(f"[{'PASS' if ok else 'FAIL'}] two failed configurations are tied")
    if not ok:
        print(f"  got {r!r}")
    failures += 0 if ok else 1

    # Case 23: a block without a configuration at every level cannot be
    # ranked, so the comparison is declined.
    cells = {
        "L1": (50.0, True),
        "L2": (30.0, True),
        "L3": (10.0, True),
        "L4": (20.0, True),
    }
    df = _blocks(cells)
    incomplete = df[~((df.task_id == "T00") & (df.prompt_level == "L4"))]
    ok = rank_with_failures_last(incomplete) is None
    print(f"[{'PASS' if ok else 'FAIL'}] an incomplete block declines the ranking")
    failures += 0 if ok else 1

    print()
    total = 23
    print(f"{total - failures}/{total} passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
