# Claude Science with Mode 1 SSH

This note records the Claude Science-specific behavior observed while testing
Mode 1. It is intentionally short and may need revision as the client changes.
Generic scoped-key and forced-command setup is documented in
[`MODE1-SSH.md`](MODE1-SSH.md).

## Current tested arrangement

Claude Science can use a normal OpenSSH host alias whose dedicated key is
restricted server-side to `namespace-ssh-entrypoint`. In testing, the connection
probe succeeded with `RequestTTY no`, `ClearAllForwardings yes`, and a forced
command using a fixed policy file.

At the time of testing, Claude Science did **not** handle interactive SSH
private-key passphrase entry. A passphrase-protected scoped key should therefore
be loaded into an SSH agent before Claude Science connects. Do not remove a
key's passphrase merely to automate the connection.

OpenSSH's `ssh-agent` is the recommended default. Load the protected private
key into the agent, then use the matching OpenSSH-format public key as
`IdentityFile` together with `IdentitiesOnly yes`. The public-key `IdentityFile`
works as an identity selector only while the matching private key is available
through the agent. SSH clients that do not support this selector pattern may
instead require the corresponding passphrase-protected private key as
`IdentityFile`. Pageant can also be used when Windows OpenSSH is configured to
access it. See [`MODE1-SSH.md`](MODE1-SSH.md).

## HPC scratch directory for job tracking

When adding an SSH key to a project, Claude Science asks for an HPC scratch
directory for job tracking and bookkeeping. On CSIRO HPC, use a directory on
`/scratch3`, for example:

```text
/scratch3/user-ID/claude-science-scratch
```

Replace `user-ID` with your actual HPC account directory name. Create the
directory on the target HPC system before configuring it in Claude Science,
and add the same literal absolute path as read-write in the scoped key's
policy file under `PREFIX/policy-files/`:

```ini
RW=/scratch3/user-ID/claude-science-scratch
```

This explicit RW entry is required even when `/scratch3` is hidden by
`HIDE=/scratch3`; it exposes the selected directory through the allow-list.
Enter that same path in Claude Science so its bookkeeping and job files can be
created and updated inside isolation.

## Non-interactive login shells must be quiet

Claude Science performs an SSH probe before normal use. The probe expects its
markers on stdout and can fail if login startup emits prompts, banners, cursor
control sequences, or other unsolicited bytes.

A common failure is an unconditional shell bootstrap in `.bash_profile`, for
example:

```bash
exec env zsh -l -d +f
```

A non-interactive `bash -lc '...'` reads `.bash_profile`; an unconditional
`exec` replaces Bash before the requested command can run. If an interactive
zsh bootstrap is desired, guard it explicitly:

```bash
if [[ $- == *i* && -t 0 && -t 1 && -z ${SSH_ORIGINAL_COMMAND-} ]]; then
    exec env zsh -l -d +f
fi
```

Keep terminal UI setup out of non-interactive/login startup. In zsh, interactive
plugin managers, ZLE/vi-mode hooks, prompt setup, and cursor escape sequences
belong in `.zshrc`, not `.zprofile`. `.zprofile` should remain quiet.

Useful checks are:

```bash
bash -lc 'printf "__NSI_OK__\n"' | od -An -tx1c
zsh -l -d +f -c 'printf "__NSI_OK__\n"' | od -An -tx1c
```

A clean result contains only the bytes for `__NSI_OK__` plus newline:

```text
5f 5f 4e 53 49 5f 4f 4b 5f 5f 0a
```

Leading bytes such as `1b ...` are terminal escape sequences and are a sign
that startup is writing to stdout.

## Module environments in protected jobs

