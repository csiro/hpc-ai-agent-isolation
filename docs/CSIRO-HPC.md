# CSIRO HPC notes

For workflows that may submit between Petrichor and Virga, prefer installing the suite once on a persistent shared `/datasets` allocation. The installer keeps the managed core separate from active blessed scripts and reusable isolation policy files:

```text
PREFIX/namespace-isolation-suite
PREFIX/blessed-job-scripts
PREFIX/policy-files
```

A shared suite/blessed directory remains visible read-only even when the policy hides `/datasets`; unrelated dataset paths stay hidden. If no suitable shared allocation exists, `install.sh --mirrored` can create/update the same absolute core path on both clusters over SSH. Existing blessed scripts and policy files are not synchronized automatically and should be managed explicitly (for example in a small private Git repository with deliberate review of blessed-wrapper changes).

On recognized Petrichor/Virga hosts, mirrored installation can choose the other
cluster's `*-i1` host when `--peer` is omitted. An explicit SSH alias is clearer
when several login hosts are available. See [installation](../INSTALL.md).

The following is a suggested starting policy for CSIRO HPC systems. It keeps the normal isolation defaults but hides several large or sensitive site filesystems and exposes only the project-specific locations required by the agent. For repeated use, store the equivalent literal paths in a reviewed `PREFIX/policy-files/PROJECT.conf`; the same file can be used by a Mode 1 forced SSH key or passed to Mode 2 with `namespace-isolation.sh --policy-file ...`.

For a project named `my-project`:

```bash
namespace-isolation.sh \
    --hide /datasets \
    --hide /datastore \
    --hide /scratch3 \
    --rw "$HOME/my-project" \
    --ro "/datasets/work/my-project/inputs" \
    --rw "/datasets/work/my-project/my-temp-work" \
    --rw "$SCRATCH3DIR/my-project" \
    -- agent-command
```

This gives the agent:

```text
$HOME/my-project
    read-write

/datasets/work/my-project/inputs
    read-only

/datasets/work/my-project/my-temp-work
    read-write

$SCRATCH3DIR/my-project
    read-write
```

while the remainder of:

```text
/datasets
/datastore
/scratch3
```

is hidden.

`$SCRATCH3DIR` is defined by the CSIRO HPC environment and normally points to the user's directory beneath `/scratch3`.

The environment variable is expanded by the user's shell when `namespace-isolation.sh` is started. The resulting absolute pathname forms part of the sandbox policy and is propagated unchanged to protected Slurm jobs; changing `SCRATCH3DIR` later from inside the sandbox does not change that policy.

For trusted project-policy configurations, prefer storing the corresponding literal absolute pathname rather than an environment-variable expression.

#### Dataset access

`/datasets` is hidden by default in this recipe. Expose only the project data required by the agent.

For read-only project inputs:

```bash
--ro "/datasets/work/my-project/inputs"
```

For temporary or generated dataset workspace that the agent may modify:

```bash
--rw "/datasets/work/my-project/my-temp-work"
```

These options are allow-list exceptions beneath the otherwise hidden `/datasets` tree. Unlisted `/datasets` content remains invisible.

#### Scratch space

Keep `/scratch3` hidden and expose only the project's scratch directory:

```bash
--rw "$SCRATCH3DIR/my-project"
```

This retains the normal high-performance temporary workspace for the project without exposing unrelated scratch content.

#### Hierarchical storage (`/datastore`)

`/datastore` is CSIRO's hierarchical storage-management filesystem and may involve tape-backed storage. Routine agent workflows generally should not need it, so the standard recipe hides it completely.

If a workflow genuinely requires project-specific archival storage, an explicit exception can be added:

```bash
--rw "$STOREDIR/my-project"
```

where `$STOREDIR` is defined by the CSIRO HPC environment and normally points to the user's area beneath `/datastore`.

Because accesses to hierarchical/tape-backed storage can have consequences different from ordinary disk I/O, this exception is intentionally omitted from the standard recipe.

