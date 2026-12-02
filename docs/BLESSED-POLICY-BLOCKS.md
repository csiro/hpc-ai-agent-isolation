# Filesystem checks in blessed jobs

Blessed jobs run outside the submitting sandbox. The helper embeds its literal
policy snapshot into the submitted blessed script. The blessed launcher exposes
it as `NSI_BLESSED_POLICY_B64` and supplies the absolute runner location in
`NSI_BLESSED_POLICY_RUNNER`. These replace inherited values. Old submissions
without snapshots can still run, but the runner refuses to run without metadata.

Group checks into one block:

```bash
"$NSI_BLESSED_POLICY_RUNNER" -- bash -eu -s -- "$input" "$output_dir" <<'CHECKS'
input=$1
output_dir=$2
exec 3< "$input"
exec 3<&-
probe=$(mktemp -- "$output_dir/.nsi-check.XXXXXXXX")
trap 'rm -f -- "$probe"' EXIT
CHECKS
```

The runner defaults to the launcher-provided environment value. Explicit
transport is also supported:

```bash
"$NSI_BLESSED_POLICY_RUNNER" --metadata-b64 "$NSI_BLESSED_POLICY_B64" -- command arguments...
```

No policy descriptors are inherited. Each invocation decodes the snapshot anew.
The environment/argument payload is subject to OS size limits and is not secret
or authenticated by base64. This is cooperative author guidance, not an extra
security boundary against a blessed script. Do not accept replacement metadata
from untrusted job arguments.

The runner uses `namespace-isolation.sh --no-submissions`: it starts no sbatch
helper and blocks the active installation's sbatch and srun, even if the captured
policy allowed srun. Existing Slurm CLI coverage limitations still apply. Calling
real sbatch outside the block remains possible; those jobs do not automatically
inherit this snapshot. Nested runner calls are rejected: put simple operations
in one block. No cross-job metadata propagation is supplied.

Arguments are literal; stdin/stdout/stderr and the command exit status are
preserved (signal termination maps to 128 plus signal number). Extra inherited
file descriptors are closed. Environment is retained except stale isolation
state. The working directory is re-resolved through the isolated mount view;
choose an accessible working directory before calling the runner. Shell variables
needed by the block should be passed as arguments or exported. Use no background
daemons. Namespace diagnostics go to stderr.

Put redirection inside the block: redirections surrounding the runner are opened
by the unrestricted parent shell. Standard streams may intentionally reference
files opened outside isolation and are not suitable for probing path access.

Opening an input checks actual readability, including supplementary-group
limitations. Creating a temporary file checks directory creation, not overwrite,
rename or deletion of arbitrary existing targets. These checks may have small
filesystem side effects and are not guarantees about a subsequent unrestricted
operation. Authors decide which documented exceptions require unrestricted work;
never blindly treat every failed check as permission to bypass isolation.

The snapshot preserves configuration, not filesystem contents or the suite
implementation. Keep the suite path available on compute nodes. For real checks,
run `tests/run-tests.sh hpc-namespace` on the target cluster.
