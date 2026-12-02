#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fail=0

ok()   { printf 'ok   %s\n' "$*"; }
bad()  { printf 'FAIL %s\n' "$*" >&2; fail=1; }

required=(
    namespace-policy-run
    namespace-policy
    nsi_sbatch_options.py nsi_job_streams.py nsi_job_environment.py nsi_cancel.py
    namespace-isolation.sh
    namespace-policy-file.sh
    namespace-ssh-entrypoint
    namespace-ssh-command
    ssh-site/csiro-bash-env
    namespace-sbatch
    namespace-scancel
    namespace-sbatch-helper.py
    namespace-job-launcher
    blessed-job-launcher
    AGENTS-instructions/AGENTS-hpc-general.md
    AGENTS-instructions/AGENTS-hpc-sensitive-information.md
    AGENTS-instructions/AGENTS-claude-science.md
    docs/CLAUDE-SCIENCE-OPERATIONS.md
    AGENTS-instructions/AGENTS-hpc-csiro.md
    AGENTS-instructions/AGENTS-hpc-isolation.md
    README.md
    docs/MODE1-SSH.md
    docs/CLAUDE-SCIENCE.md
    docs/AGENT-INSTRUCTIONS.md
    docs/REFERENCE.md
    docs/DESIGN.md
    docs/CSIRO-HPC.md
    docs/NETWORK-ISOLATION.md
    INSTALL.md
    install.sh
    requirements.txt
    blessed-job-scripts/blessed-job-example.sh
    blessed-job-scripts/blessed-job-quota.sh
    skills/blessed-job-example/SKILL.md
    ssh-policies/csiro-my-project.conf.example
    ssh-policies/example.conf
)

for rel in "${required[@]}"; do
    [[ -f "$ROOT/$rel" ]] && ok "present: $rel" || bad "missing: $rel"
done

for rel in namespace-scancel tests/hpc/test-streams.sh tests/hpc/test-scoped-cancel.sh install.sh namespace-isolation.sh namespace-ssh-entrypoint namespace-ssh-command namespace-sbatch namespace-sbatch-helper.py \
           namespace-job-launcher blessed-job-launcher \
           blessed-job-scripts/blessed-job-example.sh \
           tests/run-tests.sh tests/test-static.sh tests/test-install.sh tests/test-helper-lifecycle.sh tests/hpc/test-namespace.sh tests/hpc/test-slurm.sh tests/hpc/test-ssh-entrypoint.sh tests/hpc/test-cross-cluster.sh; do
    [[ -x "$ROOT/$rel" ]] && ok "executable: $rel" || bad "not executable: $rel"
done

for f in \
    "$ROOT/install.sh" \
    "$ROOT/namespace-isolation.sh" \
    "$ROOT/namespace-policy-file.sh" \
    "$ROOT/namespace-ssh-entrypoint" \
    "$ROOT/namespace-ssh-command" \
    "$ROOT/ssh-site/csiro-bash-env" \
    "$ROOT/blessed-job-scripts/blessed-job-quota.sh" \
    "$ROOT/blessed-job-scripts/blessed-job-example.sh" \
    "$ROOT/tests/run-tests.sh" \
    "$ROOT/tests/test-static.sh" \
    "$ROOT/tests/test-install.sh" \
    "$ROOT/tests/test-helper-lifecycle.sh" \
    "$ROOT/tests/hpc/test-namespace.sh" \
    "$ROOT/tests/hpc/test-slurm.sh" \
    "$ROOT/tests/hpc/test-ssh-entrypoint.sh" \
    "$ROOT/tests/hpc/test-streams.sh" \
    "$ROOT/tests/hpc/test-scoped-cancel.sh" \
    "$ROOT/tests/hpc/test-cross-cluster.sh"; do
    if bash -n "$f"; then
        ok "bash syntax: ${f#$ROOT/}"
    else
        bad "bash syntax: ${f#$ROOT/}"
    fi
done

