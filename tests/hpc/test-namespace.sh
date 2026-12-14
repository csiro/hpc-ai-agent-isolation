#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ISO="$ROOT/namespace-isolation.sh"

[[ -x "$ISO" ]] || { echo "ERROR: namespace-isolation.sh is not executable" >&2; exit 1; }
[[ -d "$HOME/.cache" ]] || mkdir -p "$HOME/.cache"

TESTROOT="$(mktemp -d "$HOME/.cache/nsi-namespace-test.XXXXXX")"
BLESSED="$TESTROOT/blessed"
RW="$TESTROOT/rw"
HIDDEN="$TESTROOT/hidden"
HIDDEN_FILE="$TESTROOT/hidden-file"
HIDDEN_PARENT="$TESTROOT/hidden-parent"
HIDDEN_PARENT_RO="$HIDDEN_PARENT/work/my-project/inputs"
HIDDEN_PARENT_RW="$HIDDEN_PARENT/work/my-project/my-temp-work"
mkdir -p "$BLESSED/nested" "$RW" "$HIDDEN" \
    "$HIDDEN_PARENT_RO" "$HIDDEN_PARENT_RW" "$HIDDEN_PARENT/private"
printf 'secret\n' > "$HIDDEN/should-not-be-visible"
printf 'file-secret\n' > "$HIDDEN_FILE"
printf 'input-data\n' > "$HIDDEN_PARENT_RO/input.txt"
printf 'private-data\n' > "$HIDDEN_PARENT/private/secret.txt"

SSH_DIR="$HOME/.ssh"
CREATED_SSH_DIR=0
if [[ ! -d "$SSH_DIR" ]]; then
    mkdir -m 700 -- "$SSH_DIR"
    CREATED_SSH_DIR=1
fi
SSH_TEST_KEY="$SSH_DIR/nsi-test-private-key.$$.$RANDOM"
printf '%s\n%s\n' '-----BEGIN OPENSSH PRIVATE KEY-----' 'nsi-test-not-a-real-key' > "$SSH_TEST_KEY"
chmod 600 "$SSH_TEST_KEY"

cleanup() {
    rm -f -- "$SSH_TEST_KEY" 2>/dev/null || true
    if (( CREATED_SSH_DIR )); then rmdir -- "$SSH_DIR" 2>/dev/null || true; fi
    rm -rf -- "$TESTROOT"
}
trap cleanup EXIT

# Direct/nested writable exceptions inside trusted trees must be rejected.
if "$ISO" --blessed-dir "$BLESSED" --rw "$ROOT/skills" -- true >/dev/null 2>&1; then
    echo "FAIL: --rw inside suite trusted tree was accepted" >&2
    exit 1
fi
echo "ok: --rw inside suite trusted tree is rejected"

if "$ISO" --blessed-dir "$BLESSED" --rw "$BLESSED/nested" -- true >/dev/null 2>&1; then
    echo "FAIL: --rw inside blessed trusted tree was accepted" >&2
    exit 1
fi
echo "ok: --rw inside blessed trusted tree is rejected"

if "$ISO" --blessed-dir "$BLESSED" --rw "$SSH_DIR" -- true >/dev/null 2>&1; then
    echo "FAIL: --rw inside protected SSH tree was accepted" >&2
    exit 1
fi
echo "ok: --rw inside protected SSH tree is rejected"

cat > "$TESTROOT/inside.sh" <<'INSIDE'
#!/usr/bin/env bash
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok: $*"; }

[[ "${NAMESPACE_ISOLATION_ACTIVE:-}" == 1 ]] || fail "active marker missing"
[[ -n "${NAMESPACE_ISOLATION_HELPER_PID:-}" ]] || fail "helper PID missing"
[[ -n "${NAMESPACE_ISOLATION_BLESSED_DIR:-}" ]] || fail "blessed dir variable missing"
[[ -n "${NAMESPACE_ISOLATION_SKILLS_DIR:-}" ]] || fail "skills dir variable missing"

# HOME should be read-only except standard exceptions.
probe="$HOME/.nsi-home-write-$$"
if touch "$probe" 2>/dev/null; then
    rm -f -- "$probe"
    fail "HOME root unexpectedly writable"
fi
ok "HOME root is read-only"

probe="$HOME/.cache/.nsi-cache-write-$$"
touch "$probe" || fail ".cache should be writable"
rm -f -- "$probe"
ok ".cache is writable"

