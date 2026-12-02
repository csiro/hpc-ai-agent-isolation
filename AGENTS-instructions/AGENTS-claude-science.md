# Instructions for AI Agents Using Claude Science

Use this guidance for Claude Science generally. For HPC work, also follow the
portable HPC instructions, applicable site instructions, and isolation
instructions when that suite is in use. This file adds client-specific guidance;
it does not replace those instructions or grant additional access.

The SDK details below come from observed behaviour in September–October 2026,
including Claude Science 0.1.68. They are not a guarantee for later releases.
Consult the current tool help and provider details when behaviour differs.

## Context, Tools, and Execution Environments

- Project custom instructions are the persistent instruction surface. Do not
  assume files named `AGENTS.md` or `CLAUDE.md` are automatically loaded. A memory
  pointer locates a file; explicitly read the file before relying on its contents.
- Read provider `compute_details` and the relevant SDK help before improvising
  around a failed operation. Provider notes describe configuration; editing the
  notes does not change the configured scheduler, scratch root, or permissions.
- Keep the control-plane `repl` kernel, analysis kernels, granted host folders,
  temporary workspace, and remote compute hosts distinct. A path, variable,
  package, network destination, or credential available in one need not be
  available in another. Use returned paths rather than reconstructing them.
- Kernel resets discard variables and loaded helpers; workspace files may also
  be swept. Save reusable code and deliverables durably. Recover existing saved
  artifacts before recreating work. Give persistent kernel variables descriptive
  names and reload edited modules before interpreting their behaviour.
- A timeout or pending approval does not prove that a command ran, failed, or
  stopped. Check the execution status and existing outputs before retrying;
  a timed-out remote launch may already have started work.

## Artifact Identity and Persistence

- Resolve the intended artifact and its current version from the live inventory
  before using `version_of`; never reuse an ID remembered from another file.
  Include intermediate artifacts when looking for missing work.
- Save the actual edited file. Repository edits do not refresh a stale workspace
  copy or its saved artifact. Check returned checksums against the intended bytes;
  an increased version number alone does not establish changed content.
- Saving a new filename as another version does not necessarily rename the
  artifact. Use the explicit rename operation and check its canonical name.
  Saving files from separate directories may flatten their names; do not rely
  on directories to distinguish deliverables or bind a sidecar to its data.
- Treat extracted artifact-lineage code as a reconstruction to verify, not an
  exact execution record. Keep reproducible scripts and input provenance with
  the work. Read the actual source before citing it: search results and truncated
  previews are not evidence for details they do not contain.

## File Transfers

- Use the SDK's supported upload/download operations within their documented
  scope. For uploads, specify a **file**, not a destination directory. In the
  tested SSH implementation the destination file must already exist and its
  parent must be writable. Use a new, uniquely named placeholder; do not truncate
  an existing file just to satisfy this requirement.
- Respect the transfer's scratch-root restriction. Where separately authorised
  by filesystem policy, stage there and copy to the intended destination using
  a remote command. Never use traversal or alternate transports to defeat a
  transfer restriction.
- Read the download result's `local_path`, byte count, and checksum. Do not
  diagnose a successful transfer as missing by looking at the requested basename
  in the workspace root. Command stdout is capped; use file transfer for bulk
  data instead of embedding large base64 strings in commands or responses.
- When creating Linux scripts on Windows, write UTF-8 with LF line endings.
  JSON serialization and Python `repr` are not shell quoting. Prefer staged
  scripts and pass arguments with appropriate quoting.

## Submit the Intended Resource Request

- Explicitly select `scheduler="slurm"` when using `submit_job` for HPC batch
  work. Omitting it has produced a local/nohup launch instead. Do not run compute
  workloads on a login node through that fallback.
- Put `#SBATCH` directives at the top of the SDK's **`command` string**, before
  executable commands. The SDK transfers these directives to the submission
  script, `job.sh`. A staged script invoked by `bash script.sh` is not parsed by
  `sbatch`: its `#SBATCH` lines are just comments, so its resource requests have
  no effect.
- For example, the command string can contain:

  ```bash
  #SBATCH --cpus-per-task=2
  #SBATCH --mem=2G
  #SBATCH --time=00:03:00
  bash analysis.sh
  ```

  Choose resources and site-specific account/partition settings for the actual
  workload; these values are illustrative.
