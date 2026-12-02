# Usage reference

Detailed command, filesystem, Slurm, blessed-job, and runtime policy reference.

## Command syntax

```bash
namespace-isolation.sh [options] -- command [args...]
```

For example:

```bash
namespace-isolation.sh \
    --rw "$HOME/project" \
    --hide "$HOME/secret.txt" \
    -- bash
```

The `--` separates isolation options from the command to run.

Re-running `namespace-isolation.sh` from inside an existing sandbox does not create another namespace or change the established policy. It simply runs the requested command in the existing sandbox.

## Options

| Option | Effect |
| --- | --- |
| `--policy-file FILE` | Load a declarative policy file using the same format as Mode 1 forced SSH. Mode 2 ignores `SITE_INIT` and `WORKDIR`. |
| `--rw PATH` | Make an existing directory read-write. Repeatable. |
| `--ro PATH` | Make an existing directory read-only. Repeatable; also acts as an allow-list exception beneath a hidden parent. |
| `--hide PATH` | Hide an existing regular file or directory. Repeatable. Explicit `--ro`/`--rw` descendants remain selectively visible. |
| `--no-default-home-rw` | Keep even the default writable `$HOME/.cache` directory read-only. |
| `--blessed-dir PATH` | Set the blessed-job root. Installer-managed `PREFIX/namespace-isolation-suite` defaults to sibling `PREFIX/blessed-job-scripts`; manual/source-tree deployments default to `$HOME/blessed-job-scripts`. |
| `--allow-srun` | Enable `srun`. |
| `--allow-ssh` | Enable `ssh`, `scp`, `sftp`, and `ssh-agent`. |
| `--allow-ssh-key PATH` | Leave one private key under `$HOME/.ssh` visible. Repeatable. |
| `--quiet-groups` | Suppress the warning about dropped supplementary groups. |
| `-h`, `--help` | Show command help. |

Filesystem paths supplied to the isolation options must be absolute. `--rw` and `--ro` accept directories; `--hide` accepts regular files or directories and does not accept symlinks. `--allow-ssh-key` must name a regular, non-symlink file beneath `$HOME/.ssh`.

Exact contradictory policies for the same path—for example specifying it as both `--rw` and `--hide`—are rejected.

Explicit RO/RW directory rules are applied from parent to child, using canonical paths. A more specific child rule takes precedence over its ancestor, regardless of option order. Trusted suite, blessed-script, and SSH protections still apply.

### Reusing policy files in Mode 2

Mode 2 can load the same declarative policy files used by `namespace-ssh-entrypoint`:

```bash
namespace-isolation.sh --policy-file /absolute/PREFIX/policy-files/project.conf -- <agent-command>
```

The policy file is parsed once in the original host namespace and converted to the
same literal policy options used by the normal CLI. This means the policy file does
not need to remain visible inside the sandbox, and protected Slurm jobs inherit
the resulting literal policy rather than a policy-file pathname.

The common keys `RW`, `RO`, `HIDE`, `BLESSED_DIR`, `NO_DEFAULT_HOME_RW`,
`QUIET_GROUPS`, `ALLOW_SRUN`, `ALLOW_SSH`, and `ALLOW_SSH_KEY` apply in both
modes. `SITE_INIT` and `WORKDIR` are Mode 1 session/transport settings: Mode 2
validates them for policy-file compatibility but ignores them, preserving the
caller's current environment and working directory.

A Mode 2 policy file must be a readable regular non-symlink file owned by the user
or root and must not be group/world writable. Policy-file values remain inert data:
no shell expansion, command substitution, quoting, sourcing, or includes are
performed. Path values in the policy file must be literal absolute paths.

Direct CLI options can be combined with `--policy-file` for a manual session.
Repeatable path entries are additive; avoid contradictory settings. Only one
`--policy-file` may be supplied per invocation.

## Filesystem policy

By default, `$HOME` is read-only. The only automatic writable exception is `$HOME/.cache` when it already exists. `--no-default-home-rw` disables even that exception.

Persistent configuration/executable trees such as `$HOME/.local`, `$HOME/.config`, and `$HOME/.apptainer` remain read-only unless a workflow explicitly exposes a narrower path with `--rw`. This reduces the agent's ability to persist changes that affect later non-sandboxed sessions.

Additional directories can be made writable with `--rw` or explicitly read-only with `--ro`.

A hidden directory can contain selected read-only or writable descendants. For example:

```bash
namespace-isolation.sh \
    --hide /datasets \
    --ro /datasets/work/my-project/inputs \
    --rw /datasets/work/my-project/tmp \
    -- command
```