for home_tree in .local .config .apptainer; do
    if [[ -d "$HOME/$home_tree" ]]; then
        probe="$HOME/$home_tree/.nsi-home-tree-write-$$"
        if touch "$probe" 2>"$NSI_TESTROOT/${home_tree#.}.err"; then
            rm -f -- "$probe"
            fail "$home_tree unexpectedly writable by default"
        fi
    fi
done
ok ".local/.config/.apptainer remain read-only by default"

probe="$NSI_TEST_RW/write-test"
touch "$probe" || fail "explicit --rw path is not writable"
rm -f -- "$probe"
ok "explicit --rw works"

[[ ! -e "$NSI_TEST_HIDDEN/should-not-be-visible" ]] || fail "hidden directory content remains visible"
if touch "$NSI_TEST_HIDDEN/write-test" 2>"$NSI_TESTROOT/hidden.err"; then
    fail "hidden directory unexpectedly writable"
fi
grep -qi 'read-only file system' "$NSI_TESTROOT/hidden.err" \
    || fail "hidden write did not report read-only filesystem"
ok "hidden directory is empty and read-only"

# --hide must work for individual files too.
[[ -e "$NSI_TEST_HIDDEN_FILE" ]] || fail "hidden file mount point disappeared"
[[ ! -s "$NSI_TEST_HIDDEN_FILE" ]] || fail "hidden file content remains visible"
if ( printf x > "$NSI_TEST_HIDDEN_FILE" ) 2>"$NSI_TESTROOT/hidden-file.err"; then
    fail "hidden file unexpectedly writable"
fi
grep -qi 'read-only file system' "$NSI_TESTROOT/hidden-file.err" \
    || fail "hidden file write did not report read-only filesystem"
ok "individual file hiding is read-only"

# The file mask comes from a private tmpfs with all three restrictions.
mask_options="$(findmnt -n -T "$NSI_TEST_HIDDEN_FILE" -o VFS-OPTIONS)"
for flag in nosuid nodev noexec; do
    [[ ",$mask_options," == *",$flag,"* ]] || fail "file mask lost $flag: $mask_options"
done
ok "bind remount preserves nosuid, nodev and noexec"

# A hidden parent may selectively re-expose explicit RO/RW descendants.
[[ -f "$NSI_TEST_HIDDEN_PARENT_RO/input.txt" ]] || fail "RO exception beneath hidden parent is not visible"
[[ ! -e "$NSI_TEST_HIDDEN_PARENT/private/secret.txt" ]] || fail "non-allowlisted hidden-parent content is visible"
if touch "$NSI_TEST_HIDDEN_PARENT_RO/should-fail" 2>"$NSI_TESTROOT/hidden-parent-ro.err"; then
    rm -f -- "$NSI_TEST_HIDDEN_PARENT_RO/should-fail"
    fail "RO exception beneath hidden parent is writable"
fi
touch "$NSI_TEST_HIDDEN_PARENT_RW/write-test" || fail "RW exception beneath hidden parent is not writable"
rm -f -- "$NSI_TEST_HIDDEN_PARENT_RW/write-test"
ok "hidden parent exposes only explicit RO/RW descendants"

# SSH metadata is force-read-only and private keys are masked by default.
if touch "$HOME/.ssh/.nsi-write-$$" 2>"$NSI_TESTROOT/ssh.err"; then
    rm -f -- "$HOME/.ssh/.nsi-write-$$"
    fail ".ssh unexpectedly writable"
fi
[[ ! -s "$NSI_TEST_SSH_KEY" ]] || fail "private SSH key content remains visible"
ok ".ssh is read-only and private keys are hidden by default"

# Entire suite and active blessed root are trusted read-only trees.
if touch "$NAMESPACE_ISOLATION_SKILLS_DIR/.nsi-write-$$" 2>/dev/null; then
    rm -f -- "$NAMESPACE_ISOLATION_SKILLS_DIR/.nsi-write-$$"
    fail "skills tree unexpectedly writable"
fi
if touch "$NAMESPACE_ISOLATION_BLESSED_DIR/.nsi-write-$$" 2>/dev/null; then
    rm -f -- "$NAMESPACE_ISOLATION_BLESSED_DIR/.nsi-write-$$"
    fail "blessed tree unexpectedly writable"
fi
suite_dir=$(dirname -- "$NAMESPACE_ISOLATION_SKILLS_DIR")
if touch "$suite_dir/.nsi-write-$$" 2>/dev/null; then
    rm -f -- "$suite_dir/.nsi-write-$$"
    fail "suite tree unexpectedly writable"
fi
ok "trusted suite and blessed trees are read-only"

