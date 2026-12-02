#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ISO="$ROOT/namespace-isolation.sh"

for cmd in sbatch squeue hostname mktemp; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "SKIP: $cmd not available"; exit 0; }
done

# This test is intended for an installer-managed suite.  The protected job
# re-enters the same absolute suite path on the other cluster, and the managed
# layout also provides a cross-cluster-safe sibling blessed-job root.
PREFIX="$(dirname -- "$ROOT")"
if [[ "$(basename -- "$ROOT")" != namespace-isolation-suite || ! -f "$ROOT/.install-manifest.sha256" || ! -d "$PREFIX/blessed-job-scripts" ]]; then
    echo "SKIP: hpc-cross-cluster requires an installer-managed PREFIX/namespace-isolation-suite layout"
    exit 0
fi

source_cluster="${NSI_SOURCE_CLUSTER:-}"
if [[ -z "$source_cluster" ]]; then
    host_short="$(hostname -s 2>/dev/null || hostname)"
    case "$host_short" in
        petrichor*) source_cluster=petrichor ;;
        virga*|g[0-9]*|rviz?-[0-9]*|dgx*) source_cluster=virga ;;
        *)
            echo "SKIP: cannot infer source cluster from hostname '$host_short'; set NSI_SOURCE_CLUSTER=petrichor or virga"
            exit 0
            ;;
    esac
fi

case "$source_cluster" in
    petrichor)
        target_cluster=virga
        partition="${NSI_GPU_PARTITION:-}"
        if [[ -z "$partition" ]]; then
            echo "SKIP: set NSI_GPU_PARTITION to run Petrichor -> Virga cross-cluster test"
            exit 0
        fi
        ;;
    virga)
        target_cluster=petrichor
        partition="${NSI_CPU_PARTITION:-}"
        if [[ -z "$partition" ]]; then
            echo "SKIP: set NSI_CPU_PARTITION to run Virga -> Petrichor cross-cluster test"
            exit 0
        fi
        ;;
    *)
        echo "ERROR: NSI_SOURCE_CLUSTER must be petrichor or virga" >&2
        exit 2
        ;;
esac

case "${NSI_CROSS_CLUSTER_GPU_CHECK:-no}" in
    1|yes|true|on) gpu_check=yes ;;
    0|no|false|off|'') gpu_check=no ;;
    *) echo "ERROR: NSI_CROSS_CLUSTER_GPU_CHECK must be yes/no" >&2; exit 2 ;;
esac

# A GPU check only makes sense when the destination is Virga.  It is optional:
# the basic cross-cluster test validates transport/re-isolation without assuming
# any current GPU resource syntax.
if [[ "$target_cluster" != virga ]]; then
    gpu_check=no
fi
gpu_gres="${NSI_GPU_GRES:-gpu:1}"