- The SDK supplies its own job-name and output directives. Do not assume that
  directives in a payload script override them. When diagnosing an unexpected
  allocation, inspect the actual generated `job.sh` and, if needed, make one
  scheduler query for the recorded Slurm job ID. Do not repeatedly submit probes
  when existing scripts, logs, and accounting records can answer the question.

## Keep SDK and Scheduler Records Distinct

- Use the numeric Slurm `jobId` recorded in `_submitted` for scheduler queries
  and cancellation, with the correct cluster where applicable. Never substitute
  a Claude Science task UUID or a prefix of one: it may match an unrelated job.
- Check the recorded submission kind when the launch method is uncertain.
  A Slurm job ID shows that submission succeeded; it does not prove that
  isolation setup, stream opening, or the application subsequently succeeded.
- Diagnose the relevant stage. With the isolation suite, an unsupported stream
  substitution is rejected before submission, with a nonzero exit and a message
  on the submitting command's stderr. A submitted job's isolation/stream-startup
  errors can instead appear in the suite's startup spool. Once application
  streams are open, output goes to the requested files or defaults.
- Compare raw submission stdout/stderr and exit status, `_submitted`,
  `_status.json`, and job logs as appropriate. Missing harvested output alone
  proves neither rejection nor application failure. Do not alter SDK bookkeeping
  files to manufacture a successful or failed state.

## Retrieve Results and Read Progress

- Write deliverables to explicitly named files in the job working directory and
  include them in `outputs=[...]`. Compute and save important numerical results
  directly rather than transcribing them from log text.
- On the tested Slurm target, `stdout_tail` was empty and `slurm-*.out` logs were
  not harvested even with an explicit glob; a copy with another name was
  retrieved. Do not assume absent SDK output means the remote log is absent.
  Read the log through a scoped remote command for progress or diagnostics.
- If a log must be returned as an artifact, copy it to a distinct filename such
  as `job_log.txt` and declare that file in `outputs`. A copy made while the job
  is still running is only a snapshot and may omit later output.

## Direct SSH Commands and Environment

The SDK's submission path and direct `call_command` path can initialize different
environments. Follow the site guidance for initializing direct SSH commands.
A successful SDK
submission does not imply that a direct non-login SSH command has modules or
`TMPDIR` set. Follow the site guidance for temporary storage.

## Job Lifetime and Cancellation

- Choose an explicit SDK run timeout suitable for the workload, as well as
  Slurm's time limit. They are separate controls; check current provider help
  for whether queueing time counts. Do not assume a longer Slurm allocation
  overrides a shorter SDK timeout.
- Do not assume stopping a cell, closing a conversation, or restarting a kernel
  cancels a submitted job. Use the supported job cancellation operation within
  the active policy. Use scoped `scancel` only as permitted by the isolation
  instructions; do not bypass a cancellation refusal.
- Do not use compute-handle `close()` as routine cleanup on an SSH target: it
  can cancel multiple jobs and delete their workdirs. Inspect its current scope
  and preserve needed results before any deliberate teardown.
- Cancellation can leave `_status.json` stale, and the cancel result's `was`
  field may be cached. Use a targeted scheduler check when the actual state
  matters. After a restart, inspect the job ledger and saved results before
  resubmitting work that may already have completed.

## User Feedback and Troubleshooting

- Prefer the native question tool for simple decisions. Typing into an HTML
  artifact's form does not by itself return values to the agent. Viewer comments
  are a separate channel, delivered when the user sends them; do not poll for
  unsent comments or infer a choice from an unsubmitted form.
- Built-in app tiles, custom connector apps, and HTML artifact previews have
  different capabilities. A working built-in tile does not prove a custom app
  can render or return input. Use the available supported surface rather than
  inventing host-message methods or bridges around sandbox controls.
- Read review findings at useful checkpoints when that facility is available.
  Verify the underlying artifact before claiming a fix. An exhausted review
  window or stale finding status does not establish whether a defect remains.
- Keep durable notes concise, scoped, and evidence-based. Correct superseded
  diagnoses rather than accumulating conflicting instructions. Record transient
  errors as dated observations, not permanent platform limitations.

For less frequent troubleshooting, consult
[`CLAUDE-SCIENCE-OPERATIONS.md`](../docs/CLAUDE-SCIENCE-OPERATIONS.md) if available.
Look in the project's `docs/` directory or at the location given in the project
instructions. Read only the section relevant to the issue.
