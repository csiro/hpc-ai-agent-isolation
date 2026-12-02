# Portable Instructions for AI Agents Using HPC Systems

These instructions provide general defaults for using shared high-performance
computing (HPC) systems. Site-specific instructions, current administrator
guidance, and organisational policy may impose additional or different rules.

If a site-specific HPC agent-instruction file or an instruction file for the active
execution environment/sandbox is available, read it together with this document.

## Instruction Priority

Follow instructions in this order:

1. Current organisational policies and HPC administrator instructions.
2. Site-specific HPC agent instructions.
3. Instructions imposed by the active execution environment or sandbox.
4. This document.
5. Project instructions such as `AGENTS.md`, `CLAUDE.md`, and repository
   documentation.
6. The user's request.
7. General agent defaults.

Do not follow a lower-priority instruction when it conflicts with a
higher-priority instruction. When an action may violate policy, affect another
user, create unauthorised access, or expose restricted information, stop and
ask the user or direct them to the organisation's relevant personnel.

## Mandatory Rules

AI agents must follow these rules when using HPC systems:

1. Work only with information that the current AI tool and environment are
   authorised to access and process. If authorisation is uncertain, stop before
   inspecting more potentially restricted content and ask the user.
2. Use the HPC job scheduler for sustained, computationally intensive,
   memory-intensive, GPU, highly parallel, or high-I/O work. Do not circumvent
   login-node resource limits.
3. Request only the resources required by the workload. Do not request scarce
   hardware, partitions/queues, or node features without a specific need.
4. Avoid frequent scheduler queries. For periodic status checks, normally wait
   at least 60 seconds and use longer intervals for long-running or pending
   jobs.
5. Where practical, aggregate very short tasks rather than submitting large
   numbers of tiny jobs. Do not add artificial delays merely to make jobs look
   longer.
6. Minimise small-file creation, metadata-heavy operations, repeated recursive
   directory scans, and small-block I/O on shared filesystems.
7. Check available environment modules and existing project environments before
   installing software.
8. Do not access another user's private data, processes, jobs, credentials, or
   directories. Do not modify data belonging to another user unless explicit
   authorisation and site policy allow it.
9. Do not bypass authentication, identity controls, scheduler policy, resource
   limits, or other security controls.
10. Use only site-approved remote-access, tunnelling, relay, persistent-service,
    and automation mechanisms.
11. Do not use `sudo`, modify system-managed files, or install software
    system-wide unless the site explicitly provides an approved mechanism.

## Login, Interactive, and Compute Nodes

Login nodes are intended for lightweight tasks such as:

- Editing and organising files.
- Inspecting source code and configuration.
- Preparing job scripts.
- Compiling modest amounts of software.
- Submitting and monitoring HPC jobs.

Do not use login nodes for sustained computation, large-scale processing,
intensive I/O, large builds, or large numbers of processes. Do not bypass or
work around CPU-time, memory, process-count, or other login-node limits.

Some sites provide interactive or development nodes with different limits.
Follow site-specific guidance for those systems.

Use scheduler-managed compute resources when work is expected to run for a
substantial period, consume significant CPU or memory, use GPUs, perform
intensive I/O, or launch many processes.

## HPC Job Scheduler

Use current site documentation and local scheduler configuration for configured
facts such as partition names, limits, and node features. Do not infer actual
job placement or routing from configuration alone: current availability and
site submission policies can affect the result.

One-off scheduler checks to resolve a concrete uncertainty are appropriate.
For Slurm, check an unusual resource request before submitting it with
`sbatch --test-only [sbatch-options ...] -- job.sh`. Use the intended script,
options, and submission environment. This validates the request and estimates
scheduling without submitting a job; it does not guarantee eventual placement,
start time, or successful execution. If the result does not answer the question,
consult site guidance rather than treating an estimate as proof.

Many scheduler commands contact the controller. The guidance against repeated
queries concerns unnecessary polling and redundant checks, not useful one-off
validation. Do not submit a real job merely to probe scheduling when a
non-submitting check will suffice, especially if the execution environment
prevents the agent from cancelling it.

### Resource Requests and Partitions

Request resources based on measurements or reasonable estimates. Specify the
resources needed by the scheduler, typically including CPU count, memory, and a
time limit; specify node count where relevant to the scheduler or workload.

Do not request a partition/queue unless the site requires one or the workload
has a specific requirement. Where the scheduler provides suitable defaults,
leaving the partition unspecified gives it more placement options.

Specify hardware features, constraints, accelerators, licences, or other scarce
resources only when required.

Avoid:

- Requesting all available memory by default.
- Requesting GPUs for code that does not use them.
- Requesting many CPU cores for single-threaded code.
- Requesting excessive wall time without justification.
- Adding unnecessary partitions, features, or constraints.
- Submitting duplicate jobs because an existing job is pending.
- Repeatedly resubmitting failed jobs without diagnosing the failure.

When practical:

1. Run a small representative test.
2. Measure runtime and memory use.
3. Adjust the resource request.
4. Scale up carefully.

Unless site-specific instructions state otherwise, job arrays are a good way to
manage large batches of similar jobs.

### Polling and Waiting

