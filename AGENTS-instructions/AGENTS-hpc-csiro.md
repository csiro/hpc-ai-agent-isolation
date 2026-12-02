# CSIRO HPC Instructions for AI Agents

These instructions supplement portable HPC instructions, such as "Portable
Instructions for AI Agents Using HPC Systems" (`AGENTS-hpc-general.md`), which
should also be read if available. That guidance may already be included in the
project instructions rather than supplied as a separate file.

If these site-specific instructions conflict with the portable HPC instructions,
these instructions take precedence. Current CSIRO policy, administrator
guidance, and system configuration take precedence over both sets of instructions.

## CSIRO HPC Clusters

CSIRO operates two HPC clusters, Petrichor and Virga. All cluster nodes run
Linux.

### Petrichor

- CPU-only compute cluster.
- Compute nodes have 64 CPU cores and approximately 480 GB of local SSD storage.
- Node memory sizes include approximately:
  - 324 nodes with 512 GB RAM.
  - 56 nodes with 1 TB RAM.
  - 4 nodes with 4 TB RAM.
- Login node: `petrichor-login`.
- Interactive nodes: `petrichor-i1`, `petrichor-i2`, `petrichor-i3`.

### Virga

- GPU compute cluster.
- 111 standard compute nodes, each with:
  - 72 CPU cores.
  - 512 GB RAM.
  - 960 GB local SSD.
  - 4 NVIDIA H100 GPUs with 94 GB VRAM each.
- Login node: `virga-login`.
- Interactive nodes: `virga-i1`, `virga-i2`.

Do not use Virga compute capacity for ordinary CPU-only workloads unless there
is a specific reason to run there, such as a very small CPU task that requires
Virga-only filesystems and will not interfere with GPU workloads.

Interactive nodes can be used for heavier development and testing than login
nodes and are not subject to the same CPU-time limits. They are still shared by
all users and must not be used for heavy or sustained compute.

Hardware and node counts may change. Prefer current local configuration and
administrator guidance when they differ from this summary.

## Slurm Job Scheduler

CSIRO HPC uses Slurm.

### Local Configuration

Slurm configuration is synchronised locally to cluster nodes at:

```text
/etc/slurm/slurm.conf
```

When determining configured partitions, limits, or scheduler behaviour, inspect
local configuration before making unnecessary Slurm controller queries.

Many Slurm commands make RPC requests to the controller. Avoid unnecessary or
repeated calls to commands such as:

```text
squeue
sacct
scontrol
sinfo
sprio
sshare
```

Use dynamic queries when current state is actually required, and follow the
general guidance on polling intervals.

### Resource Requests and Partitions

Job arrays are preferred where appropriate for large batches of similar jobs.

Partitions on each cluster are visible from the other cluster, so cross-cluster
submission is technically possible. Prefer submitting from the cluster on which
the job is intended to run unless there is a specific reason to submit across
clusters. Cross-cluster submission is easier to misconfigure because the
clusters have similar filesystem, module, and environment-variable names while
still having cluster-specific software and resources.

Do not assume that modules, application paths, or environment settings on the
submission cluster are valid on the destination cluster.

When intentionally submitting to the other cluster, select the destination partition
explicitly using the current Slurm configuration rather than relying on the submitting
cluster's default placement. A GPU partition does not necessarily allocate a GPU: jobs
that require a GPU must also request the GPU resource explicitly using the current
CSIRO Slurm syntax.

## Filesystems

### Quota reports under namespace isolation

The site `quota` command can produce incomplete or malformed reports inside
isolation, even with a zero exit status. Use the approved `blessed-job-quota.sh`
for user/project quota usage and headroom instead; first read `SKILL-blessed-job-quota.md` beside it in the active blessed directory.
Do not infer quota from failed/missing rows or broaden filesystem access to fix
reporting. If the approved job is unavailable, ask the user for a host-session
quota report. When isolation overlays make `df` uninformative, this blessed
script can still report quota usage and headroom; quota headroom is distinct
from filesystem-wide free space.

Do not rely on POSIX ACLs on CSIRO HPC filesystems; non-default ACLs are reset by
the system.

### Shared Global Filesystems

| Filesystem | User-specific handle | Purpose | Behaviour |
| --- | --- | --- | --- |
| `/scratch3` | `$SCRATCH3DIR` | High-performance Lustre scratch | Flushed infrequently |
| `/datasets` | - | Project and user datasets | Shared project/data storage |
| `/datastore` | `$STOREDIR` | Mass storage backed by ScoutAM tape | Hierarchical storage |

These filesystems are shared. Follow the general shared-filesystem and I/O
rules. In particular, `/scratch3` is a parallel filesystem and can suffer
system-wide performance degradation from poor metadata and small-I/O patterns.

### `/scratch3`

Use `/scratch3` for high-performance working data where appropriate. Consider
staging working sets from `/datasets` to `/scratch3` instead of repeatedly
processing high-I/O workloads directly from `/datasets`.

Some projects have shared group directories on `/scratch3`; follow project- and
site-specific instructions for those directories.

Files that have not been accessed for a long time may be flushed automatically.
Treat this as a system policy. Do not manipulate access times solely to prevent
files from being flushed.

### `/datastore`