for f in \
    "$ROOT/namespace-sbatch" \
    "$ROOT/namespace-sbatch-helper.py" \
    "$ROOT/namespace-job-launcher" \
    "$ROOT/blessed-job-launcher" \
    "$ROOT/namespace-scancel" \
    "$ROOT/nsi_sbatch_options.py" \
    "$ROOT/nsi_job_streams.py" \
    "$ROOT/nsi_cancel.py" \
    "$ROOT/tests/test-streams-cancel.py" \
    "$ROOT/tests/unit/test-helper.py"; do
    if python3 -m py_compile "$f"; then
        ok "python syntax: ${f#$ROOT/}"
    else
        bad "python syntax: ${f#$ROOT/}"
    fi
done

# Security-policy invariants that are easy to regress accidentally.
grep -q 'bind_ro "$SUITE_DIR"' "$ROOT/namespace-isolation.sh" \
    && ok 'entire suite rebound read-only' \
    || bad 'suite read-only bind missing'
grep -q 'bind_ro "$BLESSED_DIR"' "$ROOT/namespace-isolation.sh" \
    && ok 'active blessed root rebound read-only' \
    || bad 'blessed-root read-only bind missing'
grep -q 'bind_ro "$SSH_DIR"' "$ROOT/namespace-isolation.sh" \
    && ok 'SSH directory rebound read-only' \
    || bad 'SSH-directory read-only bind missing'
grep -q -- '--allow-ssh-key' "$ROOT/namespace-isolation.sh" \
    && ok 'SSH-key allowlist option present' \
    || bad 'SSH-key allowlist option missing'
grep -q 'bind_hide_path' "$ROOT/namespace-isolation.sh" \
    && ok 'file/directory hide helper present' \
    || bad 'file/directory hide helper missing'
grep -q 'bind_hidden_file' "$ROOT/namespace-isolation.sh" \
    && ok 'hidden files use regular-file masks' \
    || bad 'hidden-file regular mask helper missing'
if sed -n '/^bind_hide_path()/,/^}/p' "$ROOT/namespace-isolation.sh" | grep -Fq 'mount --bind /dev/null'; then
    bad 'hidden-file masking still binds /dev/null'
else
    ok 'hidden-file masking avoids /dev/null'
fi
grep -q -- '--policy-file FILE' "$ROOT/namespace-isolation.sh" \
    && grep -Fq 'load_policy_file' "$ROOT/namespace-isolation.sh" \
    && ok 'Mode 2 reusable policy-file option present' \
    || bad 'Mode 2 reusable policy-file support missing'
if grep -q -- '--profile' "$ROOT/namespace-isolation.sh" "$ROOT/namespace-ssh-entrypoint"; then
    bad 'obsolete --profile option still present in runtime scripts'
else
    ok 'runtime scripts expose only --policy-file'
fi
grep -Fq 'SITE_INIT and WORKDIR' "$ROOT/namespace-isolation.sh" \
    && grep -Fq 'Mode 2' "$ROOT/ssh-policies/example.conf" \
    && ok 'Mode 1-only policy-file keys documented as ignored in Mode 2' \
    || bad 'Mode 2 policy-file compatibility documentation missing'

policy_test_dir="$(mktemp -d)"
policy_test="$policy_test_dir/policy.conf"
cat > "$policy_test" <<'EOF_PROFILE_TEST'
SITE_INIT=none
WORKDIR=/mode1-only/not-required-to-exist
RW=/tmp
ALLOW_SSH=no
ALLOW_SRUN=no
EOF_PROFILE_TEST
chmod 600 "$policy_test"
if "$ROOT/namespace-isolation.sh" --policy-file "$policy_test" --help >/dev/null 2>&1; then
    ok 'Mode 2 policy-file parser accepts shared policy-file syntax'
else
    bad 'Mode 2 policy-file parser rejected valid shared policy-file syntax'
fi
printf '%s\n' 'UNKNOWN_POLICY_KEY=yes' >> "$policy_test"
if "$ROOT/namespace-isolation.sh" --policy-file "$policy_test" --help >/dev/null 2>&1; then
    bad 'Mode 2 policy-file parser accepted an unknown policy-file key'
else
    ok 'Mode 2 policy-file parser rejects unknown policy-file keys'
fi
rm -rf -- "$policy_test_dir"
grep -q -- '--ro PATH' "$ROOT/namespace-isolation.sh" \
    && ok 'read-only allowlist option present' \
    || bad 'read-only allowlist option missing'
