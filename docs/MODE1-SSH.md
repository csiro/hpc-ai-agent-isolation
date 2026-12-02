# Mode 1: scoped SSH access

Mode 1 is for an AI agent that runs on the user's computer and reaches the HPC
system over SSH. A dedicated SSH key is scoped on the server with an
`authorized_keys` forced command that always invokes `namespace-ssh-entrypoint`
with one fixed, server-side policy file.

The client may choose commands within that policy. It does not choose the
policy file or namespace options.

For Claude Science-specific observations and troubleshooting, see
[`CLAUDE-SCIENCE.md`](CLAUDE-SCIENCE.md).

## 1. Create a dedicated scoped key

Create a separate key for each security boundary you want to be independently
reviewable or revocable. Ed25519 is a good default when permitted by site
policy:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_hpc_agent -C "scoped HPC agent"
```

Use a passphrase. For the recommended OpenSSH setup, load the protected
private key into `ssh-agent` rather than removing the passphrase:

```bash
ssh-add ~/.ssh/id_ed25519_hpc_agent
```

Then point `IdentityFile` at the matching OpenSSH-format **public** key and use
`IdentitiesOnly yes`. The public key acts as an identity selector; the matching
private key must already be loaded into the agent for authentication to succeed.
This keeps the private key in the agent while preventing OpenSSH from trying
unrelated agent identities.

If an SSH agent is not being used, point `IdentityFile` at the protected private
key instead. Some SSH clients do not support using a public `IdentityFile` to
select a private key held by an agent. For those clients, configure the
corresponding passphrase-protected private key as `IdentityFile` instead. Where
supported, retain `IdentitiesOnly yes` so unrelated identities are not offered.
Pageant users can use the public-key selector approach when Windows OpenSSH can
access Pageant through their configured agent integration; otherwise use an
OpenSSH-compatible private key or `ssh-agent`.

PuTTYgen may export public keys in RFC 4716/SSH2 format:

```text
---- BEGIN SSH2 PUBLIC KEY ----
...
---- END SSH2 PUBLIC KEY ----
```

Convert such a file to OpenSSH's one-line public-key format before using it as
an OpenSSH `IdentityFile`:

```bash
ssh-keygen -i -m RFC4716 -f id_agent.pub > id_agent.openssh.pub
```

The result should begin with a key type such as `ssh-ed25519`.

## 2. Create a dedicated SSH client alias

Keep the scoped agent connection distinct from ordinary interactive HPC
profiles. A minimal example is:

```sshconfig
Host hpc-agent-my-project
    HostName HPC-LOGIN-HOST
    User HPC-USERNAME
    IdentityFile ~/.ssh/id_ed25519_hpc_agent.pub
    IdentitiesOnly yes
    ForwardAgent no
    ClearAllForwardings yes
    RequestTTY no
    UserKnownHostsFile ~/.ssh/known_hosts.d/%n
```

Create `~/.ssh/known_hosts.d` first. The separate known-hosts file is not
required at every site, but it is useful where aliases, login routers, or
wildcard profiles otherwise cause confusing host-key lookup collisions. `%n`
is the original logical alias supplied to `ssh`, so the scoped profile keeps a
stable host-key namespace even when `HostName` points at another name.
`HostKeyAlias` is another valid approach; do not disable host-key verification
merely to work around aliasing.

Keep identity-sensitive aliases explicit. In particular, avoid broad wildcard
`Host` blocks that set `IdentityFile` or `IdentitiesOnly` and also match the
scoped alias: OpenSSH can accumulate multiple `IdentityFile` entries from
matching blocks. Explicit ordinary-login aliases are easier to audit, for
example:

```sshconfig
Host hpc hpc-login1 hpc-login2
    User HPC-USERNAME
    IdentityFile ~/.ssh/id_ed25519_hpc_user.pub
    IdentitiesOnly yes
```

Inspect the effective scoped configuration:

```bash
ssh -G hpc-agent-my-project
```

Verify that there is only the intended `identityfile`, that
`identitiesonly yes` is active, and that forwarding/PTY settings are as
expected. A verbose test is also valuable:

```bash
ssh -vvv -T hpc-agent-my-project 'hostname'
```

The only accepted user-authentication key should be the scoped key. Do not rely
on whichever key an agent happens to offer first.

## 3. Create the fixed server-side policy file

For an installer-managed deployment, put fixed policies under:

```text
PREFIX/policy-files
```

The installer creates a `PREFIX/policy-files/example.conf` with only `QUIET=yes` active
that documents all supported keys. The same reviewed project policy file can also be reused for a manual Mode 2
session with `namespace-isolation.sh --policy-file`; Mode 2 ignores the Mode 1-only
`SITE_INIT` and `WORKDIR` entries. To create a CSIRO policy file from the supplied
template, expand the username once, under human control, and store literal
absolute paths:

```bash
sed "s/REPLACE_WITH_USERNAME/$(id -un)/g" \
    PREFIX/namespace-isolation-suite/ssh-policies/csiro-my-project.conf.example \
    > PREFIX/policy-files/my-project.conf
