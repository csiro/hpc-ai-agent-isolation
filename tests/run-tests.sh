#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

usage() {
    cat <<'USAGE'
Usage: tests/run-tests.sh [static|unit|install|hpc-namespace|hpc-streams|hpc-scoped-cancel|hpc-slurm|hpc-ssh-entrypoint|hpc-cross-cluster|hpc|all]...

With no arguments, runs static, unit, and installer tests.

  static         syntax, permissions, expected suite layout
  unit           helper/transform unit tests plus parent-death lifecycle test
  install        local installer layout/update smoke test
  hpc-namespace  real unshare/mount policy smoke test on the HPC login node
  hpc-streams    real mount-policy stream checks and blessed descriptor handoff
  hpc-scoped-cancel  one delayed Slurm job; cross-session scope checks and cancellation
  hpc-slurm      real Slurm protected/blessed/nested submission tests
  hpc-ssh-entrypoint  forced-SSH entrypoint and hostile-environment test
  hpc-cross-cluster  optional Petrichor/Virga protected cross-cluster test
  hpc            all HPC integration tests
  all            static + unit + install + hpc

HPC tests are intentionally non-destructive. Ordinary tests use temporary
directories under $HOME/.cache and clean them on success/failure. Slurm tests
submit short jobs and require the suite to be on a path visible from compute
nodes. The cross-cluster test uses the installation prefix, or an explicit
NSI_CROSS_CLUSTER_WORKDIR, so its output path is visible on the destination.

The cross-cluster test skips unless the relevant partition is supplied through
NSI_GPU_PARTITION (Petrichor -> Virga) or NSI_CPU_PARTITION (Virga -> Petrichor).
Set NSI_CROSS_CLUSTER_GPU_CHECK=yes to request a GPU on the Virga-bound test and
run nvidia-smi; NSI_GPU_GRES defaults to gpu:1.
USAGE
}

run_one() {
    case "$1" in
        static)        "$HERE/test-static.sh"; "$HERE/test-policy-file.sh" ;;
        unit)
            python3 "$HERE/test-streams-cancel.py"
            python3 "$HERE/test-environment.py"
            python3 "$HERE/test-blessed-quota.py"
            python3 "$HERE/test-missing-exceptions.py"
            python3 "$HERE/test-mount-order.py"
            python3 "$HERE/test-account-commands.py"
            python3 "$HERE/test-quiet.py"
            python3 "$HERE/test-policy-report.py"
            python3 "$HERE/test-site-modes.py"
            python3 "$HERE/test-sdk-compat.py"
            python3 "$HERE/test-policy-run.py"
            python3 "$HERE/unit/test-helper.py"
            "$HERE/test-helper-lifecycle.sh"
            ;;
        install)       "$HERE/test-install.sh" ;;
        hpc-namespace) "$HERE/hpc/test-namespace.sh" ;;
        hpc-streams) "$HERE/hpc/test-streams.sh" ;;
        hpc-scoped-cancel) "$HERE/hpc/test-scoped-cancel.sh" ;;
        hpc-slurm)     "$HERE/hpc/test-slurm.sh" ;;
        hpc-ssh-entrypoint) "$HERE/hpc/test-ssh-entrypoint.sh" ;;
        hpc-cross-cluster) "$HERE/hpc/test-cross-cluster.sh" ;;
        hpc)
            "$HERE/hpc/test-namespace.sh"
            "$HERE/hpc/test-slurm.sh"
            "$HERE/hpc/test-ssh-entrypoint.sh"
            "$HERE/hpc/test-cross-cluster.sh"
            ;;
        all)
            "$HERE/test-static.sh"
            "$HERE/test-policy-file.sh"
            python3 "$HERE/test-streams-cancel.py"
            python3 "$HERE/test-environment.py"
            python3 "$HERE/test-blessed-quota.py"
            python3 "$HERE/test-missing-exceptions.py"
            python3 "$HERE/test-mount-order.py"
            python3 "$HERE/test-account-commands.py"
            python3 "$HERE/test-quiet.py"
            python3 "$HERE/test-policy-report.py"
            python3 "$HERE/test-site-modes.py"
            python3 "$HERE/test-sdk-compat.py"
            python3 "$HERE/test-policy-run.py"
            python3 "$HERE/unit/test-helper.py"
            "$HERE/test-helper-lifecycle.sh"
            "$HERE/test-install.sh"
            "$HERE/hpc/test-namespace.sh"
            "$HERE/hpc/test-slurm.sh"
            "$HERE/hpc/test-ssh-entrypoint.sh"
            "$HERE/hpc/test-cross-cluster.sh"
            ;;
        -h|--help) usage ;;
        *) echo "unknown test set: $1" >&2; usage >&2; return 2 ;;
    esac
}

if (($# == 0)); then
    set -- static unit install
fi

for t in "$@"; do
    printf '\n== %s ==\n' "$t"
    run_one "$t"
done
