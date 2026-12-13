# Data

`run400_20260919_163636-rescored2/` is the run the paper reports. It holds 400
configurations: 20 tasks at 4 prompt levels from each of 5 models, collected
through OpenRouter on 19 September 2026.

| Path | Contents |
|---|---|
| `results.csv` | One row per configuration: model, prompt level, task, validity, completeness score, violation counts by category, lines of code, resources declared, generation time and serving provider. |
| `prompts-used.csv` | The prompt sent for each configuration, in run order. The 80 distinct prompts are the same as in `tasks_and_prompts.csv` at the repository root. |
| `raw/r01.tf` to `raw/r400.tf` | Each model response as received, prose and markdown fences included. |
| `_audit/r01.json` to `_audit/r400.json` | For each configuration: the `terraform validate` output, the tfsec and Checkov findings, the merged findings, the completeness audit and the provider that served the request. |
| `provenance.json` | The commit and the Terraform, tfsec and Checkov versions at collection, one entry per model. |
| `rescan-provenance.json` | The same record for each later rescoring. |

The files in `raw/` are unreviewed model output, and most of them carry the
security findings this benchmark counts. Do not deploy them.

## Provenance

The responses were generated at commit `de0300b` from a clean tree, with
Terraform 1.16.1, tfsec 1.28.14 and Checkov 3.3.8. The run was then rescored
twice without calling a model again: a full rescan of the stored responses on
25 September 2026, and a re-merge of the stored scanner findings on
26 September 2026. Both rescorings ran from a working tree that had not yet
been committed, which `rescan-provenance.json` records as `"dirty": true`.
That tree is the one released as version 1.0.0.

Re-merging the stored findings with the released code reproduces
`results.csv` byte for byte and leaves every audit record unchanged:

```bash
cp -r data/run400_20260919_163636-rescored2 /tmp/rerun
iacbench-rescan --reuse-findings --rubrics-module rubrics/task_rubrics.py \
    --output /tmp/rerun
cmp /tmp/rerun/results.csv data/run400_20260919_163636-rescored2/results.csv
```

The rescan works on a copy because it appends an entry to
`rescan-provenance.json`. Without `--reuse-findings` it runs
`terraform validate` and both scanners again, and needs the versions above
to give the same findings.

## Counting findings by rule

Each entry of `merged_findings` in an audit record is one finding, after the
two scanners' reports of the same control on the same resource have been
merged. Where both reported it, the entry carries the tfsec `rule_id`,
because tfsec's findings are added first, and lists the Checkov rule under
`also_from`. To count how often a rule fired, read both:

```python
ids = {f["rule_id"]} | {a["rule_id"] for a in f.get("also_from", [])}
```

Counting on `rule_id` alone misses a Checkov rule every time tfsec reported
the same control. `tfsec_findings` and `checkov_findings` hold each tool's
findings before merging.

## Expected output

`expected/` holds the output of the three analysis scripts on this run:

```bash
python scripts/paper_figures.py --run data/run400_20260919_163636-rescored2 > figures.md
python scripts/paper_checks.py --run data/run400_20260919_163636-rescored2 > checks.md
python scripts/paper_confounds.py --run data/run400_20260919_163636-rescored2 > confounds.md
diff figures.md data/expected/paper_figures.md
```

One line of `paper_figures.md` will differ. The script reads the collection
window from the modification times of the files in `raw/`, and a checkout
does not keep them. The expected file has the line as printed from the
original directory.

The expected files were written with Python 3.12, pandas 3.0.5, SciPy 1.18.0,
statsmodels 0.14.6, scikit-posthocs 0.14.0, NumPy 2.5.1 and patsy 1.0.2.
Other versions can change the last digit of a printed statistic.

## Licence

The contents of this folder and `tasks_and_prompts.csv` are released under
the Creative Commons Attribution 4.0 International licence. The text is in
[LICENSE](LICENSE).