# Slurm stdout and the job's submission cwd need to be reachable at the same
# absolute path on the destination cluster.  For a shared installation, PREFIX
# is a convenient default.  Mirrored/non-shared installs should point this at a
# shared scratch/dataset directory explicitly.
WORKBASE="${NSI_CROSS_CLUSTER_WORKDIR:-$PREFIX}"
[[ "$WORKBASE" = /* ]] || { echo "ERROR: NSI_CROSS_CLUSTER_WORKDIR must be absolute" >&2; exit 2; }
[[ -d "$WORKBASE" && -w "$WORKBASE" ]] || {
    echo "SKIP: cross-cluster work directory is not writable: $WORKBASE" >&2
    exit 0
}

TESTROOT="$(mktemp -d "$WORKBASE/.nsi-cross-cluster-test.XXXXXX")"
jobs=()
success=0
cleanup() {
    if (( success )); then
        rm -rf -- "$TESTROOT"
    else
        echo "NOTE: preserving failed cross-cluster test workspace: $TESTROOT" >&2
        if ((${#jobs[@]})); then
            echo "NOTE: submitted job IDs: ${jobs[*]}" >&2
        fi
    fi
}
trap cleanup EXIT

cat > "$TESTROOT/cross-cluster-job.sh" <<'JOB'
#!/usr/bin/env bash
set -euo pipefail

expected_cluster=${1:?expected cluster required}
suite=${2:?suite path required}
gpu_check=${3:-no}

host_short="$(hostname -s 2>/dev/null || hostname)"
case "$host_short" in
    virga*|g[0-9]*|rviz?-[0-9]*|dgx*) actual_cluster=virga ;;
    *) actual_cluster=petrichor ;;
esac

printf 'hostname=%s\n' "$host_short"
printf 'cluster=%s\n' "$actual_cluster"
printf 'uid=%s\n' "$(id -u)"
printf 'gid=%s\n' "$(id -g)"
printf 'groups=%s\n' "$(id -G)"
printf 'active=%s\n' "${NAMESPACE_ISOLATION_ACTIVE-}"
printf 'home=%s\n' "$HOME"
printf 'suite=%s\n' "$suite"

[[ "$actual_cluster" == "$expected_cluster" ]] || {
    echo "FAIL: job landed on $actual_cluster, expected $expected_cluster" >&2
    exit 20
}
[[ "${NAMESPACE_ISOLATION_ACTIVE-}" == 1 ]] || {
    echo "FAIL: namespace isolation is not active" >&2
    exit 21
}

probe="$HOME/.nsi-cross-cluster-${SLURM_JOB_ID:-$$}"
if touch "$probe" 2>/dev/null; then
    rm -f -- "$probe"
    echo 'FAIL: HOME root is writable' >&2
    exit 22
fi
echo 'HOME root read-only: PASS'

[[ -x "$suite/namespace-isolation.sh" ]] || {
    echo "FAIL: shared/mirrored suite is not visible: $suite" >&2
    exit 23
}
if touch "$suite/.nsi-cross-cluster-${SLURM_JOB_ID:-$$}" 2>/dev/null; then
    rm -f -- "$suite/.nsi-cross-cluster-${SLURM_JOB_ID:-$$}"
    echo 'FAIL: suite is writable' >&2
    exit 24
fi
echo 'suite read-only: PASS'

blessed="$(dirname -- "$suite")/blessed-job-scripts"
[[ -d "$blessed" ]] || {
    echo "FAIL: sibling blessed-job root is unavailable: $blessed" >&2
    exit 25
}
if touch "$blessed/.nsi-cross-cluster-${SLURM_JOB_ID:-$$}" 2>/dev/null; then
    rm -f -- "$blessed/.nsi-cross-cluster-${SLURM_JOB_ID:-$$}"
    echo 'FAIL: blessed-job root is writable' >&2
    exit 26
fi
echo 'blessed-job root read-only: PASS'

ssh_path="$(command -v ssh 2>/dev/null || true)"
if [[ -n "$ssh_path" && -x "$ssh_path" ]]; then
    echo "FAIL: ssh is executable at $ssh_path" >&2
    exit 27
fi
echo 'ssh blocked: PASS'

if [[ "$gpu_check" == yes ]]; then
    command -v nvidia-smi >/dev/null 2>&1 || {
        echo 'FAIL: nvidia-smi is not available in GPU job' >&2
        exit 28
    }
    echo 'Calling nvidia-smi'
    nvidia-smi
    echo 'GPU device/driver check: PASS'
fi

echo 'cross-cluster protected job: PASS'
JOB
chmod 0755 "$TESTROOT/cross-cluster-job.sh"

cat > "$TESTROOT/submit-inside.sh" <<'INSIDE'
#!/usr/bin/env bash
set -euo pipefail
partition=${1:?partition required}
target=${2:?target cluster required}
suite=${3:?suite required}
gpu_check=${4:?gpu check required}
gpu_gres=${5:?gpu gres required}
testroot=${6:?test root required}

cd -- "$testroot"
opts=(
    --parsable
    "--partition=$partition"
    "--output=$testroot/slurm-%j.out"
    --time=00:03:00
    --nodes=1
    --ntasks=1
)
if [[ "$gpu_check" == yes ]]; then
    opts+=("--gres=$gpu_gres")
fi
raw=$(sbatch "${opts[@]}" -- ./cross-cluster-job.sh "$target" "$suite" "$gpu_check")
printf '%s\n' "${raw%%;*}" > jobid
INSIDE
chmod 0755 "$TESTROOT/submit-inside.sh"

"$ISO" --rw "$TESTROOT" --sbatch-spool-dir "$TESTROOT" -- \
    "$TESTROOT/submit-inside.sh" \
    "$partition" "$target_cluster" "$ROOT" "$gpu_check" "$gpu_gres" "$TESTROOT"

job="$(cat "$TESTROOT/jobid")"
[[ "$job" =~ ^[0-9]+$ ]] || { echo "FAIL: invalid Slurm job id: $job" >&2; exit 1; }
jobs+=("$job")

echo "submitted cross-cluster job $job: $source_cluster -> $target_cluster (partition=$partition)"
if [[ "$gpu_check" == yes ]]; then
    echo "GPU check enabled: requesting --gres=$gpu_gres"
fi

wait_job() {
    local job_id=$1
    local limit=${2:-300}
    local i
    for ((i=0; i<limit; i++)); do
        squeue -h -j "$job_id" 2>/dev/null | grep -q . || return 0
        sleep 1
    done
    echo "FAIL: job $job_id did not leave queue within ${limit}s" >&2
    return 1
}

out="$TESTROOT/slurm-${job}.out"
wait_output() {
    local path=$1
    local i
    for ((i=0; i<300; i++)); do
        if [[ -f "$path" ]]; then
            if grep -q '^cross-cluster protected job: PASS$' "$path" 2>/dev/null; then
                return 0
            fi
            if grep -q '^FAIL:' "$path" 2>/dev/null; then
                echo "FAIL: cross-cluster job reported an error" >&2
                cat "$path" >&2
                return 1
            fi
        fi
        sleep 1
    done
    echo "FAIL: completed cross-cluster output did not appear: $path" >&2
    return 1
}

wait_job "$job"
wait_output "$out"

grep -q "^cluster=${target_cluster}$" "$out"
grep -q '^active=1$' "$out"
grep -q '^HOME root read-only: PASS$' "$out"
grep -q '^suite read-only: PASS$' "$out"
grep -q '^blessed-job root read-only: PASS$' "$out"
grep -q '^ssh blocked: PASS$' "$out"
if [[ "$gpu_check" == yes ]]; then
    grep -q '^GPU device/driver check: PASS$' "$out"
fi

echo "ok: protected cross-cluster job re-isolated on $target_cluster"
if [[ "$gpu_check" == yes ]]; then
    echo 'ok: allocated GPU remained visible through nvidia-smi'
fi
echo 'Cross-cluster Slurm integration test: PASS'
success=1
