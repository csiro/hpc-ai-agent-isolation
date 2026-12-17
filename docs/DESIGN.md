# Design and security model

This document describes the suite’s architecture, threat model, implementation, limitations, and possible future directions.

**Contents**

- [Scope and threat model](#scope-and-threat-model)
- [Namespace construction](#namespace-construction)
- [Filesystem policy](#filesystem-policy)
- [SSH and remote execution](#ssh-and-remote-execution)
- [Slurm mediation](#slurm-mediation)
- [Blessed jobs](#blessed-jobs)
- [Helper hardening and lifetime](#helper-hardening-and-lifetime)
- [Installation and update design](#installation-and-update-design)
- [Important limitations](#important-limitations)
- [Supplementary groups and current CSIRO limitation](#supplementary-groups-and-current-csiro-limitation)
- [Comparison with other sandbox approaches](#comparison-with-other-sandbox-approaches)
- [Possible future directions](#possible-future-directions)
- [Limitations](#limitations)

## Scope and threat model

The suite is intended to reduce the damage an AI agent can cause when running as an ordinary user on a shared HPC system.

The design assumes:

- the user deliberately opts into isolation;
- the agent runs with the user's normal account, not elevated host privileges;
- ordinary HPC software, environment modules, shared filesystems and batch workflows should remain usable where practical;
- selected exceptions may be deliberately enabled by the user.

The suite therefore concentrates on a few high-value controls:

1. restrict filesystem writes and hide selected data;
2. prevent straightforward remote execution outside the namespace;
3. mediate Slurm job submission and block scheduler state changes;
4. apply the same filesystem policy to protected compute jobs;
5. provide explicit, narrowly scoped exceptions for workflows that cannot operate within normal isolation.

It is **not** intended to be a complete hostile-code containment system. In particular, the current implementation does not create separate PID or network namespaces, comprehensively mediate network traffic, sanitize environment variables, or attempt to block every possible HPC or site-specific execution mechanism.

For Mode 1, the connecting agent controls its SSH client. The incoming SSH environment and client-requested command must therefore be treated as untrusted policy input.

## Namespace construction

`namespace-isolation.sh` uses two nested unprivileged user namespaces.

The first stage creates a user namespace and mount namespace and maps the invoking user to UID/GID 0 **inside that namespace only**:

```text
host user
    |
    v
outer user + mount namespace
    UID 0 inside namespace
```

This gives the script the namespace-local capabilities needed to create bind mounts and construct the filesystem view. It does not grant host root privileges.

Once the filesystem policy has been established, a second user namespace is created:

```text
outer namespace
    |
    v
inner user namespace
    original numeric UID/GID restored
    |
    v
agent / application
```

Applications therefore normally see the user's real numeric UID and primary GID rather than UID 0.

The namespace is not made persistent. It exists while processes remain within it.

Re-running `namespace-isolation.sh` from inside an existing sandbox is intentionally idempotent: no additional namespace or helper is created and the existing policy cannot be replaced by agent-supplied options.

## Filesystem policy

The design modifies the existing HPC filesystem view rather than constructing a minimal filesystem from scratch.

This is deliberate. Site applications, libraries, environment-module installations and most shared filesystems remain visible unless the user explicitly restricts them.

Bind remounts use `mount --options-source mtab` to preserve existing restrictions such as `nosuid`, `nodev` and `noexec` when switching between read-only and read-write access. This avoids looking up unrelated paths in `/etc/fstab`, where an offline filesystem could otherwise stall even a remount of `$HOME`. A policy that directly names an unresponsive path can still stall.

The basic construction is:

```text
existing HPC filesystem
        |
        +-- HOME read-only
        |
        +-- standard HOME runtime directories read-write
        |
        +-- user --ro / --rw policy
        |
        +-- hidden-directory skeletal views with explicit descendants
        |
        +-- trusted suite / blessed / SSH trees read-only
        |
        +-- private SSH-key masking
        |
        +-- explicit file / more-specific hide rules
```

A hidden directory may contain explicitly selected `--ro` or `--rw` descendants. The suite constructs a skeletal replacement tree containing only the directory components required to reach those selected paths, then bind-mounts the selected real directories at the requested access level. This provides allow-list semantics beneath an otherwise hidden filesystem such as `/datasets` or `/scratch3`.

A more-specific hidden path can still mask part of an exposed subtree. Exact contradictory path policies are rejected.

### Hidden-directory skeleton construction

The skeletal view is assembled without recursively bind-mounting the hidden tree. For each allowed descendant, the real source directory is first pinned temporarily at an anchor outside the tree that will be hidden. A minimal directory skeleton is then created on a private `tmpfs`, containing only the path components needed to reach the allow-listed descendants. That skeleton is bind-mounted over the hidden parent, and the anchored real directories are mounted individually into their corresponding locations as either read-only or read-write. The temporary anchors and source `tmpfs` mount are then detached; the final mounts remain valid independently of the temporary staging path.

Conceptually:

```text
real /datasets
    |
    +-- temporarily anchor selected real subtrees
    |
    +-- create private tmpfs skeleton
    |      `-- work/my-project/{inputs,my-temp-work}
    |
    +-- bind skeleton over /datasets
    |
    +-- mount anchored inputs RO
    +-- mount anchored my-temp-work RW
    |
    `-- remove temporary anchors/staging mount
```

This construction deliberately avoids `mount --rbind` for staging. During testing on the current CSIRO SLES 15 environment (util-linux 2.37.4), recursive staging binds could leave nested mountpoints busy during cleanup even after a recursive unmount appeared to succeed. The explicit anchor-and-skeleton approach proved reliable on that platform.

Hidden regular files require a separate detail: the mask must be an empty **regular file** on a read-only mount. `/dev/null` is not suitable because it is a character device designed to accept writes, even when reached through a read-only bind mount. The implementation therefore uses a temporary regular file on private `tmpfs`, bind-mounts it over the hidden file, remounts the bind read-only, and then detaches the temporary source mount.

These mount behaviors are kernel/util-linux sensitive. After a major CSIRO operating-system, util-linux, mount-policy, or namespace-configuration change, rerun both `hpc-namespace` and `hpc-slurm` before relying on the previous behavior.

### Trusted trees

The isolation-suite directory and active blessed-job tree are rebound read-only after ordinary writable mappings have been established. If either trusted tree lies beneath an explicitly hidden directory (for example a shared suite under a hidden `/datasets`), it is automatically included as a read-only exception in the hidden-parent skeleton. This keeps the trusted launchers available without exposing unrelated contents of the hidden filesystem.

`--rw` is also rejected for paths at or below these trusted trees. This avoids a nested writable mount remaining active beneath a subsequently read-only parent.

The same principle applies to `$HOME/.ssh`.

### Hidden files

Files are hidden by bind-mounting an empty file over them and making the overlay read-only. Hidden directories without descendant exceptions receive an empty read-only directory view.

The sandbox intentionally does not report which paths have been hidden.

### Shared policy-file parsing

Both front ends source trusted suite code from `namespace-policy-file.sh`.
Mode 1 reads and validates the server-fixed absolute policy file once, applies
`WORKDIR` and `SITE_INIT`, and passes literal isolation arguments. Mode 2 uses
the same parser but ignores those session settings. Repeated path keys accumulate;
repeated scalar keys use their final value. Policy files are never sourced as
shell code. Protected compute jobs still receive the helper's literal snapshot.

## SSH and remote execution

The common OpenSSH executables:

```text
ssh
scp
sftp
ssh-agent
```

are masked by default.

The user can deliberately restore them with `--allow-ssh`.

`$HOME/.ssh` remains read-only, and files that look like private SSH keys are masked unless individually selected with `--allow-ssh-key`.

These are independent controls: exposing a key does not enable the SSH executable, and enabling SSH does not automatically expose private keys.

This is a pragmatic protection rather than complete network isolation. An alternative SSH implementation, site-specific remote launcher, custom network client, or other communication mechanism may still be available unless separately restricted.

### Forced SSH entry points

Mode 1 introduces an additional trust boundary because the untrusted agent controls the SSH client.

OpenSSH clients can request environment variables using mechanisms such as `SendEnv` and `SetEnv`; `sshd` may copy variables permitted by its server configuration into the remote environment. A forced command prevents the client-requested command from being executed directly, but OpenSSH exposes that request through `SSH_ORIGINAL_COMMAND`.

Consequently, a forced SSH entry point for this suite must treat **the incoming SSH environment and `SSH_ORIGINAL_COMMAND` as untrusted data**.

The intended security invariants are:

- a scoped SSH key selects a fixed trusted project policy file, or at most a strictly validated policy-file name from a server-side allow-list;
- the trusted policy-file directory is selected server-side and cannot be supplied by the SSH client;
- policy filesystem rules contain literal absolute paths rather than environment-variable expressions;
- the entry point must not `eval`, `source`, or otherwise execute policy-file contents;
- `SSH_ORIGINAL_COMMAND` must never be interpreted as namespace options or executed before isolation; it is intentionally treated as the requested shell command only inside the established sandbox;
- client-supplied variables must not influence `--rw`, `--ro`, `--hide`, `--blessed-dir`, `--allow-ssh-key`, or other security-sensitive options;
- UID, GID, home directory and trusted suite paths must be derived from the authenticated server account rather than accepted from the incoming environment;
- any selector accepted from the client must use a deliberately narrow grammar and be passed as argv, not re-evaluated by a shell.

The implemented fixed-policy entry point starts from a deliberately sanitised environment. UID, home and trusted suite paths are derived from the authenticated account; the policy file is parsed as data; its directory is made read-only in the sandbox; and the requested SSH command is delegated to `namespace-ssh-command` only after `namespace-isolation.sh` has established policy.

`SITE_INIT=csiro-login` and `csiro-fallback` both run the site-maintained
`sc.common.login` gate before isolation. Only the fallback mode runs the suite's
one-shot module initializer afterward. Login mode leaves normal environment
setup to a client-requested `bash -lc`; it does not itself launch a login shell.
See [CSIRO site initialization](CSIRO-HPC.md#mode-1-csiro-site-initialization).

Server-side SSH restrictions remain useful defence in depth; the suite does not depend on site-wide SSH configuration being restrictive. A future extension may allow carefully validated selection among multiple fixed project policy files, but the current client cannot select a policy file.

## Slurm mediation

Slurm requires special treatment because simply hiding `sbatch` would prevent useful HPC work, while exposing the real Slurm client would allow an agent to launch processes outside the namespace.

Before entering the mount namespace, `namespace-isolation.sh` resolves the real `sbatch` executable and starts a small helper process:

```text
original mount namespace

    namespace-sbatch-helper
          |
          +---- real sbatch

----------------------------------
namespace boundary

    agent
      |
      +---- controlled namespace-sbatch
```

The real `sbatch` pathname visible inside the sandbox is replaced with the controlled client.

The helper remains in the original mount namespace and can therefore invoke the genuine Slurm client. It is not privileged: it runs as the same Unix user as the agent.

Communication uses a unique Linux abstract Unix-domain socket. The helper checks `SO_PEERCRED` and accepts requests only from the expected UID.

This is important because socket secrecy is not treated as an authorization mechanism. A process running as the same user may be able to discover or directly contact the helper, but it still receives the same policy enforcement.

### Policy propagation

Filesystem policy is parsed before the agent starts. Arguments such as:

```bash
--rw "$SCRATCH3DIR/my-project"
```

are expanded by the launching shell before `namespace-isolation.sh` receives them. The resulting literal path is copied into the helper's policy argument list and embedded in each protected batch script. It is not re-expanded from environment variables on the compute node.

Changing `SCRATCH3DIR`, `STOREDIR`, or another variable from inside the sandbox therefore cannot alter the active policy or the policy propagated to subsequently submitted protected jobs.

For forced-SSH/project-policy use, policy files contain literal absolute paths so that agent-influenced environment variables cannot affect initial policy construction. Mode 2 may reuse the same policy file with `--policy-file`; `SITE_INIT` and `WORKDIR` are ignored there because the manually started session retains its existing environment and current directory.

### Protected batch scripts

For an ordinary submission:

```text
agent
  |
  | namespace-sbatch
  v
helper
  |
  | snapshot + transform script
  v
real sbatch
  |
  v
Slurm
```

The submitted script is snapshotted at submission time. Editing the source file after submission therefore does not change the queued job.

The transformed script uses `namespace-job-launcher` as its interpreter. On the compute node, that launcher reconstructs the original script and starts a new instance of `namespace-isolation.sh` with the original literal policy before executing it.

Thus:

```text
login/interactive sandbox
        |
        | sbatch
        v
Slurm
        |
        v
compute node
        |
        v
fresh protected namespace
        |
        v
original job script
```

The compute-node namespace gets its own helper. Nested `sbatch` from a protected job therefore continues to work through a fresh compute-node submission helper.

### Protected-job environment replay

The sbatch client snapshots its exported environment with the job. The helper
keeps this snapshot as data: it does not apply application paths, exported Bash
functions, loader settings, or shell startup settings to itself or its external
commands. On the compute node, the launcher establishes isolation and opens the
application streams first, then restores the workload environment immediately
before executing the original interpreter. No login shell is forced. This lets
module setup performed by a Mode 1 client's `bash -lc` reach a subsequent
non-login job shell, provided the module functions were exported.

The job's Slurm allocation/task variables and the suite's new isolation state
and helper endpoints take precedence. Captured scheduler variables are not used
to fill missing runtime values, avoiding stale parent-job identifiers. Runtime
identity, working-directory and temporary-directory variables are retained;
ordinary application variables such as `PATH`, `MODULEPATH`, and library paths
are restored. `SLURM_HOME` and `SLURM_ACCOUNT` are treated as site configuration.
Supported submission controls go through the bounded sbatch parser; the effective
account remains available as `SBATCH_ACCOUNT` for nested submissions. Details of
the reserved names are in `nsi_job_environment.py`.

Only exported state is captured, not shell-local variables, aliases, or arbitrary
shell options. Exported Bash functions, `BASH_ENV`, and loader/Python settings can
execute code, so they take effect only at the isolated workload boundary. Treat
the environment snapshot as potentially sensitive: it can contain credentials
and is included in Slurm's submitted script. Avoid exporting secrets unnecessarily.
The suite imposes a 1 MiB encoded snapshot limit; operating-system exec limits
still apply. Existing scripts without replay metadata retain their prior behaviour.

Cross-cluster values are literal: `/home/user` resolves on the destination, but
cluster-specific module paths or software versions may not exist there. Replay
does not translate paths or reload modules for another cluster. Such jobs must
initialize an appropriate destination environment explicitly. Site initialization
scripts may be incompatible with `set -u`; login shells can also execute logout
scripts under the workload's shell options and change its apparent success.

Blessed jobs do not replay the captured workload environment. Their reviewed
scripts may explicitly initialize modules when required, with care around site
startup/logout behaviour and protected personal startup files. Submission options
and stream-policy checks still apply to blessed jobs.

### Slurm command filtering

Within the active Slurm installation, common read-only query commands remain visible, while other Slurm-style command-line tools are masked.

This deliberately blocks all of `scontrol` rather than attempting to distinguish `scontrol show` from mutating commands, interactive mode, abbreviations, and other cases.

This protection is **path-based**, not a complete Slurm security boundary. Code that finds another Slurm installation, links directly against Slurm APIs, or speaks scheduler RPCs may not be covered.

There is also an important limitation around Slurm-managed paths. The current helper does not comprehensively validate every `sbatch` option. Options such as Slurm-managed input/output paths or working directories may be acted upon by Slurm outside the job's mount namespace. Future versions should consider validating or forcing these options rather than relying solely on compute-job isolation.

## Blessed jobs

Some HPC workflows genuinely require capabilities that normal isolation removes. Examples include:

- access through a supplementary application group such as CSIRO's `sc-alphafold`;
- multi-node MPI;
- workflows requiring `srun`;
- workflows requiring SSH-based process launch.

Rather than weakening the default sandbox for every job, these workflows can be represented by **blessed job scripts**.

A submission whose canonical pathname lies beneath the configured blessed root follows a separate path:

```text
agent requests blessed pathname
        |
        v
helper in original namespace
        |
        +-- resolve against true blessed root
        +-- open trusted file itself
        +-- ignore client-supplied script contents
        +-- snapshot file
        |
        v
Slurm
        |
        v
blessed-job-launcher
        |
        v
job runs without normal namespace isolation
```

The helper retains an open descriptor to the real blessed directory from its original mount namespace. It resolves the requested path beneath this root and opens path components without following symlinks.

The blessed directory must be an ordinary directory tree: it may contain subdirectories but may not itself contain nested filesystem mounts.

The helper reads the blessed script itself. A sandboxed client cannot obtain blessed execution merely by sending malicious script contents while claiming the pathname of a trusted script.

The blessed root is intentionally user-managed. Because this suite is opt-in isolation, an unisolated session belonging to the same user can modify the user's blessed scripts. The model is therefore “explicit user-approved bypass”, not administrator-owned immutable code.

## Helper hardening and lifetime

The helper necessarily retains a filesystem view that the sandboxed process does not have, so its lifetime and inspectability matter.

Several protections are used:

- a unique abstract Unix-domain socket is created for each sandbox;
- clients are authenticated by UID using `SO_PEERCRED`;
- the helper marks itself non-dumpable as defence in depth against same-user `/proc` inspection;
- normal namespace shutdown explicitly terminates and waits for the helper;
- `PR_SET_PDEATHSIG` requests `SIGTERM` from the kernel if the helper's parent disappears, including if that parent is killed with `SIGKILL`;
- the expected parent PID is checked before and after arming the parent-death signal to close the startup race.

Because the suite does not use a PID namespace, the helper process may still be visible in the host process tree. The test suite therefore checks that an isolated process cannot use `/proc/<helper-pid>/root` to recover the helper's original filesystem view.

That check should be rerun after significant operating-system or security-policy changes.

Detached processes created inside the sandbox can outlive the foreground command. They remain in their namespace, but once the controlling isolation invocation finishes its helper is removed, so such processes should not be expected to retain working mediated `sbatch` access.

The outside `namespace-sbatch` helper allows up to 15 seconds to become ready, while still failing immediately if the helper process exits. This is intended to tolerate cold Python startup or temporary latency on shared filesystems without turning a real helper failure into a long hang.

## Installation and update design

### Mirrored updates

The mirrored installer:

1. verifies passwordless/non-interactive SSH access to the peer (`BatchMode=yes`);
2. stages and checksum-verifies the same core suite on both hosts;
3. replaces the managed `namespace-isolation-suite/` directory on both hosts;
4. verifies that the installed core manifests match;
5. preserves existing `blessed-job-scripts/` and `policy-files/` independently on both hosts.

The installer attempts rollback if one side cannot commit. No shell script can provide a true distributed transaction across two independent filesystems and an SSH connection; if the connection is lost during the final commit/verification window, inspect both installations before assuming they are synchronized.

Because active blessed scripts and policy files are deliberately not overwritten or silently synchronized, users with mirrored installations should manage those files explicitly. A small private Git repository is a reasonable option, provided changes to blessed wrappers are reviewed deliberately before use.

### Cooperative update locks

The installer serializes updates with a **cooperative lock directory** at `PREFIX/.install.lock`. Acquisition is an atomic `mkdir`: it does not use `flock`, POSIX record locks, or another filesystem locking API. This makes the mechanism suitable for shared NFS/Lustre-style deployments without depending on kernel-enforced lock support. It remains advisory by convention—another program can ignore the directory.

Shared installations therefore have one cooperative lock directory visible from both clusters. Mirrored installations acquire one locally and one on the peer before changing either managed core. If `mkdir` reports that a required lock directory already exists, the new installer aborts rather than racing it.

The lock records basic owner information for diagnostics. A normal exit or handled signal removes lock directories held by that installer. An abrupt `SIGKILL`, host crash, or loss of SSH connectivity can leave a stale directory behind; verify that no installer is active before removing it manually.

The cooperative installer lock coordinates **installers only**. It does not pin a suite release for queued or running Slurm jobs. Protected jobs resolve the installed suite path when they execute, so avoid updating a shared/mirrored managed core while protected jobs are queued or starting. If that operational restriction becomes inconvenient, a future versioned-release layout can provide stronger job-to-suite version pinning.

## Important limitations

### No network namespace

The sandbox uses command filtering to suppress common remote-execution paths but does not isolate the network stack.

Direct network clients, scheduler protocols, site services or unexpected remote-execution tools may therefore provide paths outside the intended policy. A possible future strict network-namespace design is recorded in [`NETWORK-ISOLATION.md`](NETWORK-ISOLATION.md); it is not implemented by the current suite.

### No PID namespace

Processes outside the sandbox remain visible through the normal host process namespace, subject to normal kernel permissions and the helper-specific hardening described above.

### Mount metadata remains visible

Hiding a directory covers the original mounts without removing them. `/proc/self/mountinfo` can still reveal mount points, project names and filesystem sources even when the corresponding paths are inaccessible. Tools that scan the mount table still process these entries.

### Environment variables are inherited

Secrets in environment variables are not filtered. Users must remove sensitive credentials before launching an agent.

### Scheduler mediation is incomplete

The controlled `sbatch` path and Slurm CLI masking substantially reduce accidental scheduler misuse, but unlike a true credential broker they do not remove Slurm authority from the user identity itself.

### Same-user authority still exists elsewhere

The suite confines processes started inside the namespace. It does not attempt to prevent the same user from opening another ordinary SSH session and operating outside isolation.

This is intentional: isolation is opt-in.

## Supplementary groups and current CSIRO limitation

The current implementation maps the user's UID and primary GID into the inner namespace but cannot preserve arbitrary supplementary HPC application groups on the tested CSIRO platform.

Consequently, access depending only on groups such as `sc-alphafold` is unavailable inside the normal sandbox. Blessed jobs provide the current workaround.

This limitation is **not specific to this isolation suite**. Apptainer running in unprivileged user-namespace mode on the same system exhibits the same underlying behavior: the user's primary UID/GID is preserved, while supplementary groups are not usefully propagated into the container namespace and appear as unmapped/`nobody` groups. Workloads that depend on supplementary application groups can therefore be affected in Apptainer as well.

### Note for CSIRO HPC administrators

The namespace-isolation tool uses nested unprivileged user namespaces.

At the time this implementation was developed, the tested CSIRO environment used util-linux 2.37.4 and did not provide the subordinate-GID delegation needed by this implementation to construct a multi-GID mapping. The same underlying user-namespace limitation is observable with the site's unprivileged Apptainer configuration.

If supplementary group access is to be supported, please investigate:

1. providing appropriate subordinate GID delegation for relevant accounts in `/etc/subgid`;
2. ensuring `newgidmap` is installed and usable;
3. verifying that the installed `unshare`/`newgidmap` combination supports the required multiple GID mappings;
4. verifying how the site's Apptainer configuration can make use of equivalent multi-GID support.

Relevant application GIDs should be deliberately delegated; unrestricted mapping of arbitrary host groups is neither required nor desirable.

Useful checks after a system upgrade are:

```bash
unshare --version

unshare --help | grep -E 'map-(user|users|group|groups)'

command -v newuidmap newgidmap

grep "^$(id -un):" /etc/subuid /etc/subgid

apptainer --version
```

For Apptainer, it is also useful to compare identity and mapping information inside an unprivileged container:

```bash
id
cat /proc/self/uid_map
cat /proc/self/gid_map
cat /proc/self/setgroups 2>/dev/null
```

Newer util-linux versions provide `unshare --map-groups`, which can use `newgidmap` for unprivileged multiple-range GID mappings.

Adding `/etc/subgid` entries alone will **not** automatically fix supplementary groups in the current suite. The namespace script would also need a corresponding multi-GID implementation, including correct handling of the supplementary group list and `setgroups` restrictions. Likewise, Apptainer's ability to preserve supplementary groups will depend on its own user-namespace implementation and the host configuration.

Any such change should be treated as a security-sensitive feature and covered by the HPC namespace tests.

## Comparison with other sandbox approaches

### Bubblewrap

Bubblewrap (`bwrap`) is an unprivileged low-level sandbox builder based on Linux namespaces. It can construct a filesystem view from explicit mounts and can also provide PID, network, IPC and other namespace isolation.

The current suite was written directly with `unshare` and bind mounts even though `bwrap` is available on CSIRO HPC systems.

A future implementation could use `bwrap` to simplify namespace construction and add features such as PID/network isolation or preventing creation of additional user namespaces. That would not automatically solve HPC-specific issues such as Slurm mediation or supplementary groups; the surrounding policy would still be required.

### Anthropic Sandbox Runtime

Anthropic's Sandbox Runtime (`srt`) uses Bubblewrap on Linux and adds higher-level filesystem policy, network isolation/proxying, and additional syscall restrictions.

It provides a more comprehensive general-purpose sandbox than the current suite, particularly for network confinement. Integrating it into an HPC environment would still require decisions about Slurm, shared filesystems, software environments, MPI, and site-specific services.

### MeteoSwiss Husk

Husk is closer to this suite's problem domain and provides a stronger default security model.

Its agent sees a deliberately narrow filesystem view, and its Slurm broker runs outside the sandbox as the only component with the scheduler credentials/network path required to submit jobs. This means direct use of another Slurm executable or scheduler RPC does not provide the same straightforward bypass that remains possible in this suite.

Husk also layers Bubblewrap and seccomp-based protections and supports network restrictions.

The trade-off is a more constrained HPC environment. Husk makes the current project writable, hides home directories, and generally exposes shared filesystems read-only. Its [documentation](https://github.com/MeteoSwiss/husk#known-limitations) also notes that setting up per-command filesystem rules on very large Lustre trees can stall for up to about a minute.

By contrast, this suite deliberately leaves most of the normal HPC environment intact—site applications, module trees and shared filesystems remain visible unless explicitly restricted—and constructs a relatively small number of bind-mount overrides when the sandbox starts.

Husk's setup can therefore potentially take substantially longer, depending on the project tree and filesystem; this is not a measured comparison between the two tools. Repeated setup is particularly relevant to Mode 1 clients that issue separate SSH commands, creating a fresh isolated session for each operation. Claude Science appears to follow this pattern when SSH keys are used. A persistent isolated session can amortise session setup, but SSH connection multiplexing alone does not reuse that session or its namespace. Husk's documented per-command rule setup may still recur even within a persistent session. In Mode 2, the agent normally remains inside one running namespace, so this suite's initial namespace setup is shared across its commands.

Husk currently refuses multi-node MPI rather than silently weakening isolation. This suite instead uses blessed jobs as an explicit escape hatch for workflows whose requirements cannot be reconciled with the normal sandbox.

These are different points in the design space rather than interchangeable security guarantees.

## Possible future directions

Future versions could adopt one or more of the following:

- replace direct `unshare`/mount construction with Bubblewrap;
- add PID and network namespaces (see [`NETWORK-ISOLATION.md`](NETWORK-ISOLATION.md) for the deferred network-isolation design);
- use Anthropic Sandbox Runtime for filesystem/network policy;
- adopt a Husk-style Slurm credential broker so the agent never has direct scheduler authority;
- support properly delegated supplementary-group mappings on newer HPC systems;
- extend the current fixed-policy scoped SSH entrypoint with carefully validated per-project policy file selection;
- strengthen validation of Slurm-managed filesystem paths;
- or use Husk directly where its security model and workflow restrictions fit the workload.

For Claude Science, an optional Bubblewrap launcher could bind selected directories from the already isolated view (such as the masked `/datasets` tree) instead of recursively binding `/`. This could shorten `/proc/self/mountinfo` and speed up repeated scans during startup. It would not address Claude Science's separate ownership checks for Slurm commands such as `sbatch` and `scontrol`: host root can appear as `nobody` inside the namespace, and the suite's `sbatch` wrapper may be user-owned.

The current implementation intentionally favors a relatively small, understandable mechanism that preserves conventional HPC workflows while adding useful guardrails around AI agents.

## Limitations

This project is an experimental, user-space isolation layer for AI agents on CSIRO's HPC systems.

It is intended to provide useful defence in depth, but it is **not a complete security boundary** and should not be treated as equivalent to an administrator-enforced sandbox, container security platform, virtual machine, or scheduler credential broker.

Known limitations include:

- no network namespace or comprehensive network policy;
- no PID namespace;
- environment variables are inherited unless the user removes them;
- supplementary groups are not currently preserved on the tested CSIRO platform;
- Slurm protection is based partly on mediated command paths and does not remove scheduler authority from the user's identity;
- alternate Slurm installations, libraries, APIs, RPC mechanisms, remote-execution tools, or site-specific launchers may bypass intended controls;
- deliberately enabled options such as `--allow-srun`, `--allow-ssh`, exposed SSH keys, and blessed jobs weaken normal isolation;
- filesystem policy is only as restrictive as the paths and exceptions chosen by the user;
- operating-system, Slurm, Apptainer, SSH, filesystem, or site-configuration changes may alter the behavior or security properties described in this documentation.

The suite is designed for **opt-in use by the account owner**. It does not attempt to prevent that same user from opening another unrestricted login session or modifying their configuration outside the sandbox.

AI agents should be treated as potentially untrusted processes. Do not expose credentials, sensitive data, privileged keys, or writable storage merely because the agent is running inside this namespace.

Before relying on the suite:

- review the scripts and policy for your site;
- run the supplied namespace and Slurm tests;
- test workflows with non-sensitive data first;
- verify behavior again after significant HPC system upgrades or configuration changes;
- use stronger administrator-enforced controls where the consequences of escape would be unacceptable.

Nothing in this documentation represents that the suite is an official CSIRO security control, service, or supported product unless CSIRO has expressly designated it as such.