# Recursive invocation must be a no-op, including ignoring invalid new policy.
"$NSI_ISO" --policy-file /definitely/not/readable.conf \
    --rw /definitely/does/not/exist --hide /also/not/here -- \
    bash -c '[[ "$NAMESPACE_ISOLATION_ACTIVE" == 1 ]]' \
    || fail "recursive isolation was not idempotent"
ok "recursive isolation is a no-op"

# Slurm state-changing clients should not be executable if present in the active installation.
for cmd in scancel scontrol salloc sacctmgr scrontab strigger sview sattach sbcast scrun srun; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    if [[ -n "$p" && -x "$p" ]]; then
        fail "$cmd remains executable"
    fi
done
ok "mutating/interactive Slurm CLIs are blocked"

for cmd in squeue sinfo sacct sstat sprio sreport sshare; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -z "$p" || -x "$p" ]] || fail "read-only Slurm command $cmd was masked"
done
ok "read-only Slurm CLIs remain available when installed"

for cmd in ssh scp sftp ssh-agent; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    if [[ -n "$p" && -x "$p" ]]; then
        fail "$cmd remains executable"
    fi
done
ok "SSH-family commands are blocked"

# Helper should not expose its root mount namespace through /proc.
hp="$NAMESPACE_ISOLATION_HELPER_PID"
if ( cd "/proc/$hp/root" ) 2>/dev/null; then
    fail "helper /proc root is reachable"
fi
ok "helper /proc root is inaccessible"

echo "namespace integration test: PASS"
INSIDE
chmod 0755 "$TESTROOT/inside.sh"

# Deliberately make a broad parent of the suite writable if possible. The suite
# itself must still be overlaid read-only. Avoid / or HOME as an accidental
# giant writable exception; only do this when the suite parent is a sensible
# existing subdirectory beneath HOME or another user path.
SUITE_PARENT="$(dirname -- "$ROOT")"
args=(
    --rw "$RW"
    --hide "$HIDDEN"
    --hide "$HIDDEN_FILE"
    --hide "$HIDDEN_PARENT"
    --ro "$HIDDEN_PARENT_RO"
    --rw "$HIDDEN_PARENT_RW"
    --blessed-dir "$BLESSED"
)
if [[ "$SUITE_PARENT" != / && "$SUITE_PARENT" != "$HOME" && -w "$SUITE_PARENT" ]]; then
    args+=(--rw "$SUITE_PARENT")
fi

export NSI_TESTROOT="$TESTROOT"
export NSI_TEST_RW="$RW"
export NSI_TEST_HIDDEN="$HIDDEN"
export NSI_TEST_HIDDEN_FILE="$HIDDEN_FILE"
export NSI_TEST_HIDDEN_PARENT="$HIDDEN_PARENT"
export NSI_TEST_HIDDEN_PARENT_RO="$HIDDEN_PARENT_RO"
export NSI_TEST_HIDDEN_PARENT_RW="$HIDDEN_PARENT_RW"
export NSI_TEST_SSH_KEY="$SSH_TEST_KEY"
export NSI_ISO="$ISO"

POLICY_LOG="$TESTROOT/namespace-policy.log"
"$ISO" "${args[@]}" -- "$TESTROOT/inside.sh" 2> >(tee "$POLICY_LOG" >&2)

# Explicit RO/RW exceptions beneath a hidden parent are mounted later while
# the allow-listed hidden view is constructed. They must still appear in the
# startup policy summary, just like ordinary explicit RO/RW paths.
grep -Fqx "RO    $HIDDEN_PARENT_RO" "$POLICY_LOG" || {
    echo "FAIL: hidden-parent RO exception missing from startup summary" >&2
    exit 1
}
grep -Fqx "RW    $HIDDEN_PARENT_RW" "$POLICY_LOG" || {
    echo "FAIL: hidden-parent RW exception missing from startup summary" >&2
    exit 1
}
echo "ok: hidden-parent RO/RW exceptions are reported in startup summary"

