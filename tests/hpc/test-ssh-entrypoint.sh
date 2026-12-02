#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ENTRY="$ROOT/namespace-ssh-entrypoint"

pass() { printf 'ok: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

TESTROOT="$(mktemp -d "$HOME/.cache/nsi-ssh-entry-test.XXXXXX")"
trap 'rm -rf -- "$TESTROOT"' EXIT
mkdir -p "$TESTROOT/project" "$TESTROOT/hidden" "$TESTROOT/blessed"
printf 'secret\n' > "$TESTROOT/hidden/secret.txt"
POLICY_FILE="$TESTROOT/profile.conf"
cat > "$POLICY_FILE" <<EOF_POLICY
RW=$TESTROOT/project
HIDE=$TESTROOT/hidden
WORKDIR=$TESTROOT/project
BLESSED_DIR=$TESTROOT/blessed
QUIET_GROUPS=yes
SITE_INIT=csiro-fallback
EOF_POLICY
chmod 600 "$POLICY_FILE"

# Inject variables that would be dangerous if the entrypoint trusted the SSH
# environment. The command itself also tries to escape via recursive isolation;
# both must remain constrained by the fixed server-side policy file.
export SCRATCH3DIR=/
export STOREDIR=/
export NAMESPACE_ISOLATION_HOME=/
export NAMESPACE_ISOLATION_ACTIVE=0
export SSH_ORIGINAL_COMMAND='pwd > entrypoint.cwd; touch entrypoint.ok; type module > module.type; printf "%s\n" "${MODULEPATH-}" > modulepath; printf "%s\n" "${LOADEDMODULES-}" > loadedmodules; printf "%s\n" "${SCRATCH3DIR-}" > scratch3dir; printf "%s\n" "${STOREDIR-}" > storedir; printf "%s\n" "${MODULES_PAGER-}" > modules-pager; printf "%s\n" "${CUDA_DRIVER_HOME-}" > cuda-driver-home; test -z "${BASH_ENV+x}"; if test -e "'$TESTROOT'/hidden/secret.txt"; then exit 31; fi; "'$ROOT'/namespace-isolation.sh" --rw / -- sh -c "touch recursive.ok"'

"$ENTRY" --policy-file "$POLICY_FILE"

[[ -f "$TESTROOT/project/entrypoint.ok" ]] || fail 'forced command did not execute inside project'
[[ -f "$TESTROOT/project/entrypoint.cwd" ]] || fail 'working-directory marker missing'
[[ "$(cat "$TESTROOT/project/entrypoint.cwd")" == "$TESTROOT/project" ]] || fail 'WORKDIR not applied'
[[ -f "$TESTROOT/project/recursive.ok" ]] || fail 'recursive no-op command did not execute'
[[ -f "$TESTROOT/hidden/secret.txt" ]] || fail 'hidden test source was unexpectedly altered'
[[ -s "$TESTROOT/project/module.type" ]] || fail 'module function not available in Mode 1 shell'
case "${HOSTNAME:-}" in
    virga*|g[0-9]*|rviz?-[0-9]*|dgx*) expected_cluster=virga ;;
    *)                                expected_cluster=petrichor ;;
esac
expected_module_root="/var/apps_${expected_cluster}/modules/modulefiles"
[[ -d "$expected_module_root" ]] || expected_module_root=/apps/modules/modulefiles
grep -Fq "$expected_module_root" "$TESTROOT/project/modulepath" || fail "CSIRO MODULEPATH did not select $expected_cluster module tree"
grep -Eq '(^|:)SC(:|$)' "$TESTROOT/project/loadedmodules" || fail 'SC default module not loaded'
grep -Eq '(^|:)slurm/current(:|$)' "$TESTROOT/project/loadedmodules" || fail 'Slurm default module not loaded'
grep -Eq '(^|:)gcc/[^:]+(:|$)' "$TESTROOT/project/loadedmodules" || fail 'GCC default module not loaded'
if [[ "$expected_cluster" == virga ]]; then
    grep -Eq '(^|:)cuda-driver/[^:]+(:|$)' "$TESTROOT/project/loadedmodules" || fail 'CUDA driver default module not loaded on Virga'
    [[ -n "$(cat "$TESTROOT/project/cuda-driver-home")" ]] || fail 'CUDA_DRIVER_HOME not initialized on Virga'
fi
[[ "$(cat "$TESTROOT/project/scratch3dir")" == "/scratch3/$(id -un)" ]] || fail 'SCRATCH3DIR not initialized'
[[ "$(cat "$TESTROOT/project/storedir")" == "/datastore/$(id -un)" ]] || fail 'STOREDIR not initialized'
[[ "$(cat "$TESTROOT/project/modules-pager")" == cat ]] || fail 'Modules pager not disabled for non-PTY session'
pass "forced entrypoint uses fixed policy and initializes CSIRO $expected_cluster environment"

# A missing remote command must not fall through to an interactive/login shell.
unset SSH_ORIGINAL_COMMAND
if "$ENTRY" --policy-file "$POLICY_FILE" >/dev/null 2>&1; then
    fail 'entrypoint permitted commandless interactive access'
fi
pass 'entrypoint rejects commandless interactive access'

# Parser must reject shell expansion syntax rather than evaluating it.
printf 'RW=$HOME\n' > "$POLICY_FILE"
chmod 600 "$POLICY_FILE"
if SSH_ORIGINAL_COMMAND='true' "$ENTRY" --policy-file "$POLICY_FILE" >/dev/null 2>&1; then
    fail 'policy-file parser accepted shell variable syntax'
fi
pass 'policy file rejects shell expansion syntax'

printf 'SITE_INIT=not-a-site\n' > "$POLICY_FILE"
chmod 600 "$POLICY_FILE"
if SSH_ORIGINAL_COMMAND='true' "$ENTRY" --policy-file "$POLICY_FILE" >/dev/null 2>&1; then
    fail 'policy-file parser accepted an unsupported SITE_INIT value'
fi
pass 'policy file rejects unsupported site initializer'

printf 'SSH entrypoint integration test: PASS\n'