The controlled sbatch client captures the exported environment after the SDK's
submission-side `bash -lc` initialization. Protected jobs restore it after
isolation and stream setup, so exported module functions and paths can reach
the SDK's non-login workload shell without adding a login shell to every job.
Verify with one small SDK Slurm job that runs `type module`, prints `MODULEPATH`,
and runs `module list` without manually sourcing startup files. Cross-cluster
jobs may still need destination-specific initialization. See the
[environment replay discussion](DESIGN.md#protected-job-environment-replay)
for precedence, blessed-job exclusions, and strict-shell caveats.

## SSH profile checks

Before adding the host to Claude Science, inspect the effective SSH profile:

```bash
ssh -G hpc-agent-my-project
```

and make one verbose connection:

```bash
ssh -vvv -T hpc-agent-my-project 'hostname'
```

Confirm that only the scoped key is offered/accepted. Avoid broad wildcard
`Host` blocks that add identity settings to the scoped alias; explicit aliases
for ordinary logins are easier to audit. See [`MODE1-SSH.md`](MODE1-SSH.md).

If ordinary aliases or login routers cause host-key lookup collisions, a
profile-specific known-hosts file is a simple solution:

```sshconfig
UserKnownHostsFile ~/.ssh/known_hosts.d/%n
```

This keeps the scoped profile's host-key records separate without disabling
host-key verification.

## HPC agent instructions

Paste the contents of [`AGENTS-claude-science.md`](../AGENTS-instructions/AGENTS-claude-science.md)
into the project's **custom instructions** in Claude Science settings. Claude Science
does not automatically load `AGENTS.md` or `CLAUDE.md` as project instructions.
For a CSIRO Mode 1 project, also paste the applicable HPC guidance:

- `AGENTS-hpc-general.md`
- `AGENTS-hpc-csiro.md`
- `AGENTS-hpc-isolation.md`

We recommend placing [`CLAUDE-SCIENCE-OPERATIONS.md`](CLAUDE-SCIENCE-OPERATIONS.md)
in the project's `docs/` directory so the agent can consult it as needed. If you
place it elsewhere, give its location in the project instructions.

Project custom instructions are read at the start of each session in that project and
are the appropriate place for this persistent operating guidance.

Claude Science also has a **Memory** mechanism for short facts and notes that persist
across sessions. Do not use Memory as a substitute for the complete HPC instruction
set. Keeping local or remote copies of the Markdown files can still be useful for
reviewing and updating the custom instructions, but Claude Science should not be
assumed to discover or import those files automatically.

See [`AGENT-INSTRUCTIONS.md`](AGENT-INSTRUCTIONS.md) for the generic Mode 1/Mode 2
instruction model.

## Optional client-side compartmentalization

Claude Science also applies its own local sandboxing; the exact implementation
is platform/version dependent. A dedicated OS-level environment can still add
another layer of separation.

One Windows option is a dedicated unprivileged WSL distribution/account used
only for the agent. Give it only the scoped HPC credential it requires and do
not give the agent `sudo`. If the organisation uses a private certificate
bundle, copy/update that bundle in WSL whenever the authoritative bundle
changes. Windows-drive automount and Windows executable interoperability can
also be disabled if a stronger separation from the Windows host is desired.

The same principle applies on Linux or macOS: keep local agent credentials and
filesystem access narrowly scoped, and layer stronger VM/container isolation
when the consequences justify it. This client-side isolation is complementary
to, not a replacement for, the HPC forced-command policy.

## What remains to document

This file is not yet a complete Claude Science installation guide. As the
workflow stabilizes, add only client-version-specific setup that has been
verified in practice, keeping generic SSH and HPC isolation material in their
respective documents.

For the daemon that supplies `bash -lc`, select `SITE_INIT=csiro-login`.
See [CSIRO startup modes](CSIRO-HPC.md#mode-1-csiro-site-initialization).

For quieter automated submissions, set `QUIET=yes` in the scoped policy file.
This suppresses suite diagnostics while preserving errors, Slurm job IDs and
application/site output. It also follows protected compute jobs via the captured
policy. Keep SSH stdout and stderr separate when parsing `--parsable` output.

### Isolated job streams and cancellation

Configure the shared spool root described in the README before submitting jobs.
Keep Claude Science's scratch/job directory RW. The launcher preserves the SDK's
requested `slurm-%j.out` location; Slurm itself records startup spool paths.
Check normal log access with the current SDK. If setup fails before `job.sh`
runs, its log and `_status.json` may be absent: inspect the spool startup errors
and scheduler state rather than assuming the job never started. Do not create
replacement SDK state files to conceal this failure.

A fixed `JOB_SCOPE_ID` enables the controlled `scancel` command across separate
SSH sessions for the same policy. Its interface accepts explicit whole-job IDs
only; see the isolation agent instructions.