# Mode 2 should be able to reuse the same declarative policy files as forced SSH.
# SITE_INIT and WORKDIR are Mode 1-only: they must be accepted but ignored so a
# manual session keeps the caller's environment and current working directory.
MODE2_POLICY_FILE="$TESTROOT/mode2-profile.conf"
cat > "$MODE2_POLICY_FILE" <<EOF_PROFILE
SITE_INIT=csiro-fallback
WORKDIR=/definitely/mode1-only/not-used
BLESSED_DIR=$BLESSED
RW=$RW
HIDE=$HIDDEN_PARENT
RO=$HIDDEN_PARENT_RO
RW=$HIDDEN_PARENT_RW
QUIET_GROUPS=yes
EOF_PROFILE
chmod 600 "$MODE2_POLICY_FILE"
(
    cd -- "$TESTROOT"
    "$ISO" --policy-file "$MODE2_POLICY_FILE" -- bash -c '
        set -e
        expected_cwd=$1; rw=$2; parent=$3; ro=$4; wr=$5
        [[ "$PWD" == "$expected_cwd" ]] || { echo "FAIL: Mode 2 policy file WORKDIR was not ignored" >&2; exit 51; }
        touch "$rw/policy-write" && rm -f -- "$rw/policy-write"
        [[ -f "$ro/input.txt" ]] || { echo "FAIL: Mode 2 policy file RO allowlist missing" >&2; exit 52; }
        [[ ! -e "$parent/private/secret.txt" ]] || { echo "FAIL: Mode 2 policy file hidden content visible" >&2; exit 53; }
        touch "$wr/policy-write" && rm -f -- "$wr/policy-write"
    ' _ "$TESTROOT" "$RW" "$HIDDEN_PARENT" "$HIDDEN_PARENT_RO" "$HIDDEN_PARENT_RW"
)
echo "ok: Mode 2 reuses policy files and ignores SITE_INIT/WORKDIR"

# A shared-style installation may itself live beneath a hidden parent such as
# /datasets. The suite and active blessed root must remain implicit RO
# exceptions, otherwise hiding the shared filesystem would hide the launchers
# required to keep isolation in force on protected jobs.
SHARED_LIKE="$TESTROOT/shared-like"
SHARED_SUITE="$SHARED_LIKE/namespace-isolation-suite"
SHARED_BLESSED="$SHARED_LIKE/blessed-job-scripts"
mkdir -p -- "$SHARED_SUITE" "$SHARED_BLESSED"
cp -a -- "$ROOT/." "$SHARED_SUITE/"
# The installer manifest marks PREFIX/namespace-isolation-suite as installer-managed; a bare
# invocation should therefore select sibling PREFIX/blessed-job-scripts.
printf 'synthetic installer marker\n' > "$SHARED_SUITE/.install-manifest.sha256"
cp -p -- "$ROOT/blessed-job-scripts/blessed-job-example.sh" "$SHARED_BLESSED/"
"$SHARED_SUITE/namespace-isolation.sh" \
    --hide "$SHARED_LIKE" \
    -- /bin/bash -c '
        set -e
        suite="$1"; blessed="$2"
        [[ "$NAMESPACE_ISOLATION_BLESSED_DIR" == "$blessed" ]]
        [[ -x "$suite/namespace-isolation.sh" ]]
        [[ -x "$blessed/blessed-job-example.sh" ]]
        if touch "$suite/.nsi-write" 2>/dev/null; then exit 41; fi
        if touch "$blessed/.nsi-write" 2>/dev/null; then exit 42; fi
    ' _ "$SHARED_SUITE" "$SHARED_BLESSED"
echo "ok: installer-managed blessed sibling is the default and trusted trees remain visible RO beneath a hidden parent"

# An explicitly selected SSH key remains visible while .ssh itself stays RO.
first_line=$("$ISO" --blessed-dir "$BLESSED" --allow-ssh-key "$SSH_TEST_KEY" --     bash -c 'head -n 1 -- "$1"' _ "$SSH_TEST_KEY")
[[ "$first_line" == '-----BEGIN OPENSSH PRIVATE KEY-----' ]] || {
    echo "FAIL: --allow-ssh-key did not expose selected key" >&2
    exit 1
}
echo "ok: --allow-ssh-key exposes only the selected key path"

# Explicit opt-outs should leave the corresponding binaries executable when
# those binaries exist on the host. This verifies policy relaxation is narrow
# and intentional rather than silently ignored.
"$ISO" --blessed-dir "$BLESSED" --allow-srun --allow-ssh -- bash -c '
for cmd in sudo passwd; do
  for p in /usr/bin/"$cmd" /bin/"$cmd" "$(command -v "$cmd" 2>/dev/null || true)"; do
    if [[ -n "$p" && -e "$p" && -x "$p" ]]; then
      echo "FAIL: unconditional block missing for $p" >&2
      exit 1
    fi
  done
done
for cmd in srun ssh scp sftp ssh-agent; do
  p=$(command -v "$cmd" 2>/dev/null || true)
  if [[ -n "$p" && ! -x "$p" ]]; then
    echo "FAIL: explicit opt-out did not preserve executable $cmd" >&2
    exit 1
  fi
