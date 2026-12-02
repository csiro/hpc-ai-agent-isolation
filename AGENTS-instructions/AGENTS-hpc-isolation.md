# HPC Namespace-Isolation Instructions for AI Agents

These instructions apply when an AI agent is running through this namespace-isolation
suite. Read them together with the portable HPC instructions and the applicable
site-specific HPC instructions.

These rules add restrictions; they do not grant permission to do anything that
organisational policy, HPC administrator guidance, or the site-specific instructions
forbid. Treat enforced sandbox restrictions as policy boundaries, not obstacles to work
around.

## Inspecting the Active Policy

When needed, run `"$NAMESPACE_ISOLATION_POLICY_COMMAND"` inside the isolated
session. It prints visible RO/RW rules and launch controls even when `QUIET=yes`,
without setup messages or hidden-path names. In Mode 1, expand the variable on
the remote host. The absolute command path is supplied by the suite, so it need
not be on `PATH`. This is an informational summary, not a test of access to an
individual path; a listed parent may contain hidden or differently restricted
children. Do not dump it repeatedly when the policy has not changed.

## Slurm

- Submit jobs only with `sbatch`. In the agent sandbox this resolves to the controlled
  client; do not attempt to reach or invoke the site's real `sbatch` outside the
  namespace.
- Do not use `sbatch --wrap` or stdin submission.
- Prefer putting Slurm options in the job script as `#SBATCH` directives.
- If command-line Slurm options are necessary, use:
  `sbatch [sbatch-args ...] -- job.sh [job-args ...]`.
- Read-only Slurm queries such as `squeue`, `sinfo`, `sacct`, `sstat`, `sprio`,
  `sreport`, and `sshare` may be available.
- Before submitting an unusual or uncertain resource request, use a one-off
  `sbatch --test-only [sbatch-options ...] -- job.sh` check through the wrapper.
  Keep the `--` delimiter. Slurm evaluates the request without submitting a job;
  its scheduling estimate is not a guarantee of eventual placement or runtime
  success. Avoid submitting probe jobs that would then need cancellation.
- Put stdout/stderr in policy-approved RW directories and use readable input
  files. Use regular files or `/dev/null`; unsupported options or filename
  patterns are rejected. Supported substitutions are `%j`, `%A`, `%a`, `%%`,
  without padding. Do not bypass the wrapper to work around rejection.
- Other Slurm CLI tools are normally disabled, including `scontrol`,
  `salloc`, `sattach`, `sbcast`, `sacctmgr`, `scrontab`, `scrun`, `strigger`, and
  `sview`; `srun` is normally disabled too. The user may explicitly opt out of some
  protections for a particular workflow.
- If a normally disabled command is available, use it only when the configured workflow
  requires it. Availability is not permission to weaken or bypass other sandbox
  controls.
- Do not bypass these controls with alternate Slurm binaries, libraries/APIs,
  scheduler RPCs, or other mechanisms.
- If the site supports cross-cluster or remote scheduler submission, follow the
  site-specific instructions. Do not assume that modules, application paths, partitions,
  environment variables, or hardware requests from the submitting system are valid on
  the destination system.

### Cancellation Under Namespace Isolation

When a job scope is configured, `scancel JOB_ID [JOB_ID ...]` can cancel jobs
submitted within that project/policy scope, including earlier SSH sessions.
For another cluster use `scancel --clusters=CLUSTER JOB_ID ...`. Use whole-job
IDs or an array master ID (cancels the whole array); individual array elements,
steps, broad filters, and arbitrary signals are not supported. Cancel only jobs
you know belong to the task and are no longer needed or are materially wrong.
Do not edit job comments or use alternate interfaces to bypass a refusal.

If scoped cancellation is unavailable or refuses the target, the user can cancel
through normal HPC access. Reserve such requests for substantial remaining
wasted work, long/expensive jobs, or unnecessary use of scarce resources. Give
the job ID, cluster and reason. Let short, low-cost, harmless jobs finish rather
than making the user a routine cancellation bottleneck. Escalate promptly for
risk of data damage or disruption regardless of job duration.

## Remote Execution and Isolation

- `sudo` and `passwd` are always blocked inside isolation; there is no allowlist
  or opt-out for these commands.

- `ssh`, `scp`, `sftp`, and `ssh-agent` are normally disabled inside the sandbox,
  although the user may explicitly enable them for a workflow. If enabled, use them only
  as required by that workflow; do not search for alternate remote-execution paths to
  bypass other restrictions.
- `$HOME/.ssh` is normally read-only and private SSH keys are masked unless the user
  explicitly exposes a key for the workflow. Do not probe for hidden credentials or try
  to recover masked keys.
- Some filesystem paths are system-enforced read-only or hidden. Treat `Read-only file
  system`, missing paths, and similar failures as policy; do not try to remount,
  re-permission, replace, or otherwise bypass protected paths.
- Filesystem inspection commands see the isolation mount view. For example, `df`
  may report hidden parents such as `/scratch3` or `/datasets` as `tmpfs` rather
  than Lustre or NFS. Commands such as `findmnt` and `mount` have similar limits:
  do not infer the underlying filesystem's type, capacity, free space, or health
  from an isolation overlay. Use site guidance or an appropriate blessed utility
  when that information is needed.
- Do not tamper with namespace/helper processes, helper sockets, or
  `NAMESPACE_ISOLATION_*` state.
- Re-running `namespace-isolation.sh` inside an existing sandbox does not create a new
  policy layer; do not use recursive isolation as a way to change access.

## Blessed Jobs

Use the active blessed root from `NAMESPACE_ISOLATION_BLESSED_DIR` in the remote
isolated session (normally `PREFIX/blessed-job-scripts`). Before using
`blessed-job-NAME.sh`, read its companion `SKILL-blessed-job-NAME.md` in that
same directory. Load only the relevant companion when the task calls for it;
do not preload every skill. These files use YAML name/description front matter
and Markdown instructions, but require explicit reading rather than assumed
native skill discovery. In Mode 1, retrieve them through the scoped connection.

Use each script only for its documented purpose and arguments through the
controlled sbatch client. If the companion is missing, stop and ask for the
reviewed guidance. Do not modify wrappers or companions, enumerate them looking
for escape paths, or use them as a general bypass.

## Process Cleanup

Keep track of background processes and daemons you start. Stop them when they are no
longer needed, especially before ending the agent session. Prefer foreground processes
when practical.
