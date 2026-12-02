#!/usr/bin/env bash
set -euo pipefail

# Install the namespace-isolation suite either once on a filesystem shared by
# Petrichor/Virga, or as matching core installations at the same absolute path
# on both clusters. Active blessed scripts and reusable isolation policy files live
# beside the core suite and are never overwritten by an update.

SELF="$(readlink -f -- "${BASH_SOURCE[0]}")"
SOURCE_DIR="$(dirname -- "$SELF")"
MODE=""
PREFIX=""
PEER=""

usage() {
    cat <<'USAGE'
Usage:
  install.sh --shared PREFIX [--peer HOST]
  install.sh --mirrored PREFIX [--peer HOST]

Modes:
  --shared PREFIX
      Recommended for cross-cluster use. Install one copy under a persistent
      filesystem that is visible at the same absolute path on Petrichor and
      Virga (normally a user/project allocation under /datasets). If --peer is
      supplied, verify that the installed core is visible there with the same
      checksum manifest.

  --mirrored PREFIX
      Install the core suite locally and create/update a matching core at the
      same absolute PREFIX on the peer cluster over SSH. Existing active
      blessed scripts and isolation policy files are preserved independently on each
      cluster. If --peer is omitted on CSIRO Petrichor/Virga, a peer login host
      is selected from the local hostname.

Options:
  --peer HOST    Peer SSH host/alias to use for verification or mirroring.
  -h, --help     Show this help.

Installed layout:
  PREFIX/namespace-isolation-suite/                 isolation code (managed by this installer)
  PREFIX/namespace-isolation-suite/AGENTS-instructions/ bundled agent-use guidance
  PREFIX/blessed-job-scripts/   active reviewed blessed wrappers (user-managed)
  PREFIX/policy-files/              reusable Mode 1 / Mode 2 policy files (user-managed)

Updates replace only PREFIX/namespace-isolation-suite. Existing files in blessed-job-scripts/ and
Policy files under policy-files/ are never overwritten. The example and CSIRO quota blessed wrappers and the
commented policy-file reference are copied only when missing. Updates are serialized
with a cooperative PREFIX/.install.lock directory acquired by atomic mkdir; a
second installer aborts rather than racing it.
USAGE
}

