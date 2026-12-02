#!/usr/bin/env bash
# Submits one delayed, 30-second job; cancels only that job through a new helper.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
T=$(mktemp -d "$HOME/.cache/nsi-cancel-test.XXXXXX")
mkdir -p "$T/blessed" "$T/spool"
SCOPE=$(python3 -c 'import secrets; print(secrets.token_hex(8))')
OTHER=$(python3 -c 'import secrets; print(secrets.token_hex(8))')
# Leave artifacts on failure so user can inspect/cancel the known test job.
trap 'echo "Cancellation test artifacts: $T" >&2' EXIT
cat > "$T/job.sh" <<'JOB'
#!/bin/bash
#SBATCH --time=00:00:30
#SBATCH --nodes=1
#SBATCH --ntasks=1
printf 'short cancellation probe ran\n'
JOB
iso=("$ROOT/namespace-isolation.sh" --quiet --rw "$T" --blessed-dir "$T/blessed" --sbatch-spool-dir "$T/spool")
cd "$T"
job=$("${iso[@]}" --job-scope-id "$SCOPE" -- bash -c 'sbatch --parsable --begin=now+2minutes -- ./job.sh')
cluster_args=()
[[ "$job" != *\;* ]] || cluster_args=("--clusters=${job#*;}")
job=${job%%;*}
[[ "$job" =~ ^[0-9]+$ ]] || { echo 'FAIL: invalid job ID' >&2; exit 1; }
echo "Test job: $job"
if "${iso[@]}" --job-scope-id "$OTHER" -- scancel "${cluster_args[@]}" "$job"; then
    echo 'FAIL: out-of-scope cancellation accepted' >&2; exit 1
fi
"${iso[@]}" --job-scope-id "$SCOPE" -- scancel "${cluster_args[@]}" "$job"
echo 'ok: a new helper refuses another scope and cancels its own scope'
# A successful scancel response acknowledges the request; scheduler completion
# can be asynchronous. Do not poll repeatedly merely to wait for state change.
