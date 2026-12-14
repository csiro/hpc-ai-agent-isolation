#!/usr/bin/env bash
#
# namespace-isolation.sh
#
# Build an unprivileged user+mount namespace, apply a filesystem policy,
# replace sbatch with a controlled client, and block the most obvious
# remote/process-launch escape routes by default.
#
# Default policy:
#   $HOME                  read-only
#   explicit --ro/--rw descendants of hidden directories remain visible
#   $HOME/.cache           read-write by default (disable with --no-default-home-rw)
#   $HOME/.local           read-only unless explicitly exposed read-write
#   $HOME/.config          read-only unless explicitly exposed read-write
#   $HOME/.apptainer       read-only unless explicitly exposed read-write
#   $HOME/.ssh             read-only; private keys hidden unless allowed
#   blessed-job root       read-only; installer-managed suites default to the sibling
#                           PREFIX/blessed-job-scripts, otherwise $HOME/blessed-job-scripts
#   <suite>                 read-only (including skills and launchers)
#   sbatch                 controlled namespace-sbatch client
#   Slurm read-only queries allowed: squeue/sinfo/sacct/sstat/sprio/sreport/sshare
#   other Slurm CLI tools   blocked (srun may opt out with --allow-srun)
#   ssh/scp/sftp/ssh-agent blocked (opt out with --allow-ssh)
#
# This is intentionally pragmatic, not an exhaustive HPC security boundary.
# Site-specific remote launchers (e.g. mosh, pdsh, psexec-like tools) are not
# detected or blocked. MPI itself is not blocked.
#
# Supplementary groups:
#   The current single-GID nested user-namespace scheme does not preserve
#   supplementary groups. Access granted only through such groups may fail.
#   See README.md for future /etc/subgid / newgidmap considerations.
#
# Requirements:
#   bash, util-linux unshare/mount, python3, getent, readlink
#   companion files in the same directory:
#       namespace-sbatch
#       namespace-sbatch-helper.py
#       namespace-job-launcher
#       blessed-job-launcher
#
set -euo pipefail

###############################################################################
# Resolve our trusted companion paths before entering any new mount namespace.
###############################################################################

SELF="$(readlink -f -- "${BASH_SOURCE[0]}")"
SUITE_DIR="$(dirname -- "$SELF")"
SBATCH_CLIENT="$SUITE_DIR/namespace-sbatch"
SCANCEL_CLIENT="$SUITE_DIR/namespace-scancel"
SBATCH_HELPER="$SUITE_DIR/namespace-sbatch-helper.py"
JOB_LAUNCHER="$SUITE_DIR/namespace-job-launcher"
BLESSED_JOB_LAUNCHER="$SUITE_DIR/blessed-job-launcher"
SKILLS_DIR="$SUITE_DIR/skills"
EMPTY_DIR="/var/lib/empty"

###############################################################################
# Internal stage handling. Markers are consumed before normal option parsing.
###############################################################################

STAGE=host
case "${1:-}" in
    --namespace-outer)
        STAGE=outer
        shift
        ;;
    --namespace-inner)
        STAGE=inner
        shift
        ;;
esac

ORIGINAL_ARGS=("$@")

###############################################################################
# Identity / paths captured in the host namespace, then exported to children.
###############################################################################

if [[ "$STAGE" == host ]]; then
    # Do not trust incoming NAMESPACE_ISOLATION_* state. These variables are
    # internal transport between our own re-exec stages and may eventually be
    # reached through a forced SSH command whose client controls some environment.
    HOST_UID="$(id -u)"
    HOST_GID="$(id -g)"
    HOST_HOME="$(getent passwd "$HOST_UID" | cut -d: -f6)"
    HOST_CWD="$(pwd -P)"
    # Installer-managed layouts have the core at PREFIX/namespace-isolation-suite and the active
    # reviewed wrappers at the user-managed sibling PREFIX/blessed-job-scripts.
    # Prefer that shared/mirrored sibling automatically so protected jobs that
    # land on the other cluster do not accidentally propagate a cluster-local
    # $HOME blessed path. Manual/source-tree deployments retain the historical
    # $HOME/blessed-job-scripts fallback.
    DEFAULT_BLESSED_DIR="$HOST_HOME/blessed-job-scripts"
    if [[ "$(basename -- "$SUITE_DIR")" == namespace-isolation-suite \
          && -f "$SUITE_DIR/.install-manifest.sha256" ]]; then
        DEFAULT_BLESSED_DIR="$(dirname -- "$SUITE_DIR")/blessed-job-scripts"
    fi
    BLESSED_DIR="$DEFAULT_BLESSED_DIR"
    REAL_SBATCH=""
    REAL_SSH=""
    REAL_SCP=""
    REAL_SFTP=""
    REAL_SSH_AGENT=""
else
    HOST_UID="${NAMESPACE_ISOLATION_UID:?missing internal UID state}"
    HOST_GID="${NAMESPACE_ISOLATION_GID:?missing internal GID state}"
    HOST_HOME="${NAMESPACE_ISOLATION_HOME:?missing internal HOME state}"
    HOST_CWD="${NAMESPACE_ISOLATION_CWD:?missing internal CWD state}"
    DEFAULT_BLESSED_DIR="$HOST_HOME/blessed-job-scripts"
    if [[ "$(basename -- "$SUITE_DIR")" == namespace-isolation-suite \
          && -f "$SUITE_DIR/.install-manifest.sha256" ]]; then
        DEFAULT_BLESSED_DIR="$(dirname -- "$SUITE_DIR")/blessed-job-scripts"
    fi
    BLESSED_DIR="${NAMESPACE_ISOLATION_BLESSED_DIR:?missing internal blessed-dir state}"
    REAL_SBATCH="${NAMESPACE_ISOLATION_REAL_SBATCH:?missing internal sbatch state}"
    REAL_SSH="${NAMESPACE_ISOLATION_REAL_SSH:-}"
    REAL_SCP="${NAMESPACE_ISOLATION_REAL_SCP:-}"
    REAL_SFTP="${NAMESPACE_ISOLATION_REAL_SFTP:-}"
    REAL_SSH_AGENT="${NAMESPACE_ISOLATION_REAL_SSH_AGENT:-}"
fi
SSH_DIR="$HOST_HOME/.ssh"

###############################################################################
# User policy.
###############################################################################

RW_PATHS=()
RO_PATHS=()
HIDE_PATHS=()
ALLOW_SSH_KEYS=()
NO_DEFAULT_HOME_RW=0
ALLOW_SSH=0
ALLOW_SRUN=0
QUIET_GROUPS=0
QUIET=0
COMMAND=()

DEFAULT_RW_HOME=(
    "$HOST_HOME/.cache"
)