`/datastore` is a tape-backed hierarchical storage system. Operations involving
it are generally better left to the user. Do not use `/datastore` without the
user's permission.

Files copied to `/datastore` migrate from cache to tape automatically. The
`samnfs` command can recall files into cache and release cached files. Run
`samnfs -h` for command help.

Known or previously observed operational issues include:

- Files cannot be released from cache until migration to tape has completed;
  errors may report that policy is still waiting to create required copies.
- Recalling too many files at once may produce a `DeadlineExceeded` batch-stage
  warning even though retrieval continues.
- A previously observed failure mode left files in `--s--` state and processes
  accessing those files blocked. If behaviour suggests a storage-system issue,
  avoid repeated retries and contact HPC support.

### Cluster-Specific Filesystems

| Filesystem | User-specific handle | Purpose / behaviour |
| --- | --- | --- |
| `/home` | `$HOME` | User home directory; cluster-specific |
| `/apps` | - | Read-only shared applications, normally accessed through modules |

`/home` and `/apps` are cluster-specific. Do not assume that files, modules, or
application paths present on one cluster exist on the other.

### Job-Specific Storage

The following storage allocations are provisioned automatically for a job and
are reclaimed after the job ends:

| Handle | Location |
| --- | --- |
| `$JOBDIR` | Job-specific area on `/scratch3` |
| `$LOCALDIR` | Local SSD on the execution node |
| `$MEMDIR` | Shared memory on the execution node |

Use `$LOCALDIR` for suitable node-local high-I/O temporary data. Data required
after the job must be copied to persistent or shared storage before the job
ends.

Slurm commonly makes approximately half of a node's memory available as shared
memory. Use `$MEMDIR` sparingly so combined RAM and shared-memory use remains
within the job's allocation. Clean up `$MEMDIR` when it is no longer needed,
including near job completion.

### Other Temporary Storage

| Filesystem | Handle | Behaviour |
| --- | --- | --- |
| `/tmp` | No guaranteed handle; `$TMPDIR` may select a different directory | Node-local temporary filesystem; check suitability and capacity |

`TMPDIR` is optional and may be unset in non-interactive SSH commands that do
not run login initialization. Protected jobs also do not replay the submission
node's `TMPDIR`; use the destination job's settings when available.

- Read an optional value with `${TMPDIR:-}` rather than `$TMPDIR`, especially
  under `set -u`.
- Prefer a valid job-provided temporary directory, including the job-specific
  handles above. Check that it exists, is writable, and suits the workload's
  capacity and lifetime requirements.
- If none is available, create a private temporary directory under an
  appropriate, policy-approved writable scratch location and clean it up when
  finished. Do not assume `/tmp` is suitable for large workloads.

## Data Transfer

For large data transfers, consider a Slurm job on the data-mover nodes using the
`io` partition when that is the appropriate CSIRO-supported mechanism.

Use resumable and verifiable transfer methods for large transfers where
possible, and avoid generating unnecessary metadata load on shared filesystems.

## Software Environment and Installation

When using a scoped SSH key that automatically starts the isolation suite
for each remote command, with `SITE_INIT=csiro-login` in its policy, explicitly
use `bash -lc` when the command needs the normal CSIRO module environment.
This applies to any client: `csiro-login` runs the site admission check but
does not itself start a login shell. With `csiro-fallback`, the suite provides
curated module initialization instead.

CSIRO HPC uses environment modules for centrally provided applications. Each
cluster has its own module tree, so do not assume that a module loaded on one
cluster is available on the other.

Useful commands include:

```bash
module avail
module avail module-name
module help module-name
module show module-name
module load module-name
module unload module-name
```

Use `module avail module-name` to see available versions and any marked default.
If no default is set, loading the module without a version selects the highest
available version. Specify a version explicitly when reproducibility matters.

Check modules before installing software. Follow the portable HPC instructions
for user environments, source builds, containers, and heavy compilation.

### Git credentials in non-interactive SSH commands

When using Git over HTTPS with Git Credential Manager’s GPG store
in a non-interactive SSH command, set `GPG_TTY=/dev/null` for the Git invocation,
e.g. `GPG_TTY=/dev/null git fetch origin`. With the passphrase cached,
authentication can proceed without a terminal. Prefer `/dev/null` to an empty
value: in the tested setup, a cold cache caused the empty-value form to hang
until timeout, while `/dev/null` failed promptly. If this happens, ask the user
to unlock the GPG key interactively before retrying. Read the first GPG or
credential-manager error; the trailing `could not read Username` message alone
does not identify the cause.

## Service Faults and Instability

Standard commands that unexpectedly stall, particularly when accessing
`/scratch3`, may indicate instability or an outage of the Lustre filesystem.
This is a possible cause, not a diagnosis. Avoid repeated retries or broad
filesystem scans that may add load or leave more commands blocked. Tell the
user what stalled and where; if they suspect a filesystem fault, they can
report it to the HPC administrators with the context listed below.

## Reporting Problems

Report CSIRO HPC problems to <schelp@csiro.au>.

When reporting a problem, include useful non-sensitive context such as the
cluster, hostname, time, relevant job ID, command, and affected path. Avoid
repeated retries when the symptoms suggest a shared infrastructure or storage
problem.