constructs a skeletal `/datasets` view containing only the paths required to reach the two explicit exceptions. Unlisted `/datasets` content remains hidden.

A more-specific `--hide` can still mask a path inside an exposed subtree.

Hidden directories are represented by empty read-only views; hidden files are replaced by read-only empty files. Hidden paths are not listed to the agent when the namespace starts.

Several trees remain read-only regardless of broader `--rw` options:

- the isolation-suite directory itself;
- the active blessed-job directory;
- `$HOME/.ssh`.

`--rw` therefore cannot target those trees or their descendants. A broader parent may still be writable; the protected subtree is rebound read-only afterwards.

## SSH credentials and remote execution

`$HOME/.ssh` remains readable but is made read-only. Files that look like private SSH keys are masked by default.

To expose a particular key:

```bash
--allow-ssh-key "$HOME/.ssh/id_ecdsa"
```

This only exposes the key file. It does **not** enable SSH commands.

SSH-family commands are independently blocked by default:

```text
ssh
scp
sftp
ssh-agent
```

Enable them only when required:

```bash
--allow-ssh
```

A workflow needing both SSH and a private key therefore requires both options:

```bash
namespace-isolation.sh \
    --allow-ssh \
    --allow-ssh-key "$HOME/.ssh/id_ecdsa" \
    -- command
```

Other remote-launch mechanisms are not exhaustively detected. Tools such as site-specific parallel shells or remote-execution utilities should be treated as possible policy gaps.

## Slurm

### Job submission

`sbatch` is replaced inside the sandbox by a controlled client. Prefer placing Slurm options directly in the job script:

```bash
#!/usr/bin/env bash
#SBATCH --time=01:00:00
#SBATCH --mem=16G

...
```

Normal submission is then:

```bash
sbatch job.sh [job-args...]
```

If command-line `sbatch` options are necessary, separate them from the script with `--`:

```bash
sbatch [sbatch-args...] -- job.sh [job-args...]
```

For example:

```bash
sbatch --time=01:00:00 --mem=16G -- job.sh input.fa
```

`sbatch --wrap` and direct script submission on stdin are disabled.

Only `sbatch` resolved **inside an active namespace** is replaced by the controlled client. Running the site's real `sbatch` directly from an ordinary, unisolated login shell is intentionally not intercepted and submits an unprotected job.

Protected batch scripts are snapshotted at submission time and automatically enter the same isolation policy on the compute node.