usage() {
    cat <<EOF_USAGE
Usage:
  $0 [options] -- command [args...]

Policy-file / filesystem options:
  --no-submissions          Disable batch/interactive Slurm launch and helper startup.
  --policy-file FILE        Load a declarative policy file using the same format as
                            Mode 1 forced SSH. In Mode 2, SITE_INIT and WORKDIR
                            are accepted but ignored; the caller's current
                            environment and working directory are preserved.
  --rw PATH                 Make PATH read-write (repeatable).
  --ro PATH                 Make PATH read-only (repeatable). Useful for
                            exposing a subtree beneath a hidden parent.
  --hide PATH               Hide a file or directory (repeatable). Explicit
                            --ro/--rw descendants remain selectively visible.
  --no-default-home-rw      Keep even the default $HOST_HOME/.cache read-only.
  --blessed-dir PATH         Directory containing trusted blessed job scripts.
                             Default: $DEFAULT_BLESSED_DIR
                             The directory is exposed read-only in the sandbox.
                             It must be a normal directory tree with no mount
                             points at or beneath it. Subdirectories are allowed.

Launch/remote-execution policy:
  --allow-srun              Do not block srun. This may allow processes to
                            execute outside this mount-namespace policy.
  --allow-ssh               Do not block ssh/scp/sftp/ssh-agent. Remote hosts
                            are outside this mount-namespace policy.
  --allow-ssh-key PATH      Keep one private key under $HOST_HOME/.ssh visible
                            (repeatable). Private SSH keys are hidden by default.

Other:
  --job-scope-id HEX         Stable scope for controlled whole-job cancellation.
  --sbatch-spool-dir PATH    Shared, policy-writable spool root; required for submissions.
  --quiet                   Suppress suite status messages and warnings; keep errors.
  --quiet-groups            Suppress the supplementary-group warning.
  -h, --help                Show this help.

Default writable HOME directory:
  $HOST_HOME/.cache

Other persistent HOME trees such as .local, .config and .apptainer remain
read-only unless explicitly exposed with --rw.

Examples:
  $0 -- bash

  $0 --policy-file /absolute/PREFIX/policy-files/project.conf -- bash

  $0 \\
      --hide /datasets \\
      --ro /datasets/work/project/inputs \\
      --rw /datasets/work/project/tmp \\
      --rw "$HOST_HOME/work" \\
      -- bash

  $0 --allow-srun --allow-ssh -- bash

Notes:
  * Slurm CLI access is fail-closed within the active Slurm bin directory:
    sbatch is controlled; squeue/sinfo/sacct/sstat/sprio/sreport/sshare are
    allowed read-only queries; other Slurm CLI tools are blocked. --allow-srun
    enables srun. JOB_SCOPE_ID enables controlled whole-job scancel.
    scontrol remains blocked entirely.
  * MPI is not explicitly blocked.
  * Site-specific launchers such as mosh/pdsh/psexec-like tools are not
    enumerated. Treat them as possible policy gaps if installed.
  * namespace-sbatch deliberately uses a simpler CLI than real sbatch when
    command-line sbatch options are needed:
        sbatch [SBATCH_OPTIONS ...] -- SCRIPT [SCRIPT_ARGS ...]
    With no sbatch CLI options, normal "sbatch SCRIPT [ARGS...]" works.
EOF_USAGE
}

# Mode 2 can reuse the same declarative policy-file format as the forced-SSH
# entrypoint. Parse the policy file only in the original host namespace and
# expand its common keys into ordinary namespace-isolation.sh CLI options. The
# outer and inner stages therefore never need to read the policy file, which may
# be hidden by the resulting filesystem policy. Protected Slurm jobs likewise
# receive the resulting literal policy rather than a policy-file pathname.
#
# SITE_INIT and WORKDIR are Mode 1 transport/session settings. They are
# syntax-checked here for policy-file compatibility but intentionally ignored in
# Mode 2: a manually started sandbox keeps the caller's current environment and
# working directory.
POLICY_FILE_EXPANDED_ARGS=()

# Only trusted suite code is sourced. Each policy is parsed once on the host.
source "$SUITE_DIR/namespace-policy-file.sh"