This recipe concerns isolation policy only. The suite also ships `../AGENTS-instructions/AGENTS-hpc-general.md`, `../AGENTS-instructions/AGENTS-hpc-csiro.md`, and `../AGENTS-instructions/AGENTS-hpc-isolation.md` for operational agent guidance. See [`AGENT-INSTRUCTIONS.md`](AGENT-INSTRUCTIONS.md) for how to deploy them without assuming that remote project files are discovered automatically.

## Cross-cluster Slurm jobs

Cross-cluster submission is supported. The isolation suite does not attempt to classify or reject jobs based on partition names or GPU directives because those are site policy and can change.

At CSIRO:

- when intentionally submitting a GPU job from Petrichor to Virga, specify the GPU partition explicitly;
- when submitting CPU-only work from Virga and intending it to run on CPU resources, explicitly select an appropriate CPU partition;
- prefer submitting directly from the cluster expected to run the job when practical;
- use read-only Slurm queries such as `sinfo` to discover current partition names rather than relying on stale hard-coded names;
- when a job actually needs a GPU device, request that resource explicitly using the current site/project Slurm syntax rather than assuming the GPU partition alone allocates one;
- initialize the modules/applications required by a cross-cluster job in the batch script; do not assume the submitting cluster's loaded-module state or `/apps` paths are valid on the destination cluster.

Cross-cluster protected jobs require the compute node to find the isolation suite at the same absolute path embedded at submission time. A shared installation naturally satisfies this. A mirrored installation relies on both core copies remaining synchronized.

Literal filesystem policy paths also propagate to the compute node. `/datasets` project paths and `/scratch3` are shared across Petrichor and Virga and can hold data used by a multi-stage workflow. Cluster-local `/home` and `/apps` paths should be used with awareness that their backing filesystems/content differ between clusters.

The current Petrichor/Virga integration has been exercised in both directions with protected jobs: Petrichor -> Virga and Virga -> Petrichor both recreated the namespace on the destination compute node. A Virga-bound job that explicitly requested one GPU also retained access to the allocated NVIDIA device and completed `nvidia-smi` inside the protected namespace. This validates device/driver visibility; it does not imply that a particular CUDA toolkit/module version is loaded. Partition names, GPU request syntax, drivers, and hardware remain site policy and may change.

### Cross-cluster tests

Run the opt-in cross-cluster test once from Petrichor and once from Virga. Supplying both variables makes the same command usable on either login cluster; the test uses only the partition relevant to its current source cluster:

```bash
NSI_GPU_PARTITION=<current-virga-gpu-partition> \
NSI_CPU_PARTITION=<current-petrichor-cpu-partition> \
PREFIX/namespace-isolation-suite/tests/run-tests.sh hpc-cross-cluster
```

The test submits through the controlled `sbatch`, verifies that the job lands on the other cluster, checks that namespace isolation is active, confirms that HOME and the suite/blessed trees remain read-only, and verifies that SSH is still blocked. It skips cleanly when the relevant partition variable is absent.

To additionally request one GPU on the Petrichor -> Virga direction and run `nvidia-smi` inside the protected job:

```bash
NSI_GPU_PARTITION=<current-virga-gpu-partition> \
NSI_CPU_PARTITION=<current-petrichor-cpu-partition> \
NSI_CROSS_CLUSTER_GPU_CHECK=yes \
NSI_GPU_GRES=gpu:1 \
PREFIX/namespace-isolation-suite/tests/run-tests.sh hpc-cross-cluster
```

`NSI_GPU_GRES` defaults to `gpu:1` when the GPU check is enabled, but this is test configuration rather than suite policy; override it if the site's current GPU request syntax differs. If the suite is mirrored rather than actually shared, set `NSI_CROSS_CLUSTER_WORKDIR` to a writable path visible at the same absolute pathname on both clusters so the destination can write the Slurm output.

## Mode 1 CSIRO site initialization

The site scripts supplied and traced during testing perform these salient steps:

1. `/etc/profile` sources `/etc/profile.local`, which sources
   `/apps/scutils/etc/startup/sc.profile` for the applicable user accounts.