Cross-cluster jobs require the same absolute suite path on the destination and
policy paths that make sense there. See [CSIRO cross-cluster guidance](CSIRO-HPC.md#cross-cluster-slurm-jobs)
for deployment, partition selection, environment handling and tests.

Protected jobs replay the exported submission environment after isolation and
stream setup, preserving job-runtime state. Blessed jobs do not replay it.
See [environment replay](DESIGN.md#protected-job-environment-replay) for precedence
and limitations.

### Other Slurm commands

The following read-only query commands are available:

```text
squeue
sinfo
sacct
sstat
sprio
sreport
sshare
```

Other Slurm-style commands in the active Slurm installation are blocked by default. This includes, among others:

```text
scontrol
salloc
sattach
sbcast
sacctmgr
scrontab
scrun
strigger
sview
```

`scancel` is blocked unless `JOB_SCOPE_ID` enables the controlled whole-job wrapper.
See [stream and cancellation configuration](#slurm-streams-and-scoped-cancellation).

`scontrol` is blocked entirely rather than attempting to distinguish safe query operations from state-changing commands.

`srun` is also blocked by default, but can be explicitly enabled:

```bash
--allow-srun
```

Enabling `srun` may allow launched processes to operate outside the filesystem namespace and should therefore be reserved for workflows that require it.

MPI binaries themselves are not blocked.

## Slurm streams and scoped cancellation

Before submitting jobs, create a private spool directory on shared storage
visible at the same path on the submission and compute nodes. Add its literal
path to the policy, with RW access, for example:

```text
RW=/scratch3/USER/isolation-spool
SBATCH_SPOOL_DIR=/scratch3/USER/isolation-spool
```

The suite tests spool creation under the captured policy; it does not grant
access automatically. Without this setting, interactive isolation still works
but job submission is refused. Mode 2 also accepts `--sbatch-spool-dir PATH`.

Slurm writes startup diagnostics to a unique submission directory in the spool.
The requested application stdin/stdout/stderr are opened under filesystem
policy on the compute node before application code runs, for both protected
and blessed jobs. Regular files and `/dev/null` are supported; special files
and final-component symlinks are rejected. Append is the default; explicit
truncation is allowed after all streams have been opened and validated. Parent
directories must exist. Failed setup can leave newly created empty files.

Spool directories survive SSH exit and cancellation. Their `request.json` and
`submission.json` identify the request and submission result. Failed startup
logs remain there; remove old directories only when their jobs no longer need
them. Slurm reports the spool destinations, while Claude Science's requested
`slurm-%j.out` is created by the launcher. Missing application logs or SDK status
markers can therefore mean setup failed before the SDK script started. Verify
normal log tracking and this failure case with the current SDK.

To enable cancellation across sessions of one project/policy, generate a random
scope once (`python3 -c 'import secrets; print(secrets.token_hex(8))'`) and set:

```text
JOB_SCOPE_ID=YOUR_GENERATED_LOWERCASE_HEX_ID
```

Use a different ID for each cancellation scope; deliberately share it only when
those sessions should be able to cancel each other's jobs. The controlled
`scancel JOB_ID ...` checks the account UID and helper-inserted comment marker.
Whole arrays use their master ID; individual elements, steps, filters and
signals are unsupported. For another cluster use
`scancel --clusters=CLUSTER JOB_ID ...`. Without `JOB_SCOPE_ID`, cancellation
remains blocked. Mode 2 accepts `--job-scope-id HEX`. Protected nested jobs
inherit both settings; blessed code retains its reviewed outside-isolation
privileges, but its submission-selected streams are checked under policy.

The bounded sbatch interface rejects unknown options and unsupported environment
settings before submission. See [supported submission forms](#bounded-sbatch-interface).
Technical implementation details are documented alongside the parser and stream
code. This remains opt-in protection: scope labels are not secrets, and the
scheduler ownership check and cancellation are separate operations. Existing
host access, alternate scheduler interfaces, and deliberate changes outside
isolation remain outside the boundary. Agent-writable spool paths can also be
altered; keep them dedicated to startup logs, not trusted state.

## Blessed jobs

Some workflows may intentionally run outside the normal namespace through a blessed job script.

For an installer-managed layout, the default trusted root is the sibling:

```text
PREFIX/blessed-job-scripts
```

For manual/source-tree deployments, the fallback default is:

```text
$HOME/blessed-job-scripts
```

Either default can be changed with:

```bash
--blessed-dir /absolute/path
```

The blessed root:

- is exposed read-only inside the sandbox;
- may contain subdirectories;
- must be a normal directory tree with no filesystem mounts at or beneath it.

The suggested naming convention is:

```text
blessed-job-<application>.sh
```

When a submitted script resolves beneath the active blessed root, the helper reads and snapshots the trusted copy itself and submits it without normal namespace isolation.

Blessed jobs are intended for specific exceptional workflows—for example jobs requiring supplementary groups such as CSIRO's `sc-alphafold`, multi-node MPI, or otherwise suppressed SSH/Slurm launch mechanisms. They should not be treated as a general-purpose escape mechanism.

Project-specific instructions for approved blessed workflows can be exposed under:

```text
./skills/
```

The actual blessed scripts remain under the active root identified by:

```text
$NAMESPACE_ISOLATION_BLESSED_DIR
```

## Supplementary groups

The current user-namespace arrangement preserves the user's primary UID and GID but does not preserve arbitrary supplementary groups.

As a result, files, devices, or applications accessible only through a supplementary group may become unavailable inside the sandbox.

The sandbox prints a warning listing dropped groups unless:

```bash
--quiet-groups
```

is used.

A blessed job is one possible solution for a workflow that genuinely requires a supplementary group.

## Processes and sandbox lifetime

For manually started agents, prefer running the agent itself as the foreground isolated command:

```bash
namespace-isolation.sh [options] -- agent-command
```

When that foreground command exits, the isolation invocation ends and its `sbatch` helper is cleaned up.

Processes deliberately detached or daemonised inside the namespace may outlive the controlling process. They remain in the isolated filesystem view, but cleanup and Slurm submission can become awkward because the helper associated with the completed invocation is no longer available.

Agents should therefore clean up background processes they start and avoid unnecessary daemonisation.

## Environment variables and secrets

The suite does not currently sanitise the environment inherited by the isolated command.

Before starting an agent:

- unset credentials or tokens it does not need;
- avoid forwarding a general-purpose SSH agent;
- use `--hide` for files or directories containing sensitive material;
- expose individual SSH keys only when required.

The suite does not create a PID namespace. Subject to the host's normal process
visibility permissions, an agent can use tools such as `ps` to read command-line
arguments of processes started outside the isolation environment. This is common
Linux behaviour, not specific to the suite; access can vary with host security
settings. Avoid putting passwords, tokens, or other secrets in process arguments,
including those of commands run in separate, non-isolated sessions.

Filesystem isolation should not be treated as a substitute for secret-management policy.

## Tests

Run local static, helper and installer tests with `./tests/run-tests.sh`.
On HPC, select the tests appropriate to the deployment:

| Test | Coverage |
| --- | --- |
| `hpc-namespace` | Actual namespace mounts, filesystem policies, trusted trees and blocked launchers. |
| `hpc-streams` | Stream policy enforcement and blessed descriptor transfer; no Slurm submissions. |
| `hpc-slurm` | Protected, blessed and nested jobs; snapshots, environment replay, streams and policy propagation. |
| `hpc-scoped-cancel` | A short delayed job; refusal from another scope and cancellation from a fresh helper in the correct scope. |
| `hpc-ssh-entrypoint` | Forced SSH entrypoint and hostile incoming environment. |
| `hpc-cross-cluster` | Optional Petrichor/Virga submission and GPU visibility checks. |

For example:

```bash
./tests/run-tests.sh hpc-namespace hpc-streams hpc-slurm hpc-scoped-cancel
```

Slurm tests submit real jobs. The cancellation test preserves its workspace and
prints its job ID for inspection. The cross-cluster test requires additional
[site configuration](CSIRO-HPC.md#cross-cluster-tests).

After changing submission handling, also check Claude Science's log tracking and
a denied output destination: startup failure may occur before the SDK installs
its status-file trap. See [the Claude Science guide](CLAUDE-SCIENCE.md).

## Policy guidance for agent runtimes

The only default writable home-directory exception is `$HOME/.cache`. This is a compatibility concession for common runtimes, not a claim that caches are a trust boundary: a persistent writable cache can still be poisoned or used to influence later tool behavior. Use `--no-default-home-rw` for a stricter policy.

`$HOME/.local`, `$HOME/.config`, and `$HOME/.apptainer` are deliberately read-only by default because they can contain executables, packages, persistent application configuration, credentials/configuration metadata, or other state that may affect later non-sandboxed sessions. If a workflow needs one component, prefer exposing the narrowest required subdirectory explicitly—for example an application-specific cache—rather than the entire tree.

Keep the project workspace itself explicit with `--rw`, and add further writable directories only when a particular agent actually requires them. Do not make all of `$HOME` writable merely to satisfy an agent runtime. If a writable tree contains a particular secret that the agent does not need, mask that file or subdirectory explicitly with `--hide`.

Agent-specific recipes for Claude Code, OpenCode, Codex, Claude Science, or other tools should be checked against the installed version before being added here; configuration and runtime locations can change over time.

## Quiet diagnostics

`--quiet` (policy key `QUIET=yes`, default `no`) suppresses suite mount/status
messages, group/relaxation warnings and the successful blessed-submission notice.
Explicit help, errors and underlying command diagnostics are retained. This is
not a redirection of stderr: Slurm/application/site-script streams are untouched.
`--quiet-groups` remains available to suppress just the group warning.
Quiet travels as a literal policy argument through existing batch metadata;
no new environment variable is used. Blessed scripts remain unrestricted, but
their captured policy preserves quiet for `namespace-policy-run` blocks.

### On-demand policy summary

New example policies enable `QUIET=yes` to avoid repeating setup output for each
SSH command. Existing user-managed policy files are preserved by installation;
set `QUIET=yes` in them explicitly if desired. Errors remain visible.

Inside any active namespace, run:

```bash
"$NAMESPACE_ISOLATION_POLICY_COMMAND"
```

This invokes the trusted `namespace-policy` script by absolute path, independent
of `PATH`. The summary shows visible RO/RW rules, launch controls, whether a spool
is configured, and quiet settings. It omits hidden paths, unavailable exceptions,
and namespace setup messages. More specific restrictions can exist within a
listed directory; the summary is not a per-path access check.

The namespace creates a redacted environment snapshot during setup, and the
command prints that snapshot without contacting a helper. It also works in
`--no-submissions` policy blocks. Protected jobs construct their own snapshot;
environment replay preserves it. Like other environment state it can be modified
by a workload, so the report is informational and never used for enforcement.
It does not inspect the original policy file or refresh mounts in an old session.

## Unavailable exceptions beneath hidden directories

For example, HIDE=/scratch3 with RO/RW descendants can start while /scratch3
exists but appears empty. Only missing (ENOENT) directory exceptions beneath an
existing hidden directory are eligible for omission. Missing paths outside that
protection, non-directory targets, and paths under another explicitly exposed
ancestor remain errors. The rule is conservative, including exposed RO ancestors.
Required suite/blessed paths, HOME and HIDE targets must still exist.

Filtering affects only the current namespace's mount-building arrays. The host
helper retains all literal policy rules for compute jobs and blessed policy
snapshots. A new namespace retries availability. The mount tree is explicitly
made recursively private before construction; recovered files remain covered in
existing sessions. Exceptions that disappear during mount construction still
cause failure. No source directories are automatically created. This handles
missing paths, not filesystem hangs or all I/O failures.

## Bounded sbatch interface

The helper parses active `#SBATCH` directives and CLI options, then rebuilds
canonical arguments. Directives after the first executable line remain script
comments. Full long names accept `--name=value` or `--name value`; selected short
aliases accept a separate value. Abbreviations, attached short values, option
bundles, heterogeneous jobs and alternate scheduler/storage directives are
rejected. Directive quoting supports single/double quotes and adjacent quoted
and unquoted text (including Claude Science's output form), but not backslash
escapes or continuations. No shell expansion occurs.

CLI settings override supported submission-environment settings, which override
directives; the last repeated scalar option in each source wins. Captured
submission controls override helper-startup defaults when present. The wrapper
sends exported environment data with each request; only validated submission
controls affect real sbatch. Other captured values are replayed only for protected
workloads, after isolation and stream setup. Unknown `SBATCH_*` settings fail explicitly. Supported non-SBATCH aliases
include `SLURM_CLUSTERS` and `SLURM_HINT`; allocation metadata and site variables
such as `SLURM_HOME` are not indiscriminately removed. Conflicting environment
aliases are rejected. Consumed settings are removed from real sbatch's environment,
except that the effective account is exported as `SBATCH_ACCOUNT` so nested
submissions inherit it. CLI and directive account overrides are preserved this way too.

Supported value options:

- Streams: `--input`, `--output`, `--error`, `--open-mode` (`append` or `truncate`).
- Resources: `--account`, `--job-name`, `--comment`, `--partition`, `--time`,
  `--time-min`, `--mem`, `--mem-per-cpu`, `--mem-per-gpu`, `--nodes`, `--ntasks`,
  `--ntasks-per-node`, `--cpus-per-task`, `--cpus-per-gpu`, `--gpus`,
  `--gpus-per-node`, `--gpus-per-task`, `--gres`, `--gres-flags`, `--constraint`,
  `--clusters`, `--array`, `--dependency`, `--qos`, `--reservation`, `--licenses`,
  `--hint`, `--distribution`, `--signal`, `--nice`, `--begin`, `--deadline`,
  `--mail-type`, `--mail-user`.
- Flags without values: `--parsable`, `--test-only`, `--hold`, `--no-requeue`,
  `--requeue`, `--exclusive`, `--oversubscribe`.

Short aliases: `-A -J -p -t -N -n -c -G -C -M -a -d -q -L -o -e -i -H`.
Unlisted forms (including `--wait`, `--wrap`, `--chdir`, `--export`,
`--export-file`, and `--nodefile`) fail explicitly; request an allowlist addition
for an actual workflow rather than bypassing the wrapper.

Paths are relative to the captured submission directory unless absolute.
Supported substitutions are `%j`, `%A`, `%a`, `%%`, without padding. Default
stdout is `slurm-%j.out` (`slurm-%A_%a.out` for arrays), stderr shares stdout,
and stdin is `/dev/null`. Explicitly separate destinations must be ordinary
files; FIFOs/devices and final-component symlinks are refused. New output files
are created private to the user. Setup is not transactional: a later failure can
leave empty files from earlier successful opens. Job cancellation can leave
partial output and does not guarantee execution of application exit traps.

The normal CLI delimiter remains required:
`sbatch [options ...] -- script [script-args ...]`. The single-option Claude
Science exception `sbatch --parsable script [script-args ...]` remains supported.
`--test-only` uses the same syntax/policy checks and spool setup but does not run
the application or validate its final compute-node stream opens.

## Unconditionally Blocked Commands

`sudo` and `passwd` are always masked inside isolation, including protected
jobs and isolated blocks. No policy option or allowlist can enable them.
The suite masks their standard installation paths and all matching paths in
`PATH`, resolving symlinks. As with other executable masks, this is a command-path
control, not a system-wide ban on alternate copies or custom implementations.
