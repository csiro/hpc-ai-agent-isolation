---
name: blessed-job-quota
description: Use when quota information is needed on CSIRO HPC from an isolated session, or when the site quota command reports missing mounts, malformed output or permission errors there. Submit the approved blessed quota job and inspect its report.
---

# CSIRO quota report

Use the active blessed root given by `NAMESPACE_ISOLATION_BLESSED_DIR` in the
remote isolated session (normally `PREFIX/blessed-job-scripts`). Submit the
`blessed-job-quota.sh` beside this file; do not submit its source-tree copy under
`PREFIX/namespace-isolation-suite`. If the script or this companion is unavailable, ask the user to
install the reviewed pair. Do not modify it or substitute an unrestricted command.

## Submit

The script accepts **no script arguments**. It requests one node, one task, one
CPU and five minutes. Add the site's required account/partition options before
`--`; no GPU is required. Choose an existing, approved RW output directory
visible from the destination compute node. Replace the example output paths:

```bash
sbatch --output=/absolute/approved/results/quota-%j.out \
       --error=/absolute/approved/results/quota-%j.err -- \
       "$NAMESPACE_ISOLATION_BLESSED_DIR/blessed-job-quota.sh"
```

For Mode 1, expand the blessed-root variable remotely. Use `bash -lc` for site
initialization when needed. Keep the delimiter between sbatch options and the
script. Do not use `--wrap` or alternate submission mechanisms.

## Read the result

Wait for completion using permitted job-tracking commands, then read both
output and error logs. The job runs `/usr/local/bin/quota` outside isolation with
host credentials/mounts and a clean environment. It rejects script arguments,
preserves nonzero backend status, and marks any stderr diagnostics as an
incomplete report even if the site wrapper returns zero.

Inspect the rows as well as job status: errors printed only on stdout may evade
that check. Never interpret missing/blank/error rows as zero usage or unlimited
quota. If the compute node lacks a filesystem/backend or the report fails, ask
for a quota report from the user's ordinary host session. Do not use `df` as a
substitute for user/project quota, retry repeatedly, or broaden the isolation
policy to repair quota reporting.

## Scope and side effects

The site wrapper assumes a normal mount view. Bind mounts and hidden paths can
break its mountpoint lookup, NFS queries and output formatting inside isolation;
it can still exit zero after failures. This blessed exception avoids that view
but does not guarantee identical backends on compute and interactive nodes.
The site command may create `/datastore/USER/.quota.USER.empty` and pause on
first use. It reports quotas; it does not change limits. Do not generalize this
exception into arbitrary host commands.
