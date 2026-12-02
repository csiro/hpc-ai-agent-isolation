# Installing the namespace-isolation suite

Install from an ordinary HPC session outside isolation. The suite requires
Bash, Python 3.6 or later, Slurm and working Linux user/mount namespaces.
Choose a persistent installation path available on the destination compute nodes.

## Shared installation

Prefer one shared installation, particularly for cross-cluster jobs. At CSIRO,
a project allocation beneath `/datasets` is recommended:

```bash
./install.sh --shared /datasets/PROJECT/path/hpc-ai-agent-isolation \
    --peer virga-i1
```

Use the other cluster's host or an appropriate SSH alias for `--peer`. The peer
check is optional; omit it for a single-cluster installation. Peer operations
require non-interactive SSH access.

## Mirrored installation

If persistent shared storage is unavailable, install at the same absolute path
on both clusters:

```bash
./install.sh --mirrored "$HOME/other-work/hpc-ai-agent-isolation" \
    --peer virga-i1
```

The installer updates the core on both hosts. Keep active blessed scripts and
policy files synchronized yourself; existing copies are preserved independently.
See [mirrored update mechanics](docs/DESIGN.md#mirrored-updates) for verification
and rollback behaviour.

## Configure the policy

Both installation methods create:

```text
PREFIX/
├── namespace-isolation-suite/  # managed code and bundled agent instructions
├── blessed-job-scripts/        # user-managed reviewed exception scripts
└── policy-files/               # user-managed policy files
```

Create `PREFIX/policy-files/project.conf` using `example.conf` as a syntax
reference; only `QUIET=yes` is active by default. Specify literal absolute paths; policy values do not expand
shell variables. Review the paths exposed to the agent before starting it. Keep filesystem rules
configured during storage outages; see [unavailable-path handling](docs/REFERENCE.md#unavailable-exceptions-beneath-hidden-directories).

For Slurm submission, first create a private spool directory visible at the same
absolute path on submission and destination nodes. For example, create your own
directory with mode 700, then add these entries using its actual path:

```text
RW=/absolute/shared/path/isolation-spool
SBATCH_SPOOL_DIR=/absolute/shared/path/isolation-spool
```

The spool root must already exist. Configuring it does not automatically grant
RW access. Without it, isolation can start but job submission is refused.
Application output directories also need RW access. See
[stream behaviour and cleanup](docs/REFERENCE.md#slurm-streams-and-scoped-cancellation).

Optionally enable cancellation across sessions using the same project policy:

```bash
python3 -c 'import secrets; print(secrets.token_hex(8))'
```

Store the generated value as `JOB_SCOPE_ID=...` in the policy. Use a distinct ID
for each intended cancellation scope. Without it, `scancel` remains blocked.

Installer-managed copies automatically use `PREFIX/blessed-job-scripts` as the
blessed root. The installer seeds missing scripts, usage companions and the
example policy, and preserves existing user-managed copies. Keep reviewed
scripts and their companions consistent when updating them.

Apply the appropriate [agent instructions](docs/AGENT-INSTRUCTIONS.md), then
configure [Mode 1 scoped SSH](docs/MODE1-SSH.md) or start Mode 2 as shown in the
[quick start](README.md#quick-start). For Claude Science, also follow its
[setup guide](docs/CLAUDE-SCIENCE.md).

## Verify the installation

Run local checks from the installed core:

```bash
PREFIX/namespace-isolation-suite/tests/run-tests.sh
```

Then run the relevant integration checks on HPC:

```bash
PREFIX/namespace-isolation-suite/tests/run-tests.sh hpc-namespace hpc-streams hpc-slurm hpc-scoped-cancel
PREFIX/namespace-isolation-suite/tests/run-tests.sh hpc-ssh-entrypoint
```

Slurm tests submit real jobs. See [test descriptions](docs/REFERENCE.md#tests)
and the optional [CSIRO cross-cluster tests](docs/CSIRO-HPC.md#cross-cluster-tests).
Finally verify a small job through the actual agent client, including its output
tracking. Recheck after significant system or site-configuration changes.

## Updates

Run the new release's `install.sh` with the same installation mode, prefix and
peer. Only `PREFIX/namespace-isolation-suite` is replaced; active blessed scripts
and policy files are preserved.

Avoid updating while protected jobs are queued, starting or running: jobs use
the installed suite path rather than a pinned release. If an interrupted update
leaves `PREFIX/.install.lock`, verify that no installer is active before removing
it. After a failed mirrored update, check both installations before relying on
them. See [update locking](docs/DESIGN.md#cooperative-update-locks).

Existing policy files keep their current settings; set `QUIET=yes` explicitly
if desired. Restart isolated sessions to pick up policy or code changes.