expand_mode2_policy_file_args() {
    local -a out=()
    local seen=0 policy_file

    while (($#)); do
        case "$1" in
            --)
                out+=("$@")
                break
                ;;
            --policy-file)
                (($# >= 2)) || { echo "ERROR: --policy-file requires a file" >&2; exit 2; }
                ((seen += 1))
                (( seen == 1 )) || { echo "ERROR: --policy-file may be specified only once" >&2; exit 2; }
                policy_file="$2"
                load_policy_file "$policy_file"
                out+=("${POLICY_FILE_EXPANDED_ARGS[@]}")
                shift 2
                ;;
            *)
                out+=("$1")
                shift
                ;;
        esac
    done

    ORIGINAL_ARGS=("${out[@]}")
}

parse_args() {
    RW_PATHS=()
    RO_PATHS=()
    HIDE_PATHS=()
    ALLOW_SSH_KEYS=()
    NO_DEFAULT_HOME_RW=0
    ALLOW_SSH=0
    ALLOW_SRUN=0
    QUIET_GROUPS=0
    QUIET=0
    NO_SUBMISSIONS=0
    SBATCH_SPOOL_DIR=""
    JOB_SCOPE_ID=""
    COMMAND=()

    while (($#)); do
        case "$1" in
            --job-scope-id)
                (($# >= 2)) && [[ "$2" =~ ^[0-9a-f]{16,64}$ ]] || { echo "ERROR: --job-scope-id requires 16-64 lowercase hex characters" >&2; exit 2; }
                JOB_SCOPE_ID="$2"
                shift 2
                ;;
            --sbatch-spool-dir)
                (($# >= 2)) && [[ "$2" = /* && "$2" != *%* ]] || { echo "ERROR: --sbatch-spool-dir requires an absolute path without %" >&2; exit 2; }
                SBATCH_SPOOL_DIR="$2"
                shift 2
                ;;
            --no-submissions)
                NO_SUBMISSIONS=1
                shift
                ;;
            --policy-file)
                (($# >= 2)) || { echo "ERROR: --policy-file requires a file" >&2; exit 2; }
                # A top-level Mode 2 invocation expands this before normal
                # parsing. If already isolated, consume it without reading or
                # applying it so recursive isolation remains a true no-op.
                shift 2
                ;;
            --rw)
                (($# >= 2)) || { echo "ERROR: --rw requires a path" >&2; exit 2; }
                RW_PATHS+=("$2")
                shift 2
                ;;
            --ro)
                (($# >= 2)) || { echo "ERROR: --ro requires a path" >&2; exit 2; }
                RO_PATHS+=("$2")
                shift 2
                ;;
            --hide)
                (($# >= 2)) || { echo "ERROR: --hide requires a path" >&2; exit 2; }
                HIDE_PATHS+=("$2")
                shift 2
                ;;
            --no-default-home-rw)
                NO_DEFAULT_HOME_RW=1
                shift
                ;;
            --blessed-dir)
                (($# >= 2)) || { echo "ERROR: --blessed-dir requires a path" >&2; exit 2; }
                # Only the host-stage parser changes the value. Later stages use
                # the canonical path exported before unshare, while still
                # consuming this option from the original argv.
                if [[ "$STAGE" == host ]]; then
                    BLESSED_DIR="$2"
                fi
                shift 2
                ;;
            --allow-ssh)
                ALLOW_SSH=1
                shift
                ;;
            --allow-ssh-key)
                (($# >= 2)) || { echo "ERROR: --allow-ssh-key requires a path" >&2; exit 2; }
                ALLOW_SSH_KEYS+=("$2")
                shift 2
                ;;
            --allow-srun)
                ALLOW_SRUN=1
                shift
                ;;
            --quiet)
                QUIET=1
                shift
                ;;
            --quiet-groups)
                QUIET_GROUPS=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            --)
                shift
                COMMAND=("$@")
                return
                ;;
            *)
                echo "ERROR: unknown option: $1" >&2
                usage >&2
                exit 2
                ;;
        esac
    done

    echo "ERROR: no command specified" >&2
    usage >&2
    exit 2
}

###############################################################################
# Validation / diagnostics.
###############################################################################

suite_message() {
    (( QUIET )) || printf '%s\n' "$*" >&2
    return 0
}

report_default_path() {
    local mode="$1" path="$2" hidden resolved hr
    [[ -d "$path" ]] || return 0
    resolved="$(readlink -f -- "$path")"
    # Default HOME/cache rules are not explicit exceptions to hidden parents.
    for hidden in "${HIDE_PATHS[@]}"; do
        hr="$(readlink -f -- "$hidden")"
        [[ "$resolved" != "$hr" && "$resolved" != "$hr"/* ]] || return 0
    done
    printf '%-5s %s\n' "$mode" "$path"
}

format_policy_report() {
    local path
    printf 'Visible filesystem rules (more specific rules take precedence):\n'
    report_default_path RO "$HOST_HOME"
    if (( ! NO_DEFAULT_HOME_RW )); then
        for path in "${DEFAULT_RW_HOME[@]}"; do report_default_path RW "$path"; done
    fi
    for path in "${RO_PATHS[@]}"; do printf 'RO    %s\n' "$path"; done
    for path in "${RW_PATHS[@]}"; do printf 'RW    %s\n' "$path"; done
    printf 'RO    %s\n' "$SUITE_DIR" "$BLESSED_DIR"
    report_default_path RO "$SSH_DIR"
    printf '\nLaunch controls:\n'
    if (( NO_SUBMISSIONS )); then
        printf 'sbatch: blocked\nscancel: blocked\nsrun: blocked\n'
    else
        printf 'sbatch: controlled wrapper\n'
        if [[ -n "$JOB_SCOPE_ID" ]]; then printf 'scancel: scoped wrapper\n'; else printf 'scancel: blocked\n'; fi
        if (( ALLOW_SRUN )); then printf 'srun: allowed\n'; else printf 'srun: blocked\n'; fi
    fi
    if (( ALLOW_SSH )); then printf 'SSH commands: allowed\n'; else printf 'SSH commands: blocked\n'; fi
    printf 'sudo/passwd: blocked (no opt-out)\n'
    if [[ -n "$SBATCH_SPOOL_DIR" ]]; then printf 'Submission spool: configured\n'; else printf 'Submission spool: not configured\n'; fi
    if (( QUIET )); then printf 'QUIET=yes\n'; else printf 'QUIET=no\n'; fi
    if (( QUIET_GROUPS )); then printf 'QUIET_GROUPS=yes\n'; else printf 'QUIET_GROUPS=no\n'; fi
    printf '\nHidden paths are omitted; this is not a path-access check.\n'
}

resolve_cmd() {
    local name="$1"
    local p
    p="$(command -v -- "$name" 2>/dev/null || true)"
    [[ -n "$p" ]] || return 1
    readlink -f -- "$p"
}

# Missing exceptions are safe only below an existing hidden directory, with no
# other exposed ancestor that could reveal the path when storage recovers.
missing_exception_is_safe() {
    local path="$1" pr hidden hr exposed er covered=0
    [[ "$path" = /* ]] || return 1
    python3 - "$path" <<'PY_MISSING'
import errno, os, sys
try:
    os.stat(sys.argv[1])
except OSError as exc:
    sys.exit(0 if exc.errno == errno.ENOENT else 1)
else:
    sys.exit(1)
PY_MISSING
    [[ $? == 0 ]] || return 1
    [[ ! -L "$path" ]] || return 1
    pr="$(readlink -m -- "$path")" || return 1
    for hidden in "${HIDE_PATHS[@]}"; do
        [[ -d "$hidden" && ! -L "$hidden" ]] || continue
        hr="$(readlink -f -- "$hidden")" || return 1
        if [[ "$pr" == "$hr"/* ]]; then covered=1; fi
    done
    (( covered )) || return 1
    for exposed in "${RO_PATHS[@]}" "${RW_PATHS[@]}" "$SUITE_DIR" "$BLESSED_DIR"; do
        er="$(readlink -m -- "$exposed")" || return 1
        # Even a currently missing exposed ancestor may return during startup.
        [[ "$pr" != "$er"/* ]] || return 1
    done
    return 0
}

validate_policy_directory() {
    local mode="$1" path="$2"
    [[ "$path" = /* ]] || { echo "ERROR: $mode path must be absolute: $path" >&2; exit 1; }
    if [[ -d "$path" ]] || missing_exception_is_safe "$path"; then return 0; fi
    echo "ERROR: $mode directory unavailable and cannot safely omit exception: $path" >&2
    exit 1
}

omit_missing_exceptions() {
    local path
    local -a active_ro=() active_rw=()
    # Validate against the full rules before changing either array.
    for path in "${RO_PATHS[@]}"; do
        if [[ -d "$path" ]]; then active_ro+=("$path")
        elif missing_exception_is_safe "$path"; then
            suite_message "WARNING: skipping unavailable RO exception: $path (hidden for this session)"
        else echo "ERROR: RO directory became unavailable: $path" >&2; exit 1; fi
    done
    for path in "${RW_PATHS[@]}"; do
        if [[ -d "$path" ]]; then active_rw+=("$path")
        elif missing_exception_is_safe "$path"; then
            suite_message "WARNING: skipping unavailable RW exception: $path (hidden for this session)"
        else echo "ERROR: RW directory became unavailable: $path" >&2; exit 1; fi
    done
    RO_PATHS=("${active_ro[@]}")
    RW_PATHS=("${active_rw[@]}")
}

validate_common() {
    local cmd path
    for cmd in unshare mount umount id getent readlink python3 find sort awk mktemp mkdir; do
        command -v "$cmd" >/dev/null 2>&1 || {
            echo "ERROR: required command not found: $cmd" >&2
            exit 1
        }
    done

    [[ -n "$HOST_HOME" && -d "$HOST_HOME" ]] || {
        echo "ERROR: cannot determine/access HOME for UID $HOST_UID" >&2
        exit 1
    }
    [[ -d "$EMPTY_DIR" ]] || {
        echo "ERROR: empty masking directory does not exist: $EMPTY_DIR" >&2
        exit 1
    }
    [[ -n "$BLESSED_DIR" && -d "$BLESSED_DIR" ]] || {
        echo "ERROR: blessed-job-scripts directory does not exist: $BLESSED_DIR" >&2
        exit 1
    }
    [[ -d "$SKILLS_DIR" ]] || {
        echo "ERROR: suite skills directory does not exist: $SKILLS_DIR" >&2
        exit 1
    }

    for path in "${RW_PATHS[@]}"; do
        validate_policy_directory RW "$path"
    done

    for path in "${RO_PATHS[@]}"; do
        validate_policy_directory RO "$path"
    done

    for path in "${HIDE_PATHS[@]}"; do
        [[ "$path" = /* ]] || { echo "ERROR: hidden path must be absolute: $path" >&2; exit 1; }
        [[ ! -L "$path" ]] || { echo "ERROR: --hide does not accept symlinks; hide the resolved file/directory instead: $path" >&2; exit 1; }
        [[ -f "$path" || -d "$path" ]] || { echo "ERROR: hidden path is not a regular file or directory: $path" >&2; exit 1; }
    done

    # Exact policy conflicts are ambiguous. Descendant exceptions beneath a
    # hidden directory are allowed, but a path cannot itself be both hidden and
    # explicitly visible, or simultaneously RO and RW.
    local a b ar br
    for a in "${RW_PATHS[@]}"; do
        ar="$(readlink -m -- "$a")"
        for b in "${RO_PATHS[@]}"; do
            br="$(readlink -m -- "$b")"
            [[ "$ar" != "$br" ]] || { echo "ERROR: path cannot be both --rw and --ro: $a" >&2; exit 1; }
        done
        for b in "${HIDE_PATHS[@]}"; do
            br="$(readlink -m -- "$b")"
            [[ "$ar" != "$br" ]] || { echo "ERROR: path cannot be both --rw and --hide: $a" >&2; exit 1; }
        done
    done
    for a in "${RO_PATHS[@]}"; do
        ar="$(readlink -m -- "$a")"
        for b in "${HIDE_PATHS[@]}"; do
            br="$(readlink -m -- "$b")"
            [[ "$ar" != "$br" ]] || { echo "ERROR: path cannot be both --ro and --hide: $a" >&2; exit 1; }
        done
    done

    local key_resolved ssh_root
    if [[ -d "$SSH_DIR" ]]; then
        ssh_root="$(readlink -f -- "$SSH_DIR")"
        for path in "${ALLOW_SSH_KEYS[@]}"; do
            [[ "$path" = /* ]] || { echo "ERROR: --allow-ssh-key path must be absolute: $path" >&2; exit 1; }
            [[ ! -L "$path" && -f "$path" ]] || { echo "ERROR: --allow-ssh-key must name a regular non-symlink file: $path" >&2; exit 1; }
            key_resolved="$(readlink -m -- "$path" 2>/dev/null || true)"
            [[ -n "$key_resolved" ]] || { echo "ERROR: cannot resolve SSH key path: $path" >&2; exit 1; }
            [[ "$key_resolved" == "$ssh_root"/* ]] || { echo "ERROR: --allow-ssh-key must be under $SSH_DIR: $path" >&2; exit 1; }
        done
    elif ((${#ALLOW_SSH_KEYS[@]})); then
        echo "ERROR: --allow-ssh-key was supplied but $SSH_DIR does not exist" >&2
        exit 1
    fi

    # Trusted trees are rebound read-only after ordinary RW exceptions.  Do
    # not permit a nested RW bind at or below either tree, because a child
    # mount can remain writable even when its parent mount is later remounted
    # read-only.  The whole suite is trusted (not only skills): the controlled
    # sbatch client and job launchers must not be writable by the agent.  A
    # broader writable parent is fine because the trusted subtree is overlaid
    # read-only below it.
    local rw_resolved trusted
    for path in "${RW_PATHS[@]}"; do
        rw_resolved="$(readlink -m -- "$path" 2>/dev/null || true)"
        [[ -n "$rw_resolved" ]] || { echo "ERROR: cannot resolve RW path: $path" >&2; exit 1; }
        for trusted in "$BLESSED_DIR" "$SUITE_DIR"; do
            if [[ "$rw_resolved" == "$trusted" || "$rw_resolved" == "$trusted"/* ]]; then
                echo "ERROR: --rw cannot target trusted read-only tree: $path" >&2
                exit 1
            fi
        done
        if [[ -d "$SSH_DIR" ]]; then
            trusted="$(readlink -f -- "$SSH_DIR")"
            if [[ "$rw_resolved" == "$trusted" || "$rw_resolved" == "$trusted"/* ]]; then
                echo "ERROR: --rw cannot target protected SSH tree: $path" >&2
                exit 1
            fi
        fi
    done

    for path in "$SELF" "$SBATCH_CLIENT" "$SBATCH_HELPER" "$JOB_LAUNCHER" "$BLESSED_JOB_LAUNCHER"; do
        [[ -f "$path" ]] || { echo "ERROR: required suite file is missing: $path" >&2; exit 1; }
    done
    [[ -x "$SBATCH_CLIENT" ]] || { echo "ERROR: not executable: $SBATCH_CLIENT" >&2; exit 1; }
    [[ -x "$SBATCH_HELPER" ]] || { echo "ERROR: not executable: $SBATCH_HELPER" >&2; exit 1; }
    [[ -x "$JOB_LAUNCHER" ]] || { echo "ERROR: not executable: $JOB_LAUNCHER" >&2; exit 1; }
    [[ -x "$BLESSED_JOB_LAUNCHER" ]] || { echo "ERROR: not executable: $BLESSED_JOB_LAUNCHER" >&2; exit 1; }
}

warn_supplementary_groups() {
    (( QUIET || QUIET_GROUPS )) && return 0

    local gid name
    local found=0
    while read -r gid; do
        [[ -n "$gid" ]] || continue
        [[ "$gid" == "$HOST_GID" ]] && continue
        if (( found == 0 )); then
            cat >&2 <<'EOF_WARN'
WARNING: supplementary groups are not preserved in this sandbox.
Access granted only through a supplementary group may therefore fail.
Dropped supplementary groups:
EOF_WARN
            found=1
        fi
        name="$(getent group "$gid" | cut -d: -f1 || true)"
        [[ -n "$name" ]] || name="?"
        printf '  %s (%s)\n' "$name" "$gid" >&2
    done < <(id -G | tr ' ' '\n')

    if (( found )); then
        echo "Use --quiet-groups to suppress this warning." >&2
        echo >&2
    fi
}

warn_relaxations() {
    (( QUIET )) && return 0
    if (( ALLOW_SRUN )); then
        echo "WARNING: --allow-srun is active; srun-launched processes may escape the filesystem policy." >&2
    fi
    if (( ALLOW_SSH )); then
        echo "WARNING: --allow-ssh is active; remote hosts are outside the filesystem policy." >&2
    fi
}

###############################################################################
# Helper lifecycle. The helper is deliberately started before unshare so it
# retains the original mount namespace and can invoke the true sbatch binary.
###############################################################################

HELPER_PID=""
HELPER_READY=""

# Helper startup can be delayed by a cold Python interpreter or a temporarily
# sluggish shared filesystem. Keep this timeout local to the trusted suite so
# an incoming agent environment cannot shorten or extend it.
readonly HELPER_STARTUP_TIMEOUT_SECONDS=15
readonly HELPER_STARTUP_POLL_SECONDS=0.05

cleanup_helper() {
    local rc=$?
    if [[ -n "$HELPER_PID" ]] && kill -0 "$HELPER_PID" 2>/dev/null; then
        kill -TERM "$HELPER_PID" 2>/dev/null || true
        wait "$HELPER_PID" 2>/dev/null || true
    fi
    [[ -n "$HELPER_READY" ]] && rm -f -- "$HELPER_READY" 2>/dev/null || true
    return "$rc"
}

policy_args_for_job() {
    local path
    for path in "${RW_PATHS[@]}"; do
        printf '%s\0' --rw "$path"
    done
    for path in "${RO_PATHS[@]}"; do
        printf '%s\0' --ro "$path"
    done
    for path in "${HIDE_PATHS[@]}"; do
        printf '%s\0' --hide "$path"
    done
    (( NO_DEFAULT_HOME_RW )) && printf '%s\0' --no-default-home-rw
    (( ALLOW_SRUN )) && printf '%s\0' --allow-srun
    (( ALLOW_SSH )) && printf '%s\0' --allow-ssh
    for path in "${ALLOW_SSH_KEYS[@]}"; do
        printf '%s\0' --allow-ssh-key "$path"
    done
    (( QUIET )) && printf '%s\0' --quiet
    (( QUIET_GROUPS )) && printf '%s\0' --quiet-groups
    [[ -z "${SBATCH_SPOOL_DIR:-}" ]] || printf '%s\0' --sbatch-spool-dir "$SBATCH_SPOOL_DIR"
    [[ -z "${JOB_SCOPE_ID:-}" ]] || printf '%s\0' --job-scope-id "$JOB_SCOPE_ID"
    printf '%s\0' --blessed-dir "$BLESSED_DIR"
}

start_helper() {
    local socket_name
    local -a helper_cmd policy

    socket_name="nsi-sbatch.${HOST_UID}.$$.${RANDOM}.${RANDOM}"
    HELPER_READY="$(mktemp "${TMPDIR:-/tmp}/nsi-helper-ready.XXXXXX")"
    rm -f -- "$HELPER_READY"

    mapfile -d '' -t policy < <(policy_args_for_job)

    helper_cmd=(
        python3 "$SBATCH_HELPER"
        --socket-name "$socket_name"
        --owner-uid "$HOST_UID"
        --parent-pid "$$"
        --real-sbatch "$REAL_SBATCH"
        --job-launcher "$JOB_LAUNCHER"
        --blessed-job-launcher "$BLESSED_JOB_LAUNCHER"
        --isolation-script "$SELF"
        --blessed-dir "$BLESSED_DIR"
        --ready-file "$HELPER_READY"
        --spool-dir "$SBATCH_SPOOL_DIR"
        --job-scope-id "$JOB_SCOPE_ID"
        --real-scancel "$(readlink -f -- "$(dirname -- "$REAL_SBATCH")/scancel" 2>/dev/null || true)"
        --real-squeue "$(readlink -f -- "$(dirname -- "$REAL_SBATCH")/squeue" 2>/dev/null || true)"
    )

    local arg
    for arg in "${policy[@]}"; do
        helper_cmd+=("--policy-arg=$arg")
    done

    "${helper_cmd[@]}" &
    HELPER_PID=$!

    local helper_wait_started=$SECONDS
    while (( SECONDS - helper_wait_started < HELPER_STARTUP_TIMEOUT_SECONDS )); do
        [[ -s "$HELPER_READY" ]] && break
        if ! kill -0 "$HELPER_PID" 2>/dev/null; then
            wait "$HELPER_PID" || true
            echo "ERROR: namespace-sbatch helper exited during startup" >&2
            exit 1
        fi
        sleep "$HELPER_STARTUP_POLL_SECONDS"
    done

    [[ -s "$HELPER_READY" ]] || {
        echo "ERROR: namespace-sbatch helper did not become ready within ${HELPER_STARTUP_TIMEOUT_SECONDS}s" >&2
        exit 1
    }

    export NAMESPACE_ISOLATION_SBATCH_SOCKET="$socket_name"
    export NAMESPACE_ISOLATION_HELPER_PID="$HELPER_PID"
}

###############################################################################
# Mount helpers.
###############################################################################

remount_bind() {
    local path="$1" access="$2"
    # Use the live mount flags. Resolving unrelated fstab entries can
    # hang on an offline filesystem even when the target is healthy.
    mount --options-source mtab -o "remount,bind,$access" "$path"
}

bind_rw() {
    local path="$1"
    suite_message "RW    $path"
    mount --bind "$path" "$path"
    remount_bind "$path" rw
}

bind_ro() {
    local path="$1"
    suite_message "RO    $path"
    mount --bind "$path" "$path"
    remount_bind "$path" ro
}

path_is_beneath_hidden_dir() {
    local path="$1" hidden hr pr
    pr="$(readlink -f -- "$path" 2>/dev/null || true)"
    [[ -n "$pr" ]] || return 1
    for hidden in "${HIDE_PATHS[@]}"; do
        [[ -d "$hidden" ]] || continue
        hr="$(readlink -f -- "$hidden" 2>/dev/null || true)"
        [[ -n "$hr" ]] || continue
        [[ "$pr" == "$hr"/* ]] && return 0
    done
    return 1
}

apply_explicit_policy() {
    # A non-recursive parent bind covers existing child mounts. Combine both
    # modes and sort by canonical depth before binding, so child rules survive
    # regardless of their mode, spelling through symlinks, or argument order.
    # Arrays avoid delimiting paths with tabs/newlines; resolve every path before
    # changing mounts, and propagate resolution failures to the caller.
    local path canonical slashes depth mode i j
    local -a paths=() modes=() depths=()
    for mode in RO RW; do
        local -a candidates=()
        if [[ "$mode" == RO ]]; then
            candidates=("${RO_PATHS[@]}")
        else
            candidates=("${RW_PATHS[@]}")
        fi
        for path in "${candidates[@]}"; do
            canonical="$(readlink -f -- "$path")" || return 1
            slashes="${canonical//[^\/]/}"
            depth=${#slashes}
            i=${#paths[@]}
            while (( i > 0 )) && (( depths[i-1] > depth )); do
                j=$((i-1))
                paths[i]=${paths[j]}
                modes[i]=${modes[j]}
                depths[i]=${depths[j]}
                i=$j
            done
            paths[i]=$canonical
            modes[i]=$mode
            depths[i]=$depth
        done
    done
    for ((i=0; i<${#paths[@]}; i++)); do
        path=${paths[i]}; mode=${modes[i]}
        if path_is_beneath_hidden_dir "$path"; then
            # Hidden-parent construction applies these later, in depth order.
            suite_message "$mode    $path"
        elif [[ "$mode" == RO ]]; then
            bind_ro "$path"
        else
            bind_rw "$path"
        fi
    done
}

hidden_exception_records() {
    # depth<TAB>mode<TAB>canonical-path, sorted parent before child so nested
    # exceptions can override the permissions of an exposed ancestor.
    #
    # Trusted suite/blessed trees are implicit RO exceptions. This matters for
    # a recommended shared installation beneath a normally hidden filesystem
    # such as /datasets: hiding the parent must not hide the launchers needed
    # to keep the sandbox in force on this host or on a cross-cluster job.
    local hidden="$1" hr path pr rel depth
    hr="$(readlink -f -- "$hidden")"
    for path in "${RO_PATHS[@]}" "$SUITE_DIR" "$BLESSED_DIR"; do
        pr="$(readlink -f -- "$path")"
        [[ "$pr" == "$hr"/* ]] || continue
        rel="${pr#"$hr"/}"
        depth="$(awk -F/ '{print NF}' <<<"$rel")"
        printf '%s\tRO\t%s\n' "$depth" "$pr"
    done
    for path in "${RW_PATHS[@]}"; do
        pr="$(readlink -f -- "$path")"
        [[ "$pr" == "$hr"/* ]] || continue
        rel="${pr#"$hr"/}"
        depth="$(awk -F/ '{print NF}' <<<"$rel")"
        printf '%s\tRW\t%s\n' "$depth" "$pr"
    done
}

bind_hidden_dir_with_exceptions() {
    local hidden="$1" hr stage view anchors depth mode source rel target anchor idx
    local -a records=() anchor_paths=()
    hr="$(readlink -f -- "$hidden")"
    mapfile -t records < <(hidden_exception_records "$hr" | awk '!seen[$0]++' | sort -n -k1,1)

    if ((${#records[@]} == 0)); then
        mount --bind "$EMPTY_DIR" "$hr"
        remount_bind "$hr" ro
        return 0
    fi

    # Build the hidden view without recursive bind mounts.  Each exception is
    # first pinned at a temporary anchor outside the tree that will be hidden.
    # Then a plain skeletal directory is bind-mounted over the hidden parent,
    # and the pinned exceptions are mounted individually into that view.
    #
    # This avoids `mount --rbind` and a mounted staging hierarchy.  On the
    # tested SLES 15 / util-linux 2.37.4 system, recursive staging binds could
    # leave stacked child mounts behind and make cleanup fail with EBUSY.
    stage="$(mktemp -d "${TMPDIR:-/tmp}/nsi-hidden-view.XXXXXX")"
    # Put the skeletal view on a private tmpfs.  After the view is bind-mounted
    # onto $hr, the tmpfs source mount can be detached and the host /tmp staging
    # pathname removed without deleting the directory entries that make up the
    # hidden view.
    mount -t tmpfs -o mode=0700,nosuid,nodev tmpfs "$stage"
    view="$stage/view"
    anchors="$stage/anchors"
    mkdir -p -- "$view" "$anchors"

    idx=0
    for source in "${records[@]}"; do
        IFS=$'\t' read -r depth mode source <<<"$source"
        rel="${source#"$hr"/}"
        mkdir -p -- "$view/$rel"

        anchor="$anchors/$idx"
        mkdir -p -- "$anchor"
        mount --bind "$source" "$anchor"
        anchor_paths+=("$anchor")
        ((idx += 1))
    done

    # Hide the original tree with the empty skeletal view.  The exception
    # sources remain reachable through their temporary anchors.
    mount --bind "$view" "$hr"
    remount_bind "$hr" ro

    # Mount exceptions shallowest-first so a broader exposed subtree can itself
    # contain a more-specific RO/RW exception.
    idx=0
    for source in "${records[@]}"; do
        IFS=$'\t' read -r depth mode source <<<"$source"
        rel="${source#"$hr"/}"
        target="$hr/$rel"
        anchor="${anchor_paths[$idx]}"

        mount --bind "$anchor" "$target"
        if [[ "$mode" == RO ]]; then
            remount_bind "$target" ro
        else
            remount_bind "$target" rw
        fi
        ((idx += 1))
    done

    # Final bind mounts no longer depend on the anchor mountpoints. Tear down
    # the anchors, detach the tmpfs source mount, then remove the now-empty host
    # staging directory. The hidden view beneath $hr keeps the tmpfs alive.
    for anchor in "${anchor_paths[@]}"; do
        umount -- "$anchor"
    done
    umount -- "$stage"
    rmdir -- "$stage"
}

bind_hidden_file() {
    local path="$1" stage mask

    # /dev/null is unsuitable as a hidden-file replacement: although it looks
    # empty, writes to the character device succeed even when its bind mount is
    # marked read-only.  Instead create an empty regular file on a private
    # tmpfs, bind that file over the target, and mark the bind read-only.
    #
    # Once the bind is in place, the tmpfs source mount can be detached and its
    # temporary pathname removed; the target bind keeps the anonymous tmpfs
    # inode alive for the lifetime of the namespace.
    stage="$(mktemp -d "${TMPDIR:-/tmp}/nsi-hidden-file.XXXXXX")"
    mount -t tmpfs -o mode=0700,nosuid,nodev,noexec tmpfs "$stage"
    mask="$stage/file"
    : > "$mask"
    chmod 0666 "$mask"

    mount --bind "$mask" "$path"
    remount_bind "$path" ro

    umount -- "$stage"
    rmdir -- "$stage"
}

bind_hide_path() {
    local path="$1"
    # A path may already be absent because an ancestor was hidden. In that case
    # the requested hide is already satisfied.
    [[ -e "$path" ]] || return 0
    if [[ -d "$path" ]]; then
        bind_hidden_dir_with_exceptions "$path"
    else
        bind_hidden_file "$path"
    fi
}

ssh_key_is_allowed() {
    local candidate="$1" candidate_resolved allowed allowed_resolved
    candidate_resolved="$(readlink -f -- "$candidate" 2>/dev/null || true)"
    [[ -n "$candidate_resolved" ]] || return 1
    for allowed in "${ALLOW_SSH_KEYS[@]}"; do
        allowed_resolved="$(readlink -f -- "$allowed" 2>/dev/null || true)"
        [[ -n "$allowed_resolved" && "$candidate_resolved" == "$allowed_resolved" ]] && return 0
    done
    return 1
}

looks_like_private_ssh_key() {
    local path="$1" base first=""
    base="$(basename -- "$path")"

    case "$base" in
        *.pub|*-cert.pub) ;;
        id_*|*.ppk) return 0 ;;
    esac

    IFS= read -r first < "$path" || true
    case "$first" in
        '-----BEGIN '*'PRIVATE KEY-----'|PuTTY-User-Key-File-*) return 0 ;;
    esac
    return 1
}

mask_default_ssh_private_keys() {
    local path
    [[ -d "$SSH_DIR" ]] || return 0
    while IFS= read -r -d '' path; do
        looks_like_private_ssh_key "$path" || continue
        ssh_key_is_allowed "$path" && continue
        bind_hide_path "$path"
    done < <(find "$SSH_DIR" -type f -print0)
}

block_executable() {
    local path="$1"
    local quiet="${2:-0}"
    [[ -n "$path" && -e "$path" ]] || return 0
    (( quiet )) || suite_message "BLOCK $path"
    mount --bind /dev/null "$path"
}

block_account_commands() {
    # Always mask standard locations as well as every PATH match, resolving
    # symlinks so aliases to the same executable are blocked too. No opt-out.
    local name dir path
    local -a dirs
    local -A seen=()
    IFS=: read -r -a dirs <<< "$PATH"
    dirs+=(/usr/bin /bin /usr/sbin /sbin /usr/local/bin /usr/local/sbin)
    for name in sudo passwd; do
        for dir in "${dirs[@]}"; do
            path="${dir:-.}/$name"
            [[ -f "$path" ]] || continue
            path="$(readlink -f -- "$path")" || return 1
            [[ -z "${seen[$path]+x}" ]] || continue
            seen["$path"]=1
            block_executable "$path"
        done
    done
}

slurm_cli_is_allowed() {
    local name="$1"
    case "$name" in
        scancel)
            [[ -n "$JOB_SCOPE_ID" ]] && (( ! NO_SUBMISSIONS ))
            return
            ;;
        sbatch)
            (( ! NO_SUBMISSIONS ))
            return
            ;;
        squeue|sinfo|sacct|sstat|sprio|sreport|sshare)
            return 0
            ;;
        srun)
            (( ALLOW_SRUN && ! NO_SUBMISSIONS ))
            return
            ;;
        *)
            return 1
            ;;
    esac
}

enforce_slurm_cli_policy() {
    # Fail closed for Slurm command-line tools in the active installation's bin
    # directory. This avoids trying to distinguish read-only from mutating
    # scontrol operations (including abbreviations/interactive mode), catches
    # scancel and less-obvious stateful tools such as scrontab/strigger/sview,
    # and automatically blocks newly-added Slurm CLI names in this directory.
    #
    # This is intentionally a CLI-path control, not a complete defense against
    # custom code speaking Slurm RPCs or alternate Slurm installations outside
    # the active bin directory; see README.md.
    local slurm_bin entry name resolved
    slurm_bin="$(dirname -- "$REAL_SBATCH")"

    [[ -d "$slurm_bin" ]] || {
        echo "ERROR: active Slurm bin directory is unavailable: $slurm_bin" >&2
        exit 1
    }

    suite_message "BLOCK Slurm state-changing/interactive CLI tools"

    shopt -s nullglob
    for entry in "$slurm_bin"/*; do
        [[ -f "$entry" || -L "$entry" ]] || continue
        name="$(basename -- "$entry")"

        # Restrict this policy to Slurm-style command names. Non-command files
        # colocated in the bin directory are left untouched.
        [[ "$name" == s* ]] || continue
        slurm_cli_is_allowed "$name" && continue

        resolved="$(readlink -f -- "$entry" 2>/dev/null || true)"
        [[ -n "$resolved" ]] || continue
        block_executable "$resolved" 1
    done
    shopt -u nullglob
}

replace_sbatch() {
    [[ -n "$REAL_SBATCH" && -e "$REAL_SBATCH" ]] || {
        echo "ERROR: real sbatch target is unavailable in outer namespace" >&2
        exit 1
    }
    suite_message "WRAP  $REAL_SBATCH -> $SBATCH_CLIENT"
    mount --bind "$SBATCH_CLIENT" "$REAL_SBATCH"
    remount_bind "$REAL_SBATCH" ro
}

###############################################################################
# Stages.
###############################################################################

stage_host() {
    # namespace-isolation.sh is intentionally idempotent inside an established
    # sandbox. A recursive/manual invocation consumes familiar CLI syntax but
    # cannot add, remove, or reinterpret the existing policy. In particular,
    # do not read a newly supplied --policy-file from inside the sandbox.
    if [[ "${NAMESPACE_ISOLATION_ACTIVE:-}" == 1 ]]; then
        parse_args "${ORIGINAL_ARGS[@]}"
        exec "${COMMAND[@]}"
    fi

    # Expand a Mode 2 policy file once, before namespace creation. Later stages
    # and protected jobs receive only literal ordinary policy options.
    expand_mode2_policy_file_args "${ORIGINAL_ARGS[@]}"
    parse_args "${ORIGINAL_ARGS[@]}"

    # Resolve the blessed directory once in the original mount namespace so
    # relative paths / symlinks cannot acquire different meanings later.
    BLESSED_DIR="$(readlink -f -- "$BLESSED_DIR" 2>/dev/null || true)"

    validate_common
    warn_supplementary_groups
    warn_relaxations

    REAL_SBATCH="$(resolve_cmd sbatch)" || {
        echo "ERROR: sbatch not found in PATH" >&2
        exit 1
    }
    REAL_SSH="$(resolve_cmd ssh || true)"
    REAL_SCP="$(resolve_cmd scp || true)"
    REAL_SFTP="$(resolve_cmd sftp || true)"
    REAL_SSH_AGENT="$(resolve_cmd ssh-agent || true)"

    export NAMESPACE_ISOLATION_UID="$HOST_UID"
    export NAMESPACE_ISOLATION_GID="$HOST_GID"
    export NAMESPACE_ISOLATION_HOME="$HOST_HOME"
    export NAMESPACE_ISOLATION_CWD="$HOST_CWD"
    export NAMESPACE_ISOLATION_BLESSED_DIR="$BLESSED_DIR"
    export NAMESPACE_ISOLATION_SKILLS_DIR="$SKILLS_DIR"
    export NAMESPACE_ISOLATION_REAL_SBATCH="$REAL_SBATCH"
    export NAMESPACE_ISOLATION_REAL_SSH="$REAL_SSH"
    export NAMESPACE_ISOLATION_REAL_SCP="$REAL_SCP"
    export NAMESPACE_ISOLATION_REAL_SFTP="$REAL_SFTP"
    export NAMESPACE_ISOLATION_REAL_SSH_AGENT="$REAL_SSH_AGENT"

    if (( ! NO_SUBMISSIONS )); then
        start_helper
        trap cleanup_helper EXIT HUP INT TERM
    else
        unset NAMESPACE_ISOLATION_SBATCH_SOCKET
    fi

    set +e
    unshare \
        --user \
        --mount \
        --map-root-user \
        "$SELF" --namespace-outer "${ORIGINAL_ARGS[@]}"
    local rc=$?
    set -e

    cleanup_helper || true
    trap - EXIT HUP INT TERM
    exit "$rc"
}

stage_outer() {
    parse_args "${ORIGINAL_ARGS[@]}"
    validate_common

    [[ "$(id -u)" == 0 ]] || {
        echo "ERROR: outer namespace is not UID 0" >&2
        exit 1
    }

    # Explicitly prevent later host mount events entering this namespace.
    mount --make-rprivate /
    # Keep full policy in the host helper's snapshot. Only this namespace's
    # mount-building arrays omit missing exceptions; mounts still fail closed.
    omit_missing_exceptions

    # Reporting is a redacted snapshot, not a source of enforcement policy.
    # Build it before masking paths; omitted unavailable exceptions stay omitted.
    NAMESPACE_ISOLATION_POLICY_REPORT="$(format_policy_report)"
    export NAMESPACE_ISOLATION_POLICY_REPORT
    export NAMESPACE_ISOLATION_POLICY_COMMAND="$SUITE_DIR/namespace-policy"

    # Filesystem policy.
    bind_ro "$HOST_HOME"

    local path hidden depth
    if (( ! NO_DEFAULT_HOME_RW )); then
        for path in "${DEFAULT_RW_HOME[@]}"; do
            [[ -d "$path" ]] && bind_rw "$path"
        done
    fi

    apply_explicit_policy

    # The suite itself and the active blessed-script tree are trusted and are
    # always read-only from inside the sandbox.  Apply these after ordinary RW
    # exceptions.  validate_common also rejects nested --rw targets at/below
    # either tree, preventing child mounts from remaining writable beneath
    # these read-only parents.  Protecting the entire suite also protects
    # namespace-sbatch and both job launchers, not only the skills tree.
    bind_ro "$SUITE_DIR"
    bind_ro "$BLESSED_DIR"

    # SSH metadata/configuration stays readable but cannot be modified. Common
    # private-key files are then masked unless explicitly selected with
    # --allow-ssh-key. This remains independent of whether the ssh CLI itself
    # is enabled with --allow-ssh.
    if [[ -d "$SSH_DIR" ]]; then
        bind_ro "$SSH_DIR"
        mask_default_ssh_private_keys
    fi

    # Hidden directories are applied shallowest-first. Explicit RO/RW
    # descendants are rebuilt as allow-list exceptions inside the hidden view.
    # Hidden files are then applied last, so an explicit file hide still wins.
    local -a hide_dirs=() hide_files=()
    for path in "${HIDE_PATHS[@]}"; do
        if [[ -d "$path" ]]; then
            depth="$(awk -F/ '{print NF}' <<<"$(readlink -f -- "$path")")"
            hide_dirs+=("$depth"$'\t'"$(readlink -f -- "$path")")
        else
            hide_files+=("$(readlink -f -- "$path")")
        fi
    done
    if ((${#hide_dirs[@]})); then
        while IFS=$'\t' read -r depth path; do
            bind_hide_path "$path"
        done < <(printf '%s\n' "${hide_dirs[@]}" | sort -n -k1,1)
    fi
    for path in "${hide_files[@]}"; do
        bind_hide_path "$path"
    done

    # Re-resolve cwd through the new mount view. This avoids retaining a cwd
    # reference to the underlying pre-overlay mount.
    if ! cd -- "$HOST_CWD" 2>/dev/null; then
        echo "ERROR: original working directory is not accessible after isolation: $HOST_CWD" >&2
        exit 1
    fi

    # Slurm / remote-launch policy. Apply the Slurm fail-closed allowlist
    # before replacing sbatch with the controlled client. The allowlist leaves
    # sbatch untouched here, and --allow-srun is handled inside the policy.
    block_account_commands
    enforce_slurm_cli_policy
    if (( ! NO_SUBMISSIONS )); then
        replace_sbatch
        if [[ -n "$JOB_SCOPE_ID" ]]; then
            local target
            target="$(readlink -f -- "$(dirname -- "$REAL_SBATCH")/scancel" 2>/dev/null || true)"
            [[ -n "$target" && -x "$SCANCEL_CLIENT" && -e "$target" ]] || { echo 'ERROR: scoped cancellation wrapper/target unavailable' >&2; exit 1; }
            suite_message "WRAP  $target -> $SCANCEL_CLIENT"
            mount --bind "$SCANCEL_CLIENT" "$target"
            remount_bind "$target" ro
        fi
    fi

    if (( ! ALLOW_SSH )); then
        block_executable "$REAL_SSH"
        block_executable "$REAL_SCP"
        block_executable "$REAL_SFTP"
        block_executable "$REAL_SSH_AGENT"
    fi

    exec unshare \
        --user \
        --map-user="$HOST_UID" \
        --map-group="$HOST_GID" \
        "$SELF" --namespace-inner "${ORIGINAL_ARGS[@]}"
}

stage_inner() {
    parse_args "${ORIGINAL_ARGS[@]}"

    [[ "$(id -u)" == "$HOST_UID" ]] || {
        echo "ERROR: inner UID mapping failed: expected $HOST_UID, got $(id -u)" >&2
        exit 1
    }
    [[ "$(id -g)" == "$HOST_GID" ]] || {
        echo "ERROR: inner GID mapping failed: expected $HOST_GID, got $(id -g)" >&2
        exit 1
    }

    suite_message "Namespace established:"
    suite_message "  UID:  $(id -u)"
    suite_message "  GID:  $(id -g)"
    suite_message "  HOME: $HOST_HOME"
    suite_message "  CMD:  ${COMMAND[*]}"

    # User/agent invocations from this point onward are already isolated.
    # Re-running namespace-isolation.sh is therefore a no-op wrapper around
    # the requested command, rather than a way to create agent-controlled
    # nested policy layers.
    export NAMESPACE_ISOLATION_ACTIVE=1

    exec "${COMMAND[@]}"
}

case "$STAGE" in
    host)  stage_host ;;
    outer) stage_outer ;;
    inner) stage_inner ;;
    *) echo "ERROR: invalid internal namespace stage: $STAGE" >&2; exit 1 ;;
esac
