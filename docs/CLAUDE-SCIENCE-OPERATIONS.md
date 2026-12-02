# Claude Science Operational Notes

Read only the section relevant to the task. The primary instructions are
[`AGENTS-claude-science.md`](../AGENTS-instructions/AGENTS-claude-science.md).

These notes distil a memory export dated 2026-10-31. They describe the tested
Windows/SSH setup, including Claude Science 0.1.68, rather than a stable SDK
contract. Check the current help, return values, and generated files before
using a version-specific recipe. They do not authorise bypassing approvals,
file grants, network restrictions, or HPC policy.

## Compute Submission and Diagnosis

Read `compute_details` for the selected provider and inspect the actual
`submit_job` signature. The tested signature had no direct CPU, memory, account,
partition, or GPU parameters: those requests went in `#SBATCH` lines at the
start of `command`. The meaning of `tier` on SSH/Slurm was not established.
Do not treat it as a resource request without documentation.

The tested SDK rejected user directives `--output`, `--error`, `--chdir`,
`--wrap`, and `--array` as host-managed. It appended its own job-name and output
directives after the user's resource directives, overriding a supplied job name.
This is an SDK restriction distinct from what the isolation suite or Slurm
supports. Do not modify SDK-generated files to circumvent it.

Existing job directories often answer a diagnostic question without another
submission. In the tested layout, `<scratch_root>/.claude-science/jobs/<uuid>/`
contained:

| File | Diagnostic use |
| --- | --- |
| `job.sh` | Script submitted to the scheduler; inspect effective directives and wrapper logic. |
| `cmd.sh` | User command body; inspect quoting and application invocation. |
| `_submitted` | Submission kind, numeric Slurm job ID, and workdir when recorded. |
| `_status.json` | Wrapper-written state; can be absent or stale after early failure or cancellation. |
| `_pgid` | Wrapper process-group bookkeeping; not a Slurm job ID. |
| `slurm-<jobId>.out` | Expected application log for the SDK's normal Slurm output directive. |

Use the recorded ID and generated directive to locate the log rather than
selecting an arbitrary `slurm-*.out` match. Generated scripts may remain after
a failed submission. Absence of a log alone does not distinguish rejection,
cancellation before launch, startup failure, and a path/storage problem.

Keep the submitting SSH shell and the compute-node payload shell distinct.
A daemon may use `bash -lc` to invoke `sbatch` while `job.sh` and `cmd.sh` run
in non-login Bash. A comment describing the SDK's nohup launch path does not
establish how its Slurm submission command was constructed. The current suite
replays captured workload environment only after isolation for protected jobs;
blessed jobs deliberately do not receive that arbitrary environment replay.

Load modules in the shell that will execute the workload. Piping `module load`
into another command or using command substitution can discard its environment
changes in a subshell. A missing executable afterwards is not evidence that
the module function cannot be inherited. Read project version pins from the
scripts, not the site's `(default)` marker. Do not add full login startup to
every batch payload as a blanket repair: startup/logout scripts may interact
poorly with `set -u`, and destination-cluster modules may differ.

### Timeouts, cancellation, and restarts

The tested `call_command` rejected work exceeding roughly 60 seconds. Its
timeout is not proof that a remote process never started or has stopped. Check
existing work and logs before retrying, especially installs writing one shared
environment. Choose a tracked, site-permitted execution route for longer work;
do not turn a timeout into an untracked background process by default.

SDK `run_timeout_s` and Slurm `--time` are separate limits. The export reports
a default of 1,800 seconds and a `timeout_ceiling` failure with exit 124, but
does not consistently establish queue-time accounting. Inspect the current
provider contract and generated wrapper; allow for queueing if the provider
counts from submission. Do not depend on undocumented grace periods.

SDK cancellation and external `scancel` produced different SDK states in the
observations, and both could leave `_status.json` saying `running`. A cancel
reply is not a fresh scheduler measurement. When confirmation is needed, use
one targeted query with the numeric job ID and correct cluster, following the
normal polling guidance. A `close()` operation can have a broader scope and
remove workdirs; it is not a synonym for cancelling one job.

After a daemon restart, inspect `host.compute.ledger()` and retained artifacts
before resubmitting. The observed ledger returned dictionaries, not job-handle
objects. A failed or stale ledger row can coexist with a valid result saved by
a later attempt; compare the relevant files and checksums.

## Transfers and Output Limits

For `upload`, use an explicit file destination inside the permitted scratch
root. The observed implementation resolved the destination with `realpath -e`,
so it needed an existing file plus a writable parent. A trailing slash did not
make the argument a directory destination. If a placeholder is needed, create
a fresh file in an approved RW directory with exclusive creation, and verify
its type; do not blindly run `: >` on a potentially valuable existing path.
Compare the returned byte count and checksum with the source.

Use the exact `local_path` returned by `download`. Observed downloads landed
under `hpc/scp-<hash>/`, not at the requested basename in the workspace root.
Access from one tool does not guarantee access from an analysis kernel; if
permissions differ, use a documented transfer/read route or ask for the
appropriate grant, rather than changing permissions or moving through an
unapproved channel.

