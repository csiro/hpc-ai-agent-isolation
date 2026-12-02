# HPC namespace isolation for AI agents

This suite provides an **opt-in, unprivileged sandbox for AI agents on CSIRO's
HPC systems**. User and mount namespaces restrict filesystem access while
preserving normal HPC software and controlled Slurm submission.

By default, HOME is read-only except for `.cache`; private SSH keys are hidden,
and SSH-family and most state-changing Slurm commands are blocked. Policies can
make selected paths read-only, writable or hidden. Protected Slurm jobs recreate
the policy on compute nodes; reviewed blessed scripts provide deliberate
exceptions. Scoped job cancellation is optional.

This is defence in depth, not an exhaustive security boundary. It does not
isolate networking or all same-user processes, remove the user's scheduler
authority, or filter secrets. Supplementary groups are not preserved on the
tested CSIRO platform. See the [security model and limitations](docs/DESIGN.md).

## Quick start

### 1. Install and configure a policy

Requirements: Bash, Python 3.6 or later, Linux user/mount namespaces and Slurm.
There are no third-party Python dependencies.

Install on a persistent path visible from the compute nodes. For example:

```bash
./install.sh --shared /absolute/PREFIX
```

On CSIRO, a shared project allocation beneath `/datasets` is recommended.
See [INSTALL.md](INSTALL.md) for peer verification, mirrored installations,
updates and testing.

Create a reviewed `PREFIX/policy-files/project.conf` using the installed
`example.conf` as a syntax reference (only `QUIET=yes` is active by default). Use literal absolute paths.
Before submitting jobs, create a private, compute-visible spool directory and
configure both `SBATCH_SPOOL_DIR` and RW access to it. See
[policy setup](INSTALL.md#configure-the-policy).

**Give the agent appropriate HPC instructions before use.** Review and apply
the relevant portable, site-specific and isolation instructions from
`PREFIX/namespace-isolation-suite/AGENTS-instructions/`. They are unofficial
baselines, not a replacement for current administrator or organisational rules.
See [agent-instruction setup](docs/AGENT-INSTRUCTIONS.md) for project files and
Claude Science project instructions.

### 2. Choose how the agent connects

**Mode 1: the agent runs on your computer.** Use a dedicated scoped SSH key
with a server-fixed forced command:

```text
/absolute/PREFIX/namespace-isolation-suite/namespace-ssh-entrypoint --policy-file /absolute/PREFIX/policy-files/project.conf
```

Configure the key with OpenSSH `restrict` and a separate client alias following
the [scoped SSH guide](docs/MODE1-SSH.md). Keep the suite, policy files and blessed
scripts protected from agent modification.

For Claude Science on CSIRO, use `SITE_INIT=csiro-login`. The client must add
`bash -lc` to commands that need the CSIRO module environment; the observed SDK
job-submission path already does this. See the
[Claude Science setup guide](docs/CLAUDE-SCIENCE.md) for its writable scratch
directory, shell setup and verification.

**Mode 2: the agent runs on HPC.** Log in normally and run it in the foreground:

```bash
/absolute/PREFIX/namespace-isolation-suite/namespace-isolation.sh \
    --policy-file /absolute/PREFIX/policy-files/project.conf \
    -- <agent-command>
```

Mode 2 keeps your current environment and working directory; policy-file
`SITE_INIT` and `WORKDIR` are ignored. Do not forward a general-purpose SSH agent.
Enable SSH, `srun`, or blessed exceptions only for workflows that need them.

### 3. Verify the installation

Run local checks, then the applicable HPC tests in
[INSTALL.md](INSTALL.md#verify-the-installation). Slurm tests submit real jobs.
Also verify a small job through the actual agent client.

## Files and documentation

| Path | Purpose |
| --- | --- |
| [`INSTALL.md`](INSTALL.md) | Essential installation, policy setup, updates and verification. |
| [`AGENTS-instructions/`](AGENTS-instructions/) | Portable HPC, site, isolation, and client-specific instructions for agents. |
| [`ssh-policies/`](ssh-policies/) | Policy syntax reference and examples. |
| [`blessed-job-scripts/`](blessed-job-scripts/) | Reviewed exception scripts and their on-demand usage companions. |
| [`docs/MODE1-SSH.md`](docs/MODE1-SSH.md) | Scoped SSH keys, client aliases and fixed policies. |
| [`docs/CLAUDE-SCIENCE.md`](docs/CLAUDE-SCIENCE.md) | Claude Science setup and troubleshooting. |
| [`docs/CLAUDE-SCIENCE-OPERATIONS.md`](docs/CLAUDE-SCIENCE-OPERATIONS.md) | On-demand troubleshooting reference for Claude Science agents. |
| [`docs/AGENT-INSTRUCTIONS.md`](docs/AGENT-INSTRUCTIONS.md) | Deploying agent instructions in either mode. |
| [`docs/REFERENCE.md`](docs/REFERENCE.md) | Options, filesystem rules, Slurm streams/cancellation, diagnostics and tests. |
| [`docs/DESIGN.md`](docs/DESIGN.md) | Architecture, environment replay, security limits and comparison with Husk. |
| [`docs/CSIRO-HPC.md`](docs/CSIRO-HPC.md) | Site initialization, filesystem recipes, quotas and cross-cluster procedures. |
| [`docs/BLESSED-POLICY-BLOCKS.md`](docs/BLESSED-POLICY-BLOCKS.md) | Filesystem checks and isolated subtasks within blessed scripts. |
| [`docs/NETWORK-ISOLATION.md`](docs/NETWORK-ISOLATION.md) | Deferred network-isolation design. |

## Support and Maintenance

There is no intention to provide support, perform ongoing maintenance, or accept
external commits to this project.

## License

Distributed under the BSD 3-Clause License. See [`LICENSE`](LICENSE) for more information.

See [Limitations](docs/DESIGN.md#limitations)
for the suite's security limitations and operating assumptions.
