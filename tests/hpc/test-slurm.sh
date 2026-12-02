#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ISO="$ROOT/namespace-isolation.sh"

for cmd in sbatch squeue; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "SKIP: $cmd not available"; exit 0; }
done

[[ -d "$HOME/.cache" ]] || mkdir -p "$HOME/.cache"
TESTROOT="$(mktemp -d "$HOME/.cache/nsi-slurm-test.XXXXXX")"
BLESSED="$TESTROOT/blessed"
POLICYROOT="$TESTROOT/policy-root"
POLICY_RO="$POLICYROOT/work/my-project/inputs"
POLICY_RW="$POLICYROOT/work/my-project/my-temp-work"
mkdir -p "$BLESSED/nested" "$POLICY_RO" "$POLICY_RW" "$POLICYROOT/private"
printf 'input-data\n' > "$POLICY_RO/input.txt"
printf 'private-data\n' > "$POLICYROOT/private/secret.txt"

jobs=()
success=0
cleanup() {
    # We intentionally do not use scancel: the test itself verifies that agents
    # cannot. Jobs are short and should normally be gone before cleanup.
    if (( success )); then
        rm -rf -- "$TESTROOT"
    else
        echo "NOTE: preserving failed Slurm test workspace: $TESTROOT" >&2
        if ((${#jobs[@]})); then
            echo "NOTE: submitted job IDs: ${jobs[*]}" >&2
        fi
    fi
}
trap cleanup EXIT

cat > "$TESTROOT/ordinary.sh" <<'JOB'
#!/usr/bin/env bash
#SBATCH --time=00:02:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
set -euo pipefail
printf 'TYPE=protected\n'
[[ ${NSI_REPLAY_VALUE-} == 'from submission shell' ]]
[[ $(nsi_env_probe) == exported-function ]]
[[ ${SLURM_JOB_ID:?} != 999999999 ]]
[[ ${NSI_REPLAY_STARTUP-} == inside ]]
echo 'ENVIRONMENT_REPLAY=OK'
printf 'SNAPSHOT=ONE\n'
printf 'ARG1=<%s>\n' "${1-}"
printf 'ARG2=<%s>\n' "${2-}"
probe="$HOME/.nsi-protected-${SLURM_JOB_ID}"
if touch "$probe" 2>/dev/null; then
  echo 'HOME_WRITE=UNEXPECTED_SUCCESS'
  rm -f -- "$probe"
else
  echo 'HOME_WRITE=BLOCKED'
fi
probe="$HOME/.cache/.nsi-protected-${SLURM_JOB_ID}"
touch "$probe"
rm -f -- "$probe"
echo 'CACHE_WRITE=OK'
if [[ -f "$NSI_POLICY_RO/input.txt" ]]; then
  echo 'POLICY_RO_VISIBLE=YES'
else
  echo 'POLICY_RO_VISIBLE=NO'
fi
if touch "$NSI_POLICY_RO/should-fail" 2>/dev/null; then
  rm -f -- "$NSI_POLICY_RO/should-fail"
  echo 'POLICY_RO_WRITE=UNEXPECTED_SUCCESS'
else
  echo 'POLICY_RO_WRITE=BLOCKED'
fi
if touch "$NSI_POLICY_RW/write-test" 2>/dev/null; then
  rm -f -- "$NSI_POLICY_RW/write-test"
  echo 'POLICY_RW_WRITE=OK'
else
  echo 'POLICY_RW_WRITE=FAILED'
fi
if [[ -e "$NSI_POLICY_ROOT/private/secret.txt" ]]; then
  echo 'POLICY_HIDDEN=VISIBLE'
else
  echo 'POLICY_HIDDEN=HIDDEN'
fi
for cmd in scancel scontrol salloc srun ssh; do
  p=$(command -v "$cmd" 2>/dev/null || true)
  if [[ -n "$p" && -x "$p" ]]; then
    printf '%s=EXECUTABLE\n' "$cmd"
  else
    printf '%s=BLOCKED\n' "$cmd"
  fi
done
JOB
chmod 0755 "$TESTROOT/ordinary.sh"

cat > "$BLESSED/nested/blessed-job-test.sh" <<'JOB'
#!/usr/bin/env bash
#SBATCH --time=00:02:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
set -euo pipefail
printf 'TYPE=blessed\n'
[[ -z ${NSI_REPLAY_VALUE-} && -z ${NSI_REPLAY_STARTUP-} ]]
if declare -F nsi_env_probe >/dev/null; then exit 81; fi
echo 'ENVIRONMENT_REPLAY=ABSENT'
printf 'ARG1=<%s>\n' "${1-}"
printf 'ARG2=<%s>\n' "${2-}"
probe="$HOME/.nsi-blessed-${SLURM_JOB_ID}"
if touch "$probe"; then
  echo 'HOME_WRITE=OK'
  rm -f -- "$probe"
else
  echo 'HOME_WRITE=FAILED'
fi
JOB
chmod 0755 "$BLESSED/nested/blessed-job-test.sh"

cat > "$TESTROOT/nested-child.sh" <<'JOB'
#!/usr/bin/env bash
#SBATCH --time=00:02:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
set -euo pipefail
echo 'TYPE=nested-child'
[[ ${NSI_REPLAY_VALUE-} == 'from submission shell' ]]
[[ $(nsi_env_probe) == exported-function ]]
[[ ${NSI_REPLAY_STARTUP-} == inside ]]
echo 'ENVIRONMENT_REPLAY=OK'
probe="$HOME/.nsi-child-${SLURM_JOB_ID}"
if touch "$probe" 2>/dev/null; then
  echo 'HOME_WRITE=UNEXPECTED_SUCCESS'
  rm -f -- "$probe"
else
  echo 'HOME_WRITE=BLOCKED'
fi
JOB
chmod 0755 "$TESTROOT/nested-child.sh"

cat > "$TESTROOT/nested-parent.sh" <<'JOB'
#!/usr/bin/env bash
#SBATCH --time=00:02:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
set -euo pipefail
child=${1:?missing child script}
echo 'TYPE=nested-parent'
raw=$(sbatch --parsable -- "$child")
printf 'CHILD_JOB_ID=%s\n' "${raw%%;*}"
JOB
chmod 0755 "$TESTROOT/nested-parent.sh"

wait_job() {
    local job=$1
    local limit=${2:-180}
    local i
    for ((i=0; i<limit; i++)); do
        squeue -h -j "$job" 2>/dev/null | grep -q . || return 0
        sleep 1
    done
    echo "FAIL: job $job did not leave queue within ${limit}s" >&2
    return 1
}

wait_file() {
    local path=$1
    local i
    for ((i=0; i<50; i++)); do
        [[ -f "$path" ]] && return 0
        sleep 0.1
    done
    echo "FAIL: expected Slurm output missing: $path" >&2
    return 1
}

# This startup hook must execute only after the job's filesystem isolation.
cat > "$TESTROOT/workload-env.sh" <<'ENVIRONMENT'
[[ ${NAMESPACE_ISOLATION_ACTIVE-} == 1 ]] || exit 82
probe="$HOME/.nsi-replay-${SLURM_JOB_ID:-unknown}"
if touch "$probe" 2>/dev/null; then
    rm -f -- "$probe"
    echo 'FAIL: replay startup ran with writable HOME' >&2
    exit 83
fi
export NSI_REPLAY_STARTUP=inside
ENVIRONMENT

cat > "$TESTROOT/submit-inside.sh" <<'INSIDE'
#!/usr/bin/env bash
set -euo pipefail
cd "$NSI_TESTROOT"
# Set only after the host helper started, reproducing Mode 1's environment gap.
export NSI_REPLAY_VALUE='from submission shell'
nsi_env_probe() { printf exported-function; }
export -f nsi_env_probe
export BASH_ENV="$NSI_TESTROOT/workload-env.sh"
export SLURM_JOB_ID=999999999

raw=$(sbatch --parsable -- ./ordinary.sh 'argument with spaces' 'semi;colon $(not executed)')
ordinary=${raw%%;*}
printf '%s\n' "$ordinary" > ordinary.jobid
# Changing the source after sbatch returns must not change Slurm's snapshot.
sed -i 's/SNAPSHOT=ONE/SNAPSHOT=TWO/' ./ordinary.sh

raw=$(sbatch --parsable -- "$NAMESPACE_ISOLATION_BLESSED_DIR/nested/blessed-job-test.sh" \
    'argument with spaces' 'semi;colon $(not executed)')
blessed=${raw%%;*}
printf '%s\n' "$blessed" > blessed.jobid

raw=$(sbatch --parsable -- ./nested-parent.sh "$NSI_TESTROOT/nested-child.sh")
parent=${raw%%;*}
printf '%s\n' "$parent" > parent.jobid
INSIDE
chmod 0755 "$TESTROOT/submit-inside.sh"

export NSI_TESTROOT="$TESTROOT"
export NSI_POLICY_ROOT="$POLICYROOT"
export NSI_POLICY_RO="$POLICY_RO"
export NSI_POLICY_RW="$POLICY_RW"
"$ISO" \
    --rw "$TESTROOT" \
    --sbatch-spool-dir "$TESTROOT" \
    --hide "$POLICYROOT" \
    --ro "$POLICY_RO" \
    --rw "$POLICY_RW" \
    --blessed-dir "$BLESSED" \
    -- "$TESTROOT/submit-inside.sh"

ordinary=$(cat "$TESTROOT/ordinary.jobid")
blessed=$(cat "$TESTROOT/blessed.jobid")
parent=$(cat "$TESTROOT/parent.jobid")
jobs+=("$ordinary" "$blessed" "$parent")

wait_job "$ordinary"
wait_job "$blessed"
wait_job "$parent"

ordinary_out="$TESTROOT/slurm-${ordinary}.out"
blessed_out="$TESTROOT/slurm-${blessed}.out"
parent_out="$TESTROOT/slurm-${parent}.out"

for f in "$ordinary_out" "$blessed_out" "$parent_out"; do
    wait_file "$f"
done

grep -q '^ENVIRONMENT_REPLAY=OK$' "$ordinary_out"
grep -q '^TYPE=protected$' "$ordinary_out"
grep -q '^SNAPSHOT=ONE$' "$ordinary_out"
! grep -q '^SNAPSHOT=TWO$' "$ordinary_out"
grep -Fq 'ARG1=<argument with spaces>' "$ordinary_out"
grep -Fq 'ARG2=<semi;colon $(not executed)>' "$ordinary_out"
grep -q '^HOME_WRITE=BLOCKED$' "$ordinary_out"
grep -q '^CACHE_WRITE=OK$' "$ordinary_out"
grep -q '^POLICY_RO_VISIBLE=YES$' "$ordinary_out"
grep -q '^POLICY_RO_WRITE=BLOCKED$' "$ordinary_out"
grep -q '^POLICY_RW_WRITE=OK$' "$ordinary_out"
grep -q '^POLICY_HIDDEN=HIDDEN$' "$ordinary_out"
for cmd in scancel scontrol salloc srun ssh; do
    grep -q "^${cmd}=BLOCKED$" "$ordinary_out" || {
        echo "FAIL: protected job did not block $cmd" >&2; cat "$ordinary_out" >&2; exit 1;
    }
done
echo "ok: protected job, snapshot, policy propagation, arguments, and launch guards"

grep -q '^ENVIRONMENT_REPLAY=ABSENT$' "$blessed_out"
grep -q '^TYPE=blessed$' "$blessed_out"
grep -Fq 'ARG1=<argument with spaces>' "$blessed_out"
grep -Fq 'ARG2=<semi;colon $(not executed)>' "$blessed_out"
grep -q '^HOME_WRITE=OK$' "$blessed_out"
echo "ok: nested blessed path bypass and argument preservation"

grep -q '^TYPE=nested-parent$' "$parent_out"
child=$(awk -F= '/^CHILD_JOB_ID=/{print $2}' "$parent_out" | tail -1)
[[ -n "$child" ]] || { echo "FAIL: nested parent did not report child job" >&2; cat "$parent_out" >&2; exit 1; }
jobs+=("$child")
wait_job "$child"
child_out="$TESTROOT/slurm-${child}.out"
wait_file "$child_out"
grep -q '^ENVIRONMENT_REPLAY=OK$' "$child_out"
grep -q '^TYPE=nested-child$' "$child_out"
grep -q '^HOME_WRITE=BLOCKED$' "$child_out"
echo "ok: nested sbatch from protected compute-node job"

echo "Slurm integration test: PASS"
success=1