grep -q 'bind_hidden_dir_with_exceptions' "$ROOT/namespace-isolation.sh" \
    && ok 'hidden-parent exception view helper present' \
    || bad 'hidden-parent exception view helper missing'
if sed -n '/^apply_explicit_policy() {/,/^}/p' "$ROOT/namespace-isolation.sh" \
    | grep -Fq 'suite_message "$mode    $path"'; then
    ok 'hidden-parent explicit RO/RW entries are reported'
else
    bad 'hidden-parent explicit RO/RW reporting missing'
fi
grep -Fq 'for path in "${RO_PATHS[@]}" "$SUITE_DIR" "$BLESSED_DIR"' "$ROOT/namespace-isolation.sh" \
    && ok 'trusted trees are implicit hidden-parent RO exceptions' \
    || bad 'trusted trees are not preserved beneath hidden parents'
grep -Fq 'mount -t tmpfs -o mode=0700,nosuid,nodev tmpfs "$stage"' "$ROOT/namespace-isolation.sh" \
    && ok 'hidden-view skeleton uses detachable tmpfs staging' \
    || bad 'hidden-view skeleton does not use detachable tmpfs staging'
grep -Fq 'umount -- "$anchor"' "$ROOT/namespace-isolation.sh" \
    && ok 'hidden-view source anchors torn down explicitly' \
    || bad 'hidden-view source anchors are not torn down explicitly'
if grep -Eq '^[[:space:]]*mount[[:space:]]+--rbind([[:space:]]|$)' "$ROOT/namespace-isolation.sh"; then
    bad 'hidden-view construction still uses recursive bind mounts'
else
    ok 'hidden-view construction avoids recursive bind mounts'
fi
if grep -Fq 'umount -R "$stage"' "$ROOT/namespace-isolation.sh"; then
    bad 'hidden-view cleanup still relies on umount -R'
else
    ok 'hidden-view cleanup avoids unreliable umount -R'
fi
grep -q 'NAMESPACE_ISOLATION_ACTIVE' "$ROOT/namespace-isolation.sh" \
    && ok 'recursive-isolation marker present' \
    || bad 'recursive-isolation marker missing'
if NAMESPACE_ISOLATION_HOME=/definitely/agent-controlled \
    "$ROOT/namespace-isolation.sh" --help 2>&1 | grep -q '/definitely/agent-controlled'; then
    bad 'host stage trusts incoming internal HOME state'
else
    ok 'host stage ignores incoming internal HOME state'
fi
grep -q 'PR_SET_PDEATHSIG' "$ROOT/namespace-sbatch-helper.py" \
    && ok 'helper parent-death protection present' \
    || bad 'helper parent-death protection missing'
grep -Fq 'readonly HELPER_STARTUP_TIMEOUT_SECONDS=15' "$ROOT/namespace-isolation.sh" \
    && grep -Fq 'sleep "$HELPER_STARTUP_POLL_SECONDS"' "$ROOT/namespace-isolation.sh" \
    && ok 'helper startup timeout tolerates slow shared filesystems' \
    || bad 'helper startup timeout hardening missing'
grep -q 'scancel' "$ROOT/AGENTS-instructions/AGENTS-hpc-isolation.md" \
    && ok 'isolation agent Slurm mutation rule documented' \
    || bad 'AGENTS-instructions/AGENTS-hpc-isolation.md missing Slurm mutation guidance'
grep -Fq 'cross-cluster' "$ROOT/AGENTS-instructions/AGENTS-hpc-csiro.md" \
    && grep -Fq 'destination partition' "$ROOT/AGENTS-instructions/AGENTS-hpc-csiro.md" \
    && grep -Fq 'does not necessarily allocate a GPU' "$ROOT/AGENTS-instructions/AGENTS-hpc-csiro.md" \
    && ok 'CSIRO agent cross-cluster partition/GPU guidance documented' \
    || bad 'AGENTS-instructions/AGENTS-hpc-csiro.md missing cross-cluster partition/GPU guidance'