while (($#)); do
    case "$1" in
        --shared)
            (($# >= 2)) || { echo "ERROR: --shared requires PREFIX" >&2; exit 2; }
            [[ -z "$MODE" ]] || { echo "ERROR: choose only one install mode" >&2; exit 2; }
            MODE=shared
            PREFIX="$2"
            shift 2
            ;;
        --mirrored)
            (($# >= 2)) || { echo "ERROR: --mirrored requires PREFIX" >&2; exit 2; }
            [[ -z "$MODE" ]] || { echo "ERROR: choose only one install mode" >&2; exit 2; }
            MODE=mirrored
            PREFIX="$2"
            shift 2
            ;;
        --peer)
            (($# >= 2)) || { echo "ERROR: --peer requires HOST" >&2; exit 2; }
            PEER="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

[[ -n "$MODE" && -n "$PREFIX" ]] || { usage >&2; exit 2; }
[[ "$PREFIX" = /* ]] || { echo "ERROR: PREFIX must be an absolute path" >&2; exit 2; }
[[ "$PREFIX" != / ]] || { echo "ERROR: refusing to use / as PREFIX" >&2; exit 2; }

# Keep remote quoting and diagnostics unsurprising. Ordinary HPC installation
# paths should not need control characters.
if [[ "$PREFIX" =~ [[:space:]] ]]; then
    echo "ERROR: PREFIX must not contain whitespace" >&2
    exit 2
fi
if [[ "$PEER" =~ [[:space:]] ]]; then
    echo "ERROR: peer name must not contain whitespace" >&2
    exit 2
fi

for cmd in bash tar find sort xargs sha256sum mktemp readlink awk; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: required command not found: $cmd" >&2; exit 1; }
done

required=(
    namespace-policy-run namespace-policy
    nsi_sbatch_options.py nsi_job_streams.py nsi_cancel.py namespace-scancel
    namespace-isolation.sh namespace-policy-file.sh namespace-sbatch namespace-sbatch-helper.py
    namespace-job-launcher blessed-job-launcher namespace-ssh-entrypoint
    namespace-ssh-command ssh-site/csiro-bash-env
    AGENTS-instructions/AGENTS-hpc-general.md AGENTS-instructions/AGENTS-hpc-csiro.md
    AGENTS-instructions/AGENTS-hpc-sensitive-information.md
    AGENTS-instructions/AGENTS-claude-science.md
    docs/CLAUDE-SCIENCE-OPERATIONS.md
    AGENTS-instructions/AGENTS-hpc-isolation.md README.md
    docs/BLESSED-POLICY-BLOCKS.md docs/MODE1-SSH.md docs/CLAUDE-SCIENCE.md docs/AGENT-INSTRUCTIONS.md docs/REFERENCE.md docs/DESIGN.md docs/CSIRO-HPC.md docs/NETWORK-ISOLATION.md blessed-job-scripts/SKILL-blessed-job-example.md blessed-job-scripts/SKILL-blessed-job-quota.md blessed-job-scripts/blessed-job-example.sh blessed-job-scripts/blessed-job-quota.sh
    ssh-policies/csiro-my-project.conf.example ssh-policies/example.conf
)
for rel in "${required[@]}"; do
    [[ -e "$SOURCE_DIR/$rel" ]] || { echo "ERROR: incomplete source tree; missing $rel" >&2; exit 1; }
done

host_short="$(hostname -s 2>/dev/null || hostname)"
auto_peer() {
    case "$host_short" in
        petrichor*) echo virga-i1 ;;
        virga*|g[0-9]*|rviz?-[0-9]*|dgx*) echo petrichor-i1 ;;
        *) return 1 ;;
    esac
}

if [[ "$MODE" == mirrored && -z "$PEER" ]]; then
    PEER="$(auto_peer || true)"
    [[ -n "$PEER" ]] || {
        echo "ERROR: cannot infer peer from hostname '$host_short'; use --peer HOST" >&2
        exit 2
    }
fi

if [[ "$MODE" == shared && "$PREFIX" != /datasets/* ]]; then
    echo "WARNING: shared mode PREFIX is not beneath /datasets: $PREFIX" >&2
    echo "         Ensure it is persistent and visible at the same path on both clusters." >&2
fi

umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/nsi-install.XXXXXX")"
LOCAL_LOCK_ACQUIRED=0
REMOTE_LOCK_ACQUIRED=0
local_lock_dir="$PREFIX/.install.lock"
remote_lock_dir="$PREFIX/.install.lock"

cleanup() {
    local rc=$?

    if (( REMOTE_LOCK_ACQUIRED )); then
        local qlock
        printf -v qlock '%q' "$remote_lock_dir"
        if ! ssh -o BatchMode=yes "$PEER" "rm -rf -- $qlock" >/dev/null 2>&1; then
            echo "WARNING: could not remove peer installer lock: $PEER:$remote_lock_dir" >&2
            echo "         Verify no installer is active before removing that stale lock manually." >&2
        fi
        REMOTE_LOCK_ACQUIRED=0
    fi

    if (( LOCAL_LOCK_ACQUIRED )); then
        rm -rf -- "$local_lock_dir" 2>/dev/null || true
        LOCAL_LOCK_ACQUIRED=0
    fi

    rm -rf -- "$work"
    return "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

payload="$work/namespace-isolation-suite"
mkdir -p -- "$payload"

# Copy the source tree without VCS/cache artefacts. The install script itself is
# deliberately included so an installed suite can update/reinstall itself.
tar -C "$SOURCE_DIR" \
    --exclude='.git' --exclude='__pycache__' --exclude='*.pyc' --exclude='*.pyo' \
    -cf - . | tar -C "$payload" -xf -

# Content manifest used to verify staged and mirrored core installations.
(
    cd -- "$payload"
    find . -type f ! -name '.install-manifest.sha256' -print0 \
        | sort -z \
        | xargs -0 sha256sum > .install-manifest.sha256
    sha256sum -c .install-manifest.sha256 >/dev/null
)
manifest_digest="$(sha256sum "$payload/.install-manifest.sha256" | awk '{print $1}')"

token="${UID:-$(id -u)}.$$.$RANDOM"
local_stage="$PREFIX/.namespace-isolation-suite.stage.$token"
local_backup="$PREFIX/.namespace-isolation-suite.backup.$token"

prepare_prefix_local() {
    if [[ -L "$PREFIX" ]]; then
        echo "ERROR: PREFIX must not be a symlink: $PREFIX" >&2
        return 1
    fi
    mkdir -p -- "$PREFIX"
    [[ -d "$PREFIX" && -w "$PREFIX" ]] || {
        echo "ERROR: PREFIX is not a writable directory: $PREFIX" >&2
        return 1
    }
}

show_lock_owner_local() {
    local line
    [[ -r "$local_lock_dir/owner" ]] || return 0
    while IFS= read -r line; do
        printf '         %s\n' "$line" >&2
    done < "$local_lock_dir/owner"
}

acquire_local_lock() {
    if ! mkdir -- "$local_lock_dir" 2>/dev/null; then
        echo "ERROR: installer lock already exists: $local_lock_dir" >&2
        show_lock_owner_local
        echo "       Another installer may be active. If the lock is stale, verify that" >&2
        echo "       no installer is running before removing it manually." >&2
        return 1
    fi
    LOCAL_LOCK_ACQUIRED=1
    {
        printf 'host=%s\n' "$host_short"
        printf 'pid=%s\n' "$$"
        printf 'mode=%s\n' "$MODE"
        printf 'token=%s\n' "$token"
    } > "$local_lock_dir/owner"
}

stage_local() {
    rm -rf -- "$local_stage"
    mkdir -p -- "$local_stage"
    tar -C "$payload" -cf - . | tar -C "$local_stage" -xf -
    ( cd -- "$local_stage" && sha256sum -c .install-manifest.sha256 >/dev/null )
}

seed_local_user_dirs() {
    mkdir -p -- "$PREFIX/blessed-job-scripts" "$PREFIX/policy-files"
    chmod 700 "$PREFIX/blessed-job-scripts" "$PREFIX/policy-files" 2>/dev/null || true
    if [[ ! -e "$PREFIX/blessed-job-scripts/blessed-job-example.sh" ]]; then
        cp -p -- "$PREFIX/namespace-isolation-suite/blessed-job-scripts/blessed-job-example.sh" \
            "$PREFIX/blessed-job-scripts/blessed-job-example.sh"
    fi
    if [[ ! -e "$PREFIX/blessed-job-scripts/blessed-job-quota.sh" ]]; then
        cp -p -- "$PREFIX/namespace-isolation-suite/blessed-job-scripts/blessed-job-quota.sh" "$PREFIX/blessed-job-scripts/blessed-job-quota.sh"
    fi
    for companion in SKILL-blessed-job-example.md SKILL-blessed-job-quota.md; do
        if [[ ! -e "$PREFIX/blessed-job-scripts/$companion" ]]; then
            cp -p -- "$PREFIX/namespace-isolation-suite/blessed-job-scripts/$companion" "$PREFIX/blessed-job-scripts/$companion"
        fi
    done
    if [[ ! -e "$PREFIX/policy-files/example.conf" ]]; then
        cp -p -- "$PREFIX/namespace-isolation-suite/ssh-policies/example.conf" \
            "$PREFIX/policy-files/example.conf"
        chmod 600 "$PREFIX/policy-files/example.conf" 2>/dev/null || true
    fi
}

commit_local() {
    rm -rf -- "$local_backup"
    if [[ -e "$PREFIX/namespace-isolation-suite" || -L "$PREFIX/namespace-isolation-suite" ]]; then
        [[ -d "$PREFIX/namespace-isolation-suite" && ! -L "$PREFIX/namespace-isolation-suite" ]] || {
            echo "ERROR: existing PREFIX/namespace-isolation-suite is not a normal directory" >&2
            return 1
        }
        mv -- "$PREFIX/namespace-isolation-suite" "$local_backup"
    fi
    if ! mv -- "$local_stage" "$PREFIX/namespace-isolation-suite"; then
        [[ -d "$local_backup" ]] && mv -- "$local_backup" "$PREFIX/namespace-isolation-suite" || true
        return 1
    fi
    if ! seed_local_user_dirs; then
        rm -rf -- "$PREFIX/namespace-isolation-suite"
        [[ -d "$local_backup" ]] && mv -- "$local_backup" "$PREFIX/namespace-isolation-suite" || true
        return 1
    fi
}

finalize_local() {
    rm -rf -- "$local_backup"
}

rollback_local() {
    rm -rf -- "$PREFIX/namespace-isolation-suite"
    if [[ -d "$local_backup" ]]; then
        mv -- "$local_backup" "$PREFIX/namespace-isolation-suite"
    fi
    rm -rf -- "$local_stage"
}

q() { printf '%q' "$1"; }

remote_preflight() {
    local qp
    qp="$(q "$PREFIX")"
    ssh -o BatchMode=yes "$PEER" "bash -c 'set -e; p=\$1; if [[ -L \"\$p\" ]]; then echo \"ERROR: remote PREFIX is a symlink: \$p\" >&2; exit 1; fi; mkdir -p -- \"\$p\"; [[ -d \"\$p\" && -w \"\$p\" ]]; command -v tar >/dev/null; command -v sha256sum >/dev/null' _ $qp"
}

acquire_remote_lock() {
    local qlock qhost qpid qmode qtoken
    qlock="$(q "$remote_lock_dir")"
    qhost="$(q "$host_short")"
    qpid="$(q "$$")"
    qmode="$(q "$MODE")"
    qtoken="$(q "$token")"

    ssh -o BatchMode=yes "$PEER" "bash -s -- $qlock $qhost $qpid $qmode $qtoken" <<'REMOTE_LOCK'
set -euo pipefail
lock="$1"
owner_host="$2"
owner_pid="$3"
owner_mode="$4"
owner_token="$5"

if ! mkdir -- "$lock" 2>/dev/null; then
    echo "ERROR: peer installer lock already exists: $lock" >&2
    if [[ -r "$lock/owner" ]]; then
        while IFS= read -r line; do
            printf '         %s\n' "$line" >&2
        done < "$lock/owner"
    fi
    echo "       Another installer may be active. If the lock is stale, verify that" >&2
    echo "       no installer is running before removing it manually." >&2
    exit 73
fi
trap 'rm -rf -- "$lock"' ERR
{
    printf 'initiator_host=%s\n' "$owner_host"
    printf 'initiator_pid=%s\n' "$owner_pid"
    printf 'mode=%s\n' "$owner_mode"
    printf 'token=%s\n' "$owner_token"
} > "$lock/owner"
trap - ERR
REMOTE_LOCK
    REMOTE_LOCK_ACQUIRED=1
}

remote_stage_path="$PREFIX/.namespace-isolation-suite.stage.$token"
remote_backup_path="$PREFIX/.namespace-isolation-suite.backup.$token"

stage_remote() {
    local qs
    qs="$(q "$remote_stage_path")"
    ssh -o BatchMode=yes "$PEER" "rm -rf -- $qs && mkdir -p -- $qs"
    tar -C "$payload" -cf - . \
        | ssh -o BatchMode=yes "$PEER" "tar -C $qs -xf -"
    ssh -o BatchMode=yes "$PEER" "cd -- $qs && sha256sum -c .install-manifest.sha256 >/dev/null"
}

commit_remote() {
    local qp qs qb
    qp="$(q "$PREFIX")"
    qs="$(q "$remote_stage_path")"
    qb="$(q "$remote_backup_path")"
    ssh -o BatchMode=yes "$PEER" "bash -s -- $qp $qs $qb" <<'REMOTE_COMMIT'
set -euo pipefail
p="$1"
stage="$2"
backup="$3"
rm -rf -- "$backup"
had_old=0
if [[ -e "$p/namespace-isolation-suite" || -L "$p/namespace-isolation-suite" ]]; then
    [[ -d "$p/namespace-isolation-suite" && ! -L "$p/namespace-isolation-suite" ]] || { echo "ERROR: remote PREFIX/namespace-isolation-suite is not a normal directory" >&2; exit 1; }
    mv -- "$p/namespace-isolation-suite" "$backup"
    had_old=1
fi
rollback() {
    rm -rf -- "$p/namespace-isolation-suite"
    if (( had_old )) && [[ -d "$backup" ]]; then mv -- "$backup" "$p/namespace-isolation-suite"; fi
}
trap rollback ERR
mv -- "$stage" "$p/namespace-isolation-suite"
mkdir -p -- "$p/blessed-job-scripts" "$p/policy-files"
chmod 700 "$p/blessed-job-scripts" "$p/policy-files" 2>/dev/null || true
if [[ ! -e "$p/blessed-job-scripts/blessed-job-example.sh" ]]; then
    cp -p -- "$p/namespace-isolation-suite/blessed-job-scripts/blessed-job-example.sh" "$p/blessed-job-scripts/blessed-job-example.sh"
fi
if [[ ! -e "$p/blessed-job-scripts/blessed-job-quota.sh" ]]; then
    cp -p -- "$p/namespace-isolation-suite/blessed-job-scripts/blessed-job-quota.sh" "$p/blessed-job-scripts/blessed-job-quota.sh"
fi
for companion in SKILL-blessed-job-example.md SKILL-blessed-job-quota.md; do
    if [[ ! -e "$p/blessed-job-scripts/$companion" ]]; then
        cp -p -- "$p/namespace-isolation-suite/blessed-job-scripts/$companion" "$p/blessed-job-scripts/$companion"
    fi
done
if [[ ! -e "$p/policy-files/example.conf" ]]; then
    cp -p -- "$p/namespace-isolation-suite/ssh-policies/example.conf" "$p/policy-files/example.conf"
    chmod 600 "$p/policy-files/example.conf" 2>/dev/null || true
fi
trap - ERR
REMOTE_COMMIT
}

finalize_remote() {
    local qb
    qb="$(q "$remote_backup_path")"
    ssh -o BatchMode=yes "$PEER" "rm -rf -- $qb" >/dev/null
}

rollback_remote() {
    local qp qs qb
    qp="$(q "$PREFIX")"
    qs="$(q "$remote_stage_path")"
    qb="$(q "$remote_backup_path")"
    ssh -o BatchMode=yes "$PEER" "bash -s -- $qp $qs $qb" <<'REMOTE_ROLLBACK' || true
set -euo pipefail
p="$1"; stage="$2"; backup="$3"
rm -rf -- "$stage"
if [[ -d "$backup" ]]; then
    rm -rf -- "$p/namespace-isolation-suite"
    mv -- "$backup" "$p/namespace-isolation-suite"
fi
REMOTE_ROLLBACK
}

verify_remote_shared() {
    local qp remote_line remote_digest
    qp="$(q "$PREFIX")"
    remote_line="$(ssh -o BatchMode=yes "$PEER" "test -x $qp/namespace-isolation-suite/namespace-isolation.sh && sha256sum $qp/namespace-isolation-suite/.install-manifest.sha256")"
    remote_digest="${remote_line%% *}"
    [[ "$remote_digest" == "$manifest_digest" ]] || {
        echo "ERROR: peer sees a different or incomplete shared installation at $PREFIX" >&2
        return 1
    }
}

prepare_prefix_local
acquire_local_lock
stage_local

if [[ "$MODE" == shared ]]; then
    if [[ -n "$PEER" ]]; then
        command -v ssh >/dev/null 2>&1 || { echo "ERROR: ssh required for --peer verification" >&2; exit 1; }
        # Verify that the peer is reachable before changing the shared tree.
        ssh -o BatchMode=yes "$PEER" true
    fi

    commit_local
    if [[ -n "$PEER" ]]; then
        if ! verify_remote_shared; then
            rollback_local
            echo "ERROR: shared install rolled back because peer verification failed" >&2
            exit 1
        fi
    fi
    finalize_local
else
    command -v ssh >/dev/null 2>&1 || { echo "ERROR: ssh is required for mirrored mode" >&2; exit 1; }

    # Fail before changing the local core if the peer cannot be reached or
    # cannot stage the same installation.
    remote_preflight
    acquire_remote_lock
    stage_remote

    commit_local
    if ! commit_remote; then
        rollback_local
        rollback_remote
        echo "ERROR: mirrored install failed; local core was rolled back" >&2
        exit 1
    fi

    # Verify identical managed core manifests on both hosts before discarding
    # backups. A transport failure at this point is reported as an error so the
    # user can reconcile the two copies manually rather than assuming success.
    remote_line="$(ssh -o BatchMode=yes "$PEER" "sha256sum $(q "$PREFIX/namespace-isolation-suite/.install-manifest.sha256")")" || {
        echo "ERROR: peer became unreachable after commit; verify both installations manually" >&2
        exit 1
    }
    remote_digest="${remote_line%% *}"
    if [[ "$remote_digest" != "$manifest_digest" ]]; then
        rollback_local
        rollback_remote
        echo "ERROR: mirrored core checksum mismatch; attempted rollback" >&2
        exit 1
    fi

    finalize_remote
    finalize_local
fi

cat <<EOF_DONE
Installation complete.

  core suite:     $PREFIX/namespace-isolation-suite
  blessed root:   $PREFIX/blessed-job-scripts
  policy dir:     $PREFIX/policy-files
  policy example: $PREFIX/policy-files/example.conf

Use the core suite path in namespace/forced-command configuration. For example:
  $PREFIX/namespace-isolation-suite/namespace-isolation.sh --policy-file $PREFIX/policy-files/PROJECT.conf -- <agent-command>
  $PREFIX/namespace-isolation-suite/namespace-ssh-entrypoint --policy-file $PREFIX/policy-files/PROJECT.conf

Installer-managed suite invocations automatically use:
  $PREFIX/blessed-job-scripts
as the default blessed root. Override it only when needed with BLESSED_DIR in a
policy file or --blessed-dir on namespace-isolation.sh.

Existing active blessed scripts and policy files are not overwritten by installer
updates. Keep those user-managed files under version control or otherwise
synchronize/review them explicitly when using mirrored installations.
EOF_DONE

if [[ "$MODE" == shared && -z "$PEER" ]]; then
    cat >&2 <<'EOF_NOTE'
NOTE: shared installation was not checked from the other cluster. For a
cross-cluster deployment, rerun with --peer HOST or verify the same absolute
path and manifest from the peer before relying on cross-cluster jobs.
EOF_NOTE
fi