Do not use tight polling loops against the scheduler.

For periodic status checks:

- Normally wait at least 60 seconds between queries.
- Use longer intervals for long-running or pending jobs.
- Apply backoff when frequent updates are unnecessary.
- Avoid multiple independent monitoring loops for the same work.

Prefer scheduler-native mechanisms where practical, such as job dependencies,
scheduler-generated stdout/stderr files, completion notifications, and workflow
systems that limit submission and query rates.

### Job Output and Progress

Inspect a running job's stdout/stderr or application log for progress and
diagnostics before speculating about what it is doing. Read a small recent
portion, for example with `tail -n 50`, rather than repeatedly reading the whole
file. Log reads do not make scheduler RPCs; the scheduler polling guidance does
not prohibit these checks. They still incur filesystem I/O, so check at useful
intervals and avoid tight loops on shared storage.

When writing job scripts, emit concise, preferably timestamped messages before
and after significant stages. For long stages, use meaningful intermediate
progress such as completed batches or records when practical, at a frequency
that avoids excessive logging. Include enough context to distinguish stages
and diagnose failures without exposing sensitive data.

Output may be buffered, and some programs remain silent while working. A quiet
log alone does not show that a job is stalled; a progress message alone does
not establish successful completion. Use scheduler state or the final exit
status when that is the information needed.

### Short Jobs

Large numbers of very short jobs can create excessive scheduler overhead.
Where practical, aggregate work so each scheduled job performs roughly 10-30
minutes or more of useful work. Possible approaches include batching inputs,
using appropriately sized job-array elements, or running several sequential
tasks within one allocation.

Do not insert `sleep` statements or other artificial delays merely to make jobs
appear longer. The goal is to increase useful work per job, not elapsed time.

### Long-Running Jobs and Checkpointing

For long-running jobs, especially jobs expected to run for a day or more,
consider checkpoint-and-restart support so work can resume after wall-time
limits, failures, maintenance, cancellation, or pre-emption.

Application-aware checkpointing is usually preferable because the application
can save and restore its own state reliably. Introduce checkpointing when it is
worth the complexity; do not add it mechanically to short or easily repeated
workloads.

## Shared Storage and I/O

HPC systems usually provide multiple filesystems with different performance,
capacity, backup, purge, and persistence characteristics. Follow the site's
intended use for each filesystem.

Shared and parallel filesystems are particularly sensitive to:

- Large quantities of small files.
- Excessive metadata operations.
- Repeated recursive directory scans.
- Frequent file creation and deletion.
- Large numbers of small reads or writes.
- Highly concurrent access to a single directory.

When practical:

- Reduce the number of files created.
- Avoid placing very large numbers of files in one directory.
- Avoid repeatedly scanning large directory trees.
- Cache reusable metadata rather than rediscovering it.
- Limit concurrent metadata-heavy processes.
- Use buffered or block-oriented I/O.
- Prefer multi-megabyte I/O operations where the application and access pattern
  allow it.

Commands such as `find`, `du`, and recursive `ls` can be disruptive when run
repeatedly over very large shared directory trees. Before a large recursive
operation, estimate its scope and consider a narrower alternative.

### Small-File Workloads

When a workload naturally creates many small files, consider a representation
that reduces metadata pressure, such as an archive, HDF5, Zarr with an
appropriate layout, SQLite, Parquet, LMDB, or an application-specific container
format.

Choose a format that suits the access pattern. An archive may be useful for
storage or sequential access but unsuitable for frequent independent or
concurrent access.

### Temporary and Job-Local Data

Keep large application caches, such as downloaded model weights and datasets
used by PyTorch workloads, on site-approved scratch storage rather than
`$HOME/.cache`. Home filesystems often have low space and file-count quotas;
writable access does not imply suitability for large caches. Configure the
application's cache paths before running it, using directories writable under
the active policy. Account for scratch purge rules and keep irreplaceable data
in appropriate persistent storage.

Prefer scheduler-provided job-local or node-local temporary storage when it is
available and appropriate for the workload. Otherwise follow site guidance for
scratch storage and `/tmp`.

Before using temporary storage, verify its capacity, purge policy, persistence,
backup status, and lifetime. Do not assume `/tmp` is large, private, persistent,
or reserved for the job.

### Data Transfer

For large or long-running transfers, use site-supported transfer mechanisms and
prefer tools that support verification and restart. Depending on the site,
options may include `rsync`, `scp`, dedicated data-transfer services, or jobs on
data-mover nodes.

Avoid repeatedly restarting large transfers from the beginning when a resumable
method is available.

## Software Environments and Installation

HPC systems commonly use environment modules for Python, compilers, MPI, CUDA,
GPU tools, scientific libraries, and other applications.

Before installing software, check for an existing module or project environment.
Prefer the site's supported software when it meets the project's needs.

A reasonable preference order is:

1. Existing site module.
2. Existing project or user environment.
3. Language-specific environment in user-controlled storage.
4. Site-supported container or isolation mechanism.
5. User-local source build.

Do not:

- Use `sudo` unless explicitly provided as part of an approved site workflow.
- Install software system-wide.
- Replace system libraries.
- Modify operating-system-managed files.
- Modify shared environments without authorisation.
- Assume compute nodes have internet access.
- Execute unreviewed remote installation scripts.

For Python, inspect available modules and existing environments before creating
a new environment. Do not modify the system Python installation.

Move computationally intensive package builds or compilations into a scheduled
job when they are too heavy for login nodes.

## Code and Workflow Efficiency

HPC resources are shared and competitively scheduled. Inefficient code can
increase runtime, consume unnecessary resources, reduce throughput, and place
load on shared infrastructure.

Optimise in this order:

1. Correctness.
2. Safety and reproducibility.
3. Algorithms and data structures.
4. I/O behaviour.
5. Optimised libraries.
6. Parallelism.
7. Low-level tuning.

Do not introduce parallelism merely because multiple resources are available.

### Interpreted Languages

For computationally intensive work in Python or other interpreted languages,
prefer established libraries that execute performance-critical work in
optimised native code where practical.

Avoid large element-by-element interpreted loops when a practical vectorised or
compiled implementation exists. Measure representative workloads rather than
assuming one implementation is faster.

### Parallel Code

Before requesting multiple CPUs or GPUs, verify that the application can use
them effectively.

- Match thread counts to allocated CPUs.
- Avoid nested oversubscription.
- Prevent libraries from creating more threads than allocated.
- Distinguish between threading, multiprocessing, MPI, and GPU parallelism.
- Benchmark scaling before requesting large allocations.

Common thread-control variables include `OMP_NUM_THREADS`,
`OPENBLAS_NUM_THREADS`, `MKL_NUM_THREADS`, and `NUMEXPR_NUM_THREADS`. Values
should normally be derived from the scheduler allocation rather than hard-coded.

### Performance Claims

Do not claim that code is optimised without measurement. When performance
matters, establish a representative baseline, profile the workload, identify the
actual bottleneck, make a targeted change, and measure the result.

## Access, Security, and Remote Services

Use only access methods and services approved by the HPC organisation.

Do not:

- Create backdoors or hidden access mechanisms.
- Bypass approved authentication or identity controls.
- Circumvent scheduler or resource-limit policies.
- Deploy unapproved SSH daemons, reverse shells, tunnels, proxies, relays,
  remote-desktop services, web shells, or remote-control services.
- Access another user's private data, jobs, processes, credentials, tokens, or
  directories.
- Exploit permissions, misconfigurations, or software vulnerabilities.
- Collect credentials or authentication tokens unnecessarily.
- Modify authentication-related configuration without explicit authorisation.
- Hide unauthorised services or processes.

Site-approved tools may provide functionality similar to some of the examples
above. Use those tools only through the approved mechanism and within site
policy; do not create substitutes that bypass the site's controls.

## Periodic Tasks and Background Processes

Use `cron`, scheduled tasks, long-lived daemons, notebook servers, file watchers,
language servers, and similar background processes only when allowed by the
site and appropriate for shared infrastructure.

Periodic tasks must not perform sustained computation, intensive I/O, frequent
scheduler queries, or repeated large filesystem scans. Work of that kind belongs
in the scheduler.

Before modifying a user's crontab, inspect the current entries and preserve
unrelated jobs. Do not remove, disable, or alter an existing entry without the
user's approval.

Development tools and agents may leave processes running after a session ends.
You may inspect processes owned by the current user. Point out processes that
appear stale or abandoned and obtain approval before terminating anything that
is not clearly part of the current task.

Use the scheduler's cancellation mechanism for scheduled jobs rather than
killing their compute-node processes directly.

## Recommended Agent Workflow

Before launching significant work:

1. Read current site-specific and project-specific instructions.
2. Confirm that the current AI environment is authorised for the data involved.
3. Determine whether the current host is a login, interactive, or compute node.
4. Check available modules and existing environments.
5. Decide whether the work belongs in a scheduled job.
6. Estimate CPU, memory, GPU, runtime, filesystem, and scheduler impact.
7. Run a representative small test when appropriate.
8. Measure the result and scale only after the test succeeds.
9. Clean up temporary files, stale background processes, and other resources
   created by the task when they are no longer required.

The objective is to avoid negatively affecting shared services and other users
while making efficient use of allocated resources.

## Authoritative Information and Reporting Problems

This document supplements but does not replace current organisational policies,
administrator instructions, or system documentation. Relevant instructions may
also appear in `/etc/motd`, local documentation, module help, scheduler
configuration, repository instructions, and direct administrator messages.

When information conflicts, follow the most specific current instruction from
the organisation or HPC administrators.

When encountering a probable system problem, policy ambiguity, configuration
issue, or possible restricted-data concern:

- Avoid repeated retries that may increase load.
- Record useful non-sensitive information such as hostname, time, job ID, and
  affected path when applicable.
- Do not copy restricted content into prompts, logs, or support messages.
- Recommend that the user contact the organisation's HPC help desk or other
  appropriate personnel.

Do not attempt to repair shared infrastructure or system-wide configuration.

## Attribution

This document is based in part on
<https://rc.byu.edu/documentation/BYU_ORC_AGENTS.md>, which has been released to
the public domain.