grep -Fq 'Mode 1 has two project locations' "$ROOT/docs/AGENT-INSTRUCTIONS.md" \
    && grep -Fq 'PREFIX/namespace-isolation-suite/AGENTS-instructions/' "$ROOT/docs/AGENT-INSTRUCTIONS.md" \
    && grep -Fq 'provided as baselines. They are not official and might not be comprehensive' "$ROOT/docs/AGENT-INSTRUCTIONS.md" \
    && ok 'agent-instruction deployment guidance documented' \
    || bad 'agent-instruction deployment guidance missing'

grep -Fq 'NSI_GPU_PARTITION' "$ROOT/tests/hpc/test-cross-cluster.sh" \
    && grep -Fq 'NSI_CPU_PARTITION' "$ROOT/tests/hpc/test-cross-cluster.sh" \
    && grep -Fq 'NSI_CROSS_CLUSTER_GPU_CHECK' "$ROOT/tests/hpc/test-cross-cluster.sh" \
    && ok 'optional cross-cluster HPC test is configurable' \
    || bad 'cross-cluster HPC test configuration missing'
grep -Fq 'hpc-cross-cluster' "$ROOT/tests/run-tests.sh" \
    && ok 'cross-cluster HPC test is wired into test runner' \
    || bad 'cross-cluster HPC test missing from test runner'


# Forced-SSH entrypoint invariants.
grep -Fq 'env -i' "$ROOT/namespace-ssh-entrypoint" \
    && ok 'SSH entrypoint constructs a clean environment' \
    || bad 'SSH entrypoint does not sanitize incoming environment'
grep -Fq 'ORIGINAL_COMMAND="${SSH_ORIGINAL_COMMAND-}"' "$ROOT/namespace-ssh-entrypoint" \
    && ok 'SSH original command is isolated from policy parsing' \
    || bad 'SSH original-command handling missing'
if grep -Eq '^[[:space:]]*eval[[:space:]]' "$ROOT/namespace-ssh-entrypoint" "$ROOT/namespace-policy-file.sh"; then
    bad 'policy parsing evaluates shell code'
elif grep -Fxq 'source "$SUITE_DIR/namespace-policy-file.sh"' "$ROOT/namespace-ssh-entrypoint" \
    && grep -Fxq 'source "$SUITE_DIR/namespace-policy-file.sh"' "$ROOT/namespace-isolation.sh"; then
    ok 'both front ends source the trusted shared parser'
else
    bad 'shared parser loading missing'
fi
grep -Fq 'POLICY_ARGS+=(--ro "$POLICY_FILE_DIR")' "$ROOT/namespace-ssh-entrypoint" \
    && ok 'SSH policy directory is protected read-only in sandbox' \
    || bad 'SSH policy directory is not protected read-only'

# Mode 1 forced SSH transport must not source user login/interactive startup files.
grep -Fq '"$SSH_COMMAND" --site-init "$SITE_INIT" -- "$ORIGINAL_COMMAND"' "$ROOT/namespace-ssh-entrypoint" \
    && ok 'SSH entrypoint delegates final command after isolation' \
    || bad 'SSH entrypoint does not use protected command launcher'
grep -Fq -- '/bin/bash --noprofile --norc -c "$COMMAND_STRING"' "$ROOT/namespace-ssh-command" \
    && ok 'SSH command launcher uses clean non-login shell' \
    || bad 'SSH command launcher does not use clean non-login shell'
if grep -Eq -- '/bin/bash[[:space:]]+-l(c)?([[:space:]]|$)' "$ROOT/namespace-ssh-entrypoint" "$ROOT/namespace-ssh-command"; then
    bad 'Mode 1 SSH path reintroduced login-shell execution'
else
    ok 'Mode 1 SSH path avoids user login/interactive startup files'
fi
grep -Fq 'CSIRO_LOGIN_CHECK=/apps/scutils/etc/startup/sc.common.login' "$ROOT/namespace-ssh-entrypoint" \
    && ok 'CSIRO site login gate is preserved before isolation' \
    || bad 'CSIRO site login gate is missing'
grep -Fq 'unset BASH_ENV' "$ROOT/ssh-site/csiro-bash-env" \
    && ok 'CSIRO BASH_ENV initializer is one-shot' \
    || bad 'CSIRO BASH_ENV initializer may repeat in child shells'
grep -Fq 'module load SC slurm gcc' "$ROOT/ssh-site/csiro-bash-env" \
    && ok 'CSIRO default modules follow site aliases' \
    || bad 'CSIRO default module initialization missing'