The export observed command stdout truncation around 64 KiB, inline-command
failures around tens of KiB, and an upload limit of 256 MiB. Treat these as
historical limits to check, not targets to approach. A truncated base64 response
can fail decoding instead of reporting a transfer error. Use file transfer for
bulk content and return small summaries for inspection.

For a small multiline command, use correct shell quoting or a quoted heredoc
whose delimiter cannot occur in the content. Neither `json.dumps()` nor Python
`repr()` escapes shell substitutions. Prefer staging a script when quoting
crosses several interpreters. If stderr seems missing, capture diagnostics in
approved files and read them separately, preserving the original exit status;
do not append a successful `cat` and mistake its status for the failed command's.

## Artifacts, Memory, and Review

Before updating an artifact, the observed lookup was
`host.artifacts(filename=..., exact=True, include_intermediate=True)`. Inspect
both artifact identity and latest version; duplicate basenames can name distinct
artifacts. Resolve stale-base warnings by comparing the versions with the
intended source, not by assuming either copy is newer in content.

Workspace cleanup does not necessarily remove saved artifacts. Recover the
selected saved version through the supported artifact API (the observed helper
was `host.artifact_path(version_id)`) before regenerating it. Renaming an
artifact and saving revised bytes are separate operations. Keep companion
filenames unambiguous when directory structure is flattened during saving.

Lineage topology and extracted code are different evidence. The export records
incomplete extraction and one reconstruction containing invented values. Use
lineage to locate sources; verify any recovered code against saved inputs and
outputs before treating it as reproducible. Never substitute reconstructed
values for the original data.

Memory and archive search can help find earlier measurements, but may return
superseded diagnoses or the agent's own recent queries. The observed
`host.archive.search` result used a `hits` field. Read the underlying record,
check its date and scope, and distinguish observation from inference.

When available, `host.findings()` exposes review feedback that may not interrupt
the conversation. Fix and verify the relevant artifact before claiming a
finding addressed. The observed `mark_addressed` response could skip a finding
as `review_exhausted`; record the evidence of a later correction without
claiming the review system accepted it. Persistence or disappearance of a row
is not a substitute for checking the underlying work.

## Windows and Kernel Boundaries

- The tested control-plane `repl` could invoke `host.compute`/`host.query` but
  could not read some Windows paths that an analysis kernel could read. Use an
  explicit workspace handoff for authorised data, not an assumed shared Python
  variable or an invented path mapping.
- A new host-file grant was observed to affect newly started kernels, while
  existing kernels retained older mounts. Use the grant's returned path and
  current restart guidance; do not interpret one kernel's failure as proof the
  grant was refused.
- Named, tool-managed package environments survived resets in the observations;
  ad-hoc session installations did not reliably do so. Use the supported package
  manager and check the active interpreter, rather than assuming shell `PATH`
  matches the analysis kernel. Avoid modifying shared default environments.
- Write portable text with `encoding="utf-8"` and Linux scripts with
  `newline="\n"`. Preserve intentional repository line-ending policy and inspect
  diffs after cross-platform edits.
- Long-lived Python kernels retain variables and imported modules. Re-read or
  reload changed source before verification. Report the result of the command
  actually run, not a cached variable or an earlier test count.
- A pending human approval can look like a stalled command. Inspect execution
  status before diagnosing filesystem or network failure. A denial is not an
  invitation to rephrase the same action or switch tools to evade it.

## Viewer Feedback and Connectors

For simple choices, use the native question interface. HTML input values remain
in the page unless an explicit supported return mechanism carries them back.
In the tested viewer, **Comment** attached feedback to an element or selected
text; the comment was delivered with the user's next message. Image pins were
a separate location-based feedback channel, not an exact selection of a data
record. Keep feedback bound to the artifact version and verify ambiguous anchors.

Do not infer that a blank internal annotations table means no comments exist.
The export found delivered comments in message context instead. Prefer that
supported context to parsing internal database representations. If maintaining
an authorised parser, account for both element and selected-text comments,
detect partial/truncated data, and report unparsed entries rather than silently
returning an empty result. The export's query-cell limits and internal formats
are implementation details, not a dependable public interface.

HTML previews, bundled interactive tiles, and custom MCP apps are separate
surfaces. In the recorded 0.1.68 setup, bundled tiles worked while a custom
connector received no UI capability and its resource was not fetched. Check
the current capability exchange before repeatedly modifying a conformant app.
Do not generalise that observation into a permanent platform prohibition.

Local connector execution on the user's machine does not imply execution in
the user's unrestricted environment or access to host loopback. The later
observations found separate sandbox frames and inherited grants, contradicting
earlier assumptions. Connector source and dependencies must be accessible
through the approved setup. On the tested Windows command field, forward
slashes avoided backslash-tokenisation errors. Source edits required a restart
to affect a running connector; verify the loaded build and tool schema first.

Viewer download, clipboard, popup, and file-picker capabilities also varied
from a normal browser. Do not promise a page export without a tested path, or
open it outside the sandbox merely to gain privileges. Rendering a screenshot
checks layout, not message delivery or file-export behaviour. Keep detailed
browser recipes in an applicable maintained skill rather than reconstructing
them from old platform failures.