2. `sc.profile` executes `sc.common.login`. If it fails, startup sleeps briefly
   and calls `logout`. The common script checks `/data/somelogin`: an existing
   unreadable file denies login; a readable file permits the reservation holder.
   It also invokes quota checks when available; the reviewed version uses
   `WARN_ONLY=1` and PBS-era batch detection. The suite does not reinterpret it.
3. Startup sets datastore/scratch variables, GROUP and default OMP_NUM_THREADS,
   constructs MODULEPATH from site data, and loads SC, Slurm and GCC (with
   cluster-specific handling). It also installs a logout hook and may invoke
   `login_complete`. Personal Bash login profiles then run.

Namespace creation does not require this module initialization. The suite has
its own minimal PATH for locating Slurm. However, the gate should see the host
filesystem and supplementary groups: hiding a lock file could conceal a
reservation, and dropping groups could incorrectly deny a reservation holder.
Both CSIRO options therefore run the gate before isolation with a clean
server-constructed environment, and abort on failure.

| SITE_INIT | Before isolation | Command environment after isolation |
|---|---|---|
| `none` | No explicit CSIRO gate | Minimal environment |
| `csiro-login` | Run site gate | Minimal environment; client uses `bash -lc` for normal site startup |
| `csiro-fallback` | Run site gate | Suite's curated, one-shot CSIRO environment |

Use `SITE_INIT=csiro-login` for the Claude Science daemon, which already supplies
`bash -lc`. This option does not itself start a login shell. Direct commands
requiring modules should also explicitly use `bash -lc`; basic direct commands
retain the minimal environment. Guard personal Zsh/interactive bootstrapping
with an interactivity check in `.bash_profile`.

For example, start Zsh only for an interactive terminal session that is not a
forced SSH command:

```bash
if [[ $- == *i* && -t 0 && -t 1 && -z ${SSH_ORIGINAL_COMMAND-} ]]; then
    module load tmux
    exec env zsh -l -d +f
fi
```

Normal login startup will run the gate again inside isolation. The outer gate
prevents a hidden reservation from bypassing admission, but the inner check can
still falsely refuse group-based access. No site script is modified or skipped.

Use `csiro-fallback` when commands need modules without normal login startup.
The suite starts a non-login Bash with a trusted one-shot BASH_ENV file. It
sources `/etc/profile.d/modules.sh`, disables module paging, sets convenience
variables, reads `/apps/scutils/etc/modulespath`, chooses Petrichor/Virga paths
and loads SC/slurm/gcc plus cuda-driver on Virga. It immediately unsets BASH_ENV;
there is no descendant PATH hook. It does not reproduce the complete login/logout
lifecycle. Review this curated setup when site startup changes.

Do not combine fallback initialization with a subsequent `bash -lc`: observed
login startup resets PATH while inheriting module bookkeeping, so modules can
appear loaded although their executable paths are missing. The two options
avoid that double initialization while retaining the pre-isolation gate.

The installer preserves user-managed policies. Mode 2 validates SITE_INIT values
but ignores the setting and keeps the caller's environment.

The wrapper accepts the daemon's `sbatch --parsable SCRIPT [ARGS...]` form.
Other option combinations still require `sbatch OPTIONS -- SCRIPT [ARGS...]`.
After installing and updating the policy, test lookup without submitting:

```powershell
ssh -T petrichor-i1-claude-science "bash -lc 'command -v sbatch; module list'"
```

Then test a real daemon submission when Slurm is available.

## Quota reporting

Quota behaviour inside isolation is unchanged. Use the installed
`PREFIX/blessed-job-scripts/blessed-job-quota.sh` for a scheduled host-view
report. The installer seeds this CSIRO-specific wrapper when missing and
preserves existing active copies. It invokes `/usr/local/bin/quota` with no
arguments in a clean environment. Standard Slurm output/error files carry the
report; select an approved, compute-visible directory with sbatch options.
See the [agent quota guidance](../AGENTS-instructions/AGENTS-hpc-csiro.md#quota-reports-under-namespace-isolation)
for the on-demand companion to load. Detailed usage and limitations are in
`SKILL-blessed-job-quota.md` beside the active script. Validate on the intended cluster: compute-node quota
backends and mounts may differ from interactive nodes.