done
'
echo "ok: sudo/passwd stay blocked with Slurm/SSH opt-outs enabled"
echo "ok: --allow-srun/--allow-ssh opt-outs remain effective"

# Normal teardown should terminate the helper. The inner test writes no file,
# so obtain it with a second tiny invocation and verify after return.
PIDFILE="$TESTROOT/helper.pid"
"$ISO" --blessed-dir "$BLESSED" -- bash -c 'printf "%s\n" "$NAMESPACE_ISOLATION_HELPER_PID" > "$1"' _ "$PIDFILE"
hp=$(cat "$PIDFILE")
for _ in {1..50}; do
    kill -0 "$hp" 2>/dev/null || break
    sleep 0.02
done
if kill -0 "$hp" 2>/dev/null; then
    echo "FAIL: helper still alive after normal namespace teardown: $hp" >&2
    exit 1
fi
echo "ok: helper exits with namespace invocation"

# A policy block applies real mounts without a submission helper.
"$ISO" --no-submissions --no-default-home-rw --quiet-groups \
    --blessed-dir "$BLESSED" --hide "$HIDDEN_PARENT" \
    --ro "$HIDDEN_PARENT_RO" --rw "$HIDDEN_PARENT_RW" -- \
    bash -eu -s -- "$HIDDEN_PARENT_RO" "$HIDDEN_PARENT_RW" "$HIDDEN_PARENT/private" <<'BLOCK'
[[ -z ${NAMESPACE_ISOLATION_SBATCH_SOCKET-} ]]
cat "$1/input.txt" >/dev/null
if touch "$1/not-writable" 2>/dev/null; then exit 1; fi
[[ ! -e "$3/secret.txt" ]]
probe=$(mktemp "$2/probe.XXXXXXXX")
rm -- "$probe"
# --version is harmless if blocking has regressed.
if sbatch --version >/dev/null 2>&1; then exit 1; fi
if srun --version >/dev/null 2>&1; then exit 1; fi
BLOCK
printf '%s\n' 'ok: no-submission block enforces filesystem policy and blocks launchers'

# Simulate an accessible but empty filesystem mountpoint. Recover paths on the
# host while the first namespace is alive; its private hidden view must not grow.
MAINT="$TESTROOT/maintenance"
mkdir -p "$MAINT"
"$ISO" --no-submissions --quiet-groups --blessed-dir "$BLESSED" \
    --hide "$MAINT" --ro "$MAINT/input/deep" --rw "$MAINT/output/deep" -- \
    bash -eu -s -- "$MAINT" "$RW" <<'MAINT_BLOCK' >"$TESTROOT/maintenance.log" 2>&1 &
parent=$1; syncdir=$2
[[ ! -e "$parent/input" && ! -e "$parent/output" ]]
touch "$syncdir/maintenance-ready"
for ((i=0; i<200; i++)); do
    [[ -f "$syncdir/maintenance-recovered" ]] && break
    sleep 0.1
done
[[ -f "$syncdir/maintenance-recovered" ]]
[[ ! -e "$parent/input" && ! -e "$parent/output" ]]
MAINT_BLOCK
maintenance_pid=$!
for ((i=0; i<200; i++)); do
    [[ -f "$RW/maintenance-ready" ]] && break
    sleep 0.1
done
if [[ ! -f "$RW/maintenance-ready" ]]; then
    kill "$maintenance_pid" 2>/dev/null || true
    wait "$maintenance_pid" || true
    cat "$TESTROOT/maintenance.log" >&2
    exit 1
fi
mkdir -p "$MAINT/input/deep" "$MAINT/output/deep"
printf 'recovered\n' > "$MAINT/input/deep/data"
touch "$RW/maintenance-recovered"
wait "$maintenance_pid" || { cat "$TESTROOT/maintenance.log" >&2; exit 1; }
grep -q 'skipping unavailable RO exception' "$TESTROOT/maintenance.log"
grep -q 'skipping unavailable RW exception' "$TESTROOT/maintenance.log"
"$ISO" --no-submissions --quiet --blessed-dir "$BLESSED" \
    --hide "$MAINT" --ro "$MAINT/input/deep" --rw "$MAINT/output/deep" -- \
    bash -eu -c 'cat "$1/input/deep/data" >/dev/null; touch "$1/output/deep/result"; if touch "$1/input/deep/no" 2>/dev/null; then exit 1; fi' _ "$MAINT"
printf '%s\n' 'ok: missing exceptions stay hidden on recovery; a new session applies restored RO/RW paths'
