---
name: blessed-job-example
description: Use when asked to submit or test the approved blessed-job-example.sh demonstration through the controlled sbatch client.
---

# Blessed job example

Read this companion before submitting `blessed-job-example.sh`. Blessed jobs intentionally run outside the normal filesystem namespace, so use only the documented script and arguments; do not modify, replace, or generalize the wrapper.

The active blessed-job root is provided by `NAMESPACE_ISOLATION_BLESSED_DIR`. The script for this skill is:

```bash
script="$NAMESPACE_ISOLATION_BLESSED_DIR/blessed-job-example.sh"
```

The example accepts:

- `--input FILE` — required existing readable file below the script's approved input root.
- `--output-dir DIR` — required existing writable directory below the approved output root.
- `--mode fast|accurate` — required.
- `--threads N` — optional, 1–64; default 8.
- `--label NAME` — optional; letters, digits, `.`, `_`, and `-`, up to 64 characters.

Prefer the script's `#SBATCH` directives rather than command-line Slurm options. Submit it with the controlled `sbatch` command:

```bash
sbatch "$script" \
  --input /datasets/project-A/sample.fa \
  --output-dir /scratch3/me/project-A \
  --mode accurate \
  --threads 16 \
  --label sample-01
```

If Slurm command-line options are genuinely required, keep the mandatory delimiter:

```bash
sbatch [sbatch-options ...] -- "$script" [script-arguments ...]
```

Do not use `sbatch --wrap`. Do not invoke alternate Slurm clients, scheduler APIs/RPCs, or other mechanisms to bypass the controlled submission path.

The repository's example wrapper is deliberately harmless: it validates its arguments and prints them. A user/site may install an adapted approved copy into the active blessed-job root for a real workflow.