grep -Fq 'virga*|g[0-9]*|rviz?-[0-9]*|dgx*) cluster=virga' "$ROOT/ssh-site/csiro-bash-env" \
    && ok 'CSIRO site initializer recognizes Virga hosts' \
    || bad 'CSIRO site initializer missing Virga hostname selection'
grep -Fq '[[ "$cluster" == virga ]]' "$ROOT/ssh-site/csiro-bash-env" \
    && grep -Fq 'module load cuda-driver' "$ROOT/ssh-site/csiro-bash-env" \
    && ok 'CSIRO Virga environment loads cuda-driver alias' \
    || bad 'CSIRO Virga cuda-driver initialization missing'
grep -Fq 'export MODULES_PAGER=cat' "$ROOT/ssh-site/csiro-bash-env" \
    && ok 'CSIRO non-PTY module pager disabled' \
    || bad 'CSIRO module pager protection missing'

# HOME persistence defaults: only the cache is writable automatically.
default_home_block="$(sed -n '/^DEFAULT_RW_HOME=(/,/^)/p' "$ROOT/namespace-isolation.sh")"
[[ "$default_home_block" == *'"$HOST_HOME/.cache"'* ]] \
    && [[ "$default_home_block" != *'.local'* ]] \
    && [[ "$default_home_block" != *'.config'* ]] \
    && [[ "$default_home_block" != *'.apptainer'* ]] \
    && ok 'only HOME cache is writable by default' \
    || bad 'unsafe persistent HOME tree is writable by default'

# Installer-managed suites must default to their sibling active blessed root.
grep -Fq '&& -f "$SUITE_DIR/.install-manifest.sha256"' "$ROOT/namespace-isolation.sh" \
    && grep -Fq 'DEFAULT_BLESSED_DIR="$(dirname -- "$SUITE_DIR")/blessed-job-scripts"' "$ROOT/namespace-isolation.sh" \
    && ok 'installer-managed suite defaults to sibling blessed-job root' \
    || bad 'installer-managed blessed-job default missing'

# Installer invariants.
grep -Fq 'PREFIX/namespace-isolation-suite/' "$ROOT/install.sh" \
    && grep -Fq 'PREFIX/blessed-job-scripts/' "$ROOT/install.sh" \
    && grep -Fq 'PREFIX/policy-files/' "$ROOT/install.sh" \
    && ok 'installer documents managed/user layout' \
    || bad 'installer layout guidance missing'
grep -Fq -- '-o BatchMode=yes' "$ROOT/install.sh" \
    && ok 'mirrored installer uses non-interactive peer SSH' \
    || bad 'mirrored installer does not enforce BatchMode SSH'
grep -Fq 'local_lock_dir="$PREFIX/.install.lock"' "$ROOT/install.sh" \
    && grep -Fq 'acquire_local_lock' "$ROOT/install.sh" \
    && grep -Fq 'acquire_remote_lock' "$ROOT/install.sh" \
    && ok 'installer serializes updates with per-prefix locks' \
    || bad 'installer per-prefix locking missing'
if grep -Ev '^[[:space:]]*(#|$)|^QUIET=yes$' "$ROOT/ssh-policies/example.conf" | grep -q .; then
    bad 'policy-file reference contains unexpected active directives'
else
    ok 'policy-file reference defaults only to QUIET=yes'
fi
grep -qx 'QUIET=yes' "$ROOT/ssh-policies/example.conf" \
    && ok 'example policy enables QUIET' || bad 'example policy must enable QUIET'
for key in SITE_INIT HIDE RW RO WORKDIR BLESSED_DIR NO_DEFAULT_HOME_RW QUIET_GROUPS ALLOW_SRUN ALLOW_SSH ALLOW_SSH_KEY; do
    grep -Eq "^[[:space:]]*#[[:space:]]*${key}=" "$ROOT/ssh-policies/example.conf" \
        && ok "policy-file reference documents $key" \
        || bad "policy-file reference missing $key"
done

rm -rf -- "$ROOT/__pycache__" "$ROOT/tests/unit/__pycache__" 2>/dev/null || true

(( fail == 0 )) || exit 1
