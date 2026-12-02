# Possible network-isolation extension

This note records a possible future extension to `namespace-isolation.sh`. It is intentionally **not implemented** in the current suite.

The simplest strict-network policy would add a private Linux network namespace and bring up only its loopback interface. With no veth, bridge, physical interface, route, or proxy added to that namespace, the isolated process would retain local `127.0.0.1`/`::1` communication but would have no direct IP path to the Internet, login nodes, other compute nodes, or other cluster services.

A possible user-facing option would be:

```bash
namespace-isolation.sh --no-network -- command
```

Protected Slurm jobs should inherit the same policy. Even where compute nodes already lack Internet egress, a private network namespace would also remove direct access to internal services and would prevent a straightforward SSH connection from a protected job back to a login node. Blessed jobs would continue to be explicit exceptions unless separately redesigned.

## Why this is not just `unshare --net`

The current suite starts `namespace-sbatch-helper.py` outside the sandbox and communicates with it through a Linux abstract AF_UNIX socket. Linux network namespaces isolate the abstract Unix-domain socket namespace, so a helper left in the original network namespace would no longer be reachable through the current socket after the agent enters a private network namespace.

Read-only Slurm tools such as `squeue`, `sinfo`, and `sacct` may also require network access to Slurm services. A strict network namespace would therefore either make those commands unavailable or require them to be mediated through an outside broker/helper.

Mode 2 may introduce another issue: if an agent server inside the sandbox listens on a TCP loopback port, that port belongs to the private network namespace and is not automatically reachable from the node's normal network namespace. A deliberate bridge would be required if the user's browser, an SSH tunnel, or another host-side process needs to reach that server.

Mode 1 is potentially simpler because the agent/client runs on the user's laptop and the HPC-side process may need no independent network access. The details still depend on how the agent uses SSH, port forwarding, and remote helper processes.

## Helper transport: abstract versus pathname AF_UNIX sockets

The current helper uses a Linux abstract AF_UNIX socket. Abstract sockets have several useful properties: they do not create filesystem entries, do not leave stale socket files after the final reference closes, and are convenient for generating per-invocation names. Their accessibility is not controlled by filesystem mode bits, so the helper must enforce authorization itself; the current helper does this with peer credentials. Abstract sockets are Linux-specific and, importantly for this proposal, their namespace is isolated by a network namespace.

A pathname AF_UNIX socket instead exists as a filesystem object. If its pathname is deliberately visible in both mount namespaces, it can provide an IPC bridge between processes that otherwise occupy different network namespaces. This is similar to patterns already useful on HPC systems for exposing selected host-side services to processes in restricted mount/network views.

For a future network-isolated Slurm helper, a pathname socket would therefore be a natural option. It should live in a freshly created, user-private directory. The helper should create/bind the socket before the sandbox filesystem is finalized; the directory/socket should then be visible but not writable from the sandbox. The helper should continue to authenticate peers (for example with `SO_PEERCRED`) rather than relying solely on pathname permissions.

Pathname sockets add bookkeeping that abstract sockets avoid. The server must unlink stale socket files, protect the containing directory against replacement/symlink attacks, handle pathname-length limits, and ensure the socket is visible through the intended mount namespace. These are manageable constraints, but they increase code and test surface.

An unnamed `socketpair()` is a third possibility. An already-open pair can be inherited across namespace creation without requiring a socket pathname. However, the current design needs arbitrary later descendants (for example a subsequently invoked `sbatch` wrapper) to discover and connect to the helper. Keeping and distributing a live inherited file descriptor to all such descendants would complicate FD lifetime, accidental closure/leakage, and process launching. A pathname endpoint is likely simpler for this suite.

## Possible architecture

A future strict-network mode could use the following model:

```text
original network namespace

    namespace-sbatch / Slurm broker helper
          |
          | protected pathname AF_UNIX socket
          |
----------+--------------------------------------
private agent network namespace

    agent / protected job
          |
          +-- loopback only
          +-- no direct IP route outside namespace
          +-- helper socket remains reachable through filesystem
```

The same outside broker could eventually mediate both submission and read-only Slurm queries. This would move the suite closer to Husk's fail-closed Slurm design: the agent would not need direct IP access to the scheduler for normal batch operations.

Selective external access is substantially more complex. It would require an explicit proxy/broker, destination allow-lists, or controlled namespace bridging rather than simply restoring an interface. At that point, using Anthropic Sandbox Runtime, adopting/forking Husk, or borrowing their network/broker designs may be preferable to growing this suite indefinitely.

## Relationship to Husk

Husk already treats network and scheduler isolation as first-class parts of its architecture. Its sandbox/broker model can keep scheduler connectivity outside the agent sandbox and can provide controlled network egress rather than giving the agent an ordinary host network stack.

The current isolation suite deliberately has a smaller scope: it preserves much of the existing HPC environment and primarily controls filesystem visibility, common remote-launch commands, and the normal Slurm CLI path. Adding a robust network namespace, Slurm-query broker, proxying, and server-port bridging would significantly reduce that simplicity advantage. This is a point at which adopting or forking Husk should be evaluated alongside extending this implementation.

## CSIRO considerations and experiments

Before implementing this proposal on CSIRO HPC, verify that unprivileged network namespaces are enabled and that loopback can be configured from the user namespace used by this suite. A minimal test is:

```bash
unshare --user --map-root-user --net bash -c '
    ip link set lo up
    ip addr
    ip route
'
```

Compute nodes are currently understood to have no general Internet access, but a strict network namespace would additionally remove internal network paths. Tests should therefore cover login/interactive nodes and protected compute jobs separately.

A future implementation should have integration tests proving at least that: direct external/internal IP connections are unavailable under `--no-network`; loopback communication still works; protected `sbatch` remains functional through the broker; any supported read-only Slurm queries still work; SSH back to a login node is unavailable from a protected compute job; and Mode 1/Mode 2 agent connectivity behaves as intended.

This proposal should be revisited after testing the actual Claude Science SSH/client-server behavior, because that will determine whether port forwarding or host-to-sandbox server connectivity is required.