chmod 600 PREFIX/policy-files/my-project.conf
```

Review the file. It should contain literal paths such as `/home/user/project`
and `/datasets/...`; it should not contain `$HOME`, `$SCRATCH3DIR`, command
substitution, or other shell syntax. The entrypoint parses the policy file as data and never `source`s or `eval`s it.

For CSIRO clients that supply `bash -lc`, use `SITE_INIT=csiro-login`: it
runs the site gate before isolation and leaves environment setup to login startup.
For direct commands needing a curated module environment, use `csiro-fallback`. See [`CSIRO-HPC.md`](CSIRO-HPC.md) for site-specific notes.

## 4. Test the entrypoint before changing `authorized_keys`

Run:

```bash
PREFIX/namespace-isolation-suite/tests/run-tests.sh hpc-ssh-entrypoint
```

A simple manual test can also be made with a harmless command:

```bash
SSH_ORIGINAL_COMMAND='id; pwd' \
  PREFIX/namespace-isolation-suite/namespace-ssh-entrypoint \
  --policy-file PREFIX/policy-files/my-project.conf
```

Commandless access is intentionally rejected rather than opening an
interactive shell.

## 5. Install the forced-command key

Append the **public** key to `$HOME/.ssh/authorized_keys` with an absolute forced
command. Conceptually:

```text
restrict,command="/absolute/PREFIX/namespace-isolation-suite/namespace-ssh-entrypoint --policy-file /absolute/PREFIX/policy-files/my-project.conf" ssh-ed25519 AAAA... scoped HPC agent
```

`restrict` is the preferred starting point because it disables PTY allocation,
port forwarding, agent forwarding, X11 forwarding, and related features for
that key. Re-enable individual SSH features only after a client is shown to
require them and the effect has been tested.

Do not put `$HOME`, `$SCRATCH3DIR`, `SSH_ORIGINAL_COMMAND`, or other
client/session variables into the forced command. The policy-file path is fixed
server-side and is part of the server-side policy.

`namespace-ssh-entrypoint` discards the incoming SSH environment before
constructing the sandbox. The requested `SSH_ORIGINAL_COMMAND` is executed only
after isolation has been established. Exiting the isolated command ends the SSH
session; it does not return the client to an unrestricted shell.

## 6. Test the end-to-end connection

First test ordinary OpenSSH behavior:

```bash
ssh -T hpc-agent-my-project 'id; pwd'
```

Then test filesystem and Slurm operations appropriate to the project. If the
client uses a connection probe, run that only after ordinary OpenSSH succeeds.

If a client appears to require PTY, SFTP/SCP, forwarding, or another SSH
feature, treat the failure as evidence about its transport requirements. Do not
enable features pre-emptively.

## 7. Multiple clusters

Treat separate clusters as separate scoped SSH targets when practical. Distinct
keys and fixed policy files make each boundary independently reviewable and
revocable.

For CSIRO Petrichor and Virga, keep SSH between sandboxes blocked by default;
direct client-to-cluster aliases preserve the two policies independently.
Cross-cluster Slurm submission is supported. Prefer one persistent shared
installation so the propagated suite path exists at the same absolute path on
both clusters. See [`../INSTALL.md`](../INSTALL.md) and
[`CSIRO-HPC.md`](CSIRO-HPC.md).

## Agent instruction files

Mode 1 agents normally discover project instructions on the client computer where the
agent itself runs. Do not assume that `AGENTS.md` or related files in the remote HPC
project are discovered automatically. The suite's bundled HPC instruction files should
therefore be installed or referenced on the local side unless the agent explicitly
documents a different mechanism. See [`AGENT-INSTRUCTIONS.md`](AGENT-INSTRUCTIONS.md).

## Security boundary

Treat everything supplied by the SSH client as untrusted, including
`SSH_ORIGINAL_COMMAND`, accepted environment variables, and assumptions made by
the client about HOME or scratch paths. The forced-command pathname and fixed
policy file are server-side policy. The agent can choose commands *within* that
policy, not the policy itself.

For the startup sequence and descendant login-shell compatibility, see
[CSIRO site initialization](CSIRO-HPC.md#mode-1-csiro-site-initialization).
