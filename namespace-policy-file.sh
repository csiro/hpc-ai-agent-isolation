#!/usr/bin/env bash
trim_cr() {
    local s="$1"
    printf '%s' "${s%$'\r'}"
}

# Trusted suite code, sourced by both front ends; policy files are data only.
# Outputs POLICY_FILE_EXPANDED_ARGS, POLICY_FILE_WORKDIR, POLICY_FILE_SITE_INIT.
# Repeated paths accumulate; repeated scalar keys use the final value.
load_policy_file() {
    local policy_file="$1"
    local owner mode mode_go host_uid raw key value line_no
    local -a RW_PATHS RO_PATHS HIDE_PATHS ALLOW_SSH_KEYS POLICY_ARGS
    local ALLOW_SSH ALLOW_SRUN NO_DEFAULT_HOME_RW QUIET QUIET_GROUPS BLESSED_DIR WORKDIR SITE_INIT SBATCH_SPOOL_DIR JOB_SCOPE_ID
    [[ ! -L "$policy_file" && -f "$policy_file" ]] || {
        echo "ERROR: policy file must be a regular non-symlink file: $policy_file" >&2
        exit 1
    }
    [[ -r "$policy_file" ]] || { echo "ERROR: policy file is not readable: $policy_file" >&2; exit 1; }

    # Reject policy files writable by group/other. A user-owned file is expected;
    # root-owned read-only policy files are also acceptable.
    owner="$(stat -c %u -- "$policy_file")"
    mode="$(stat -c %a -- "$policy_file")"
    host_uid="$(id -u)"
    if [[ "$owner" != "$host_uid" && "$owner" != 0 ]]; then
        echo "ERROR: policy file must be owned by the account or root: $policy_file" >&2
        exit 1
    fi
    # Convert the final two octal digits and reject any group/other write bit.
    mode_go=$(( 8#${mode: -2} ))
    if (( mode_go & 022 )); then
        echo "ERROR: policy file must not be group/world writable: $policy_file" >&2
        exit 1
    fi

    RW_PATHS=()
    RO_PATHS=()
    HIDE_PATHS=()
    ALLOW_SSH_KEYS=()
    ALLOW_SSH=0
    ALLOW_SRUN=0
    NO_DEFAULT_HOME_RW=0
    QUIET=0
    QUIET_GROUPS=0
    BLESSED_DIR=""
    SBATCH_SPOOL_DIR=""
    JOB_SCOPE_ID=""
    WORKDIR=""
    SITE_INIT=none

    line_no=0
    while IFS= read -r raw || [[ -n "$raw" ]]; do
        ((line_no += 1))
        raw="$(trim_cr "$raw")"
        [[ -z "$raw" || "$raw" == \#* ]] && continue

        # Deliberately strict: no shell syntax, no whitespace around keys, no
        # variable expansion, command substitution, quoting, or includes.
        if [[ "$raw" != *=* ]]; then
            echo "ERROR: invalid policy-file line $line_no (expected KEY=value)" >&2
            exit 1
        fi
        key="${raw%%=*}"
        value="${raw#*=}"
        [[ -n "$key" && -n "$value" ]] || {
            echo "ERROR: invalid empty key/value at policy-file line $line_no" >&2
            exit 1
        }
        if [[ "$value" == *'$'* || "$value" == *'`'* ]]; then
            echo "ERROR: policy-file line $line_no contains shell expansion syntax" >&2
            exit 1
        fi

        case "$key" in
            RW)
                [[ "$value" = /* ]] || { echo "ERROR: RW must be absolute at line $line_no" >&2; exit 1; }
                RW_PATHS+=("$value")
                ;;
            RO)
                [[ "$value" = /* ]] || { echo "ERROR: RO must be absolute at line $line_no" >&2; exit 1; }
                RO_PATHS+=("$value")
                ;;
            HIDE)
                [[ "$value" = /* ]] || { echo "ERROR: HIDE must be absolute at line $line_no" >&2; exit 1; }
                HIDE_PATHS+=("$value")
                ;;
            ALLOW_SSH_KEY)
                [[ "$value" = /* ]] || { echo "ERROR: ALLOW_SSH_KEY must be absolute at line $line_no" >&2; exit 1; }
                ALLOW_SSH_KEYS+=("$value")
                ;;
            JOB_SCOPE_ID)
                [[ "$value" =~ ^[0-9a-f]{16,64}$ ]] || { echo "ERROR: JOB_SCOPE_ID must be 16-64 lowercase hex characters at line $line_no" >&2; exit 1; }
                JOB_SCOPE_ID="$value"
                ;;
            SBATCH_SPOOL_DIR)
                [[ "$value" = /* && "$value" != *%* ]] || { echo "ERROR: SBATCH_SPOOL_DIR must be absolute without % at line $line_no" >&2; exit 1; }
                SBATCH_SPOOL_DIR="$value"
                ;;
            BLESSED_DIR)
                [[ "$value" = /* ]] || { echo "ERROR: BLESSED_DIR must be absolute at line $line_no" >&2; exit 1; }
                BLESSED_DIR="$value"
                ;;
            WORKDIR)
                [[ "$value" = /* ]] || { echo "ERROR: WORKDIR must be absolute at line $line_no" >&2; exit 1; }
                WORKDIR="$value"
                ;;
            SITE_INIT)
                case "$value" in
                    none|csiro-login|csiro-fallback) SITE_INIT="$value" ;;
                    *) echo "ERROR: SITE_INIT must be none, csiro-login or csiro-fallback at line $line_no" >&2; exit 1 ;;
                esac
                ;;
            ALLOW_SSH|ALLOW_SRUN|NO_DEFAULT_HOME_RW|QUIET|QUIET_GROUPS)
                case "$value" in yes|no) ;; *) echo "ERROR: $key must be yes or no at line $line_no" >&2; exit 1;; esac
                case "$key" in
                    ALLOW_SSH) [[ "$value" == yes ]] && ALLOW_SSH=1 || ALLOW_SSH=0 ;;
                    ALLOW_SRUN) [[ "$value" == yes ]] && ALLOW_SRUN=1 || ALLOW_SRUN=0 ;;
                    NO_DEFAULT_HOME_RW) [[ "$value" == yes ]] && NO_DEFAULT_HOME_RW=1 || NO_DEFAULT_HOME_RW=0 ;;
                    QUIET) [[ "$value" == yes ]] && QUIET=1 || QUIET=0 ;;
                    QUIET_GROUPS) [[ "$value" == yes ]] && QUIET_GROUPS=1 || QUIET_GROUPS=0 ;;
                esac
                ;;
            *)
                echo "ERROR: unknown policy-file key '$key' at line $line_no" >&2
                exit 1
                ;;
        esac
    done < "$policy_file"

    POLICY_ARGS=()
    for p in "${RW_PATHS[@]}"; do POLICY_ARGS+=(--rw "$p"); done
    for p in "${RO_PATHS[@]}"; do POLICY_ARGS+=(--ro "$p"); done
    for p in "${HIDE_PATHS[@]}"; do POLICY_ARGS+=(--hide "$p"); done
    (( NO_DEFAULT_HOME_RW )) && POLICY_ARGS+=(--no-default-home-rw)
    (( ALLOW_SRUN )) && POLICY_ARGS+=(--allow-srun)
    (( ALLOW_SSH )) && POLICY_ARGS+=(--allow-ssh)
    for p in "${ALLOW_SSH_KEYS[@]}"; do POLICY_ARGS+=(--allow-ssh-key "$p"); done
    (( QUIET )) && POLICY_ARGS+=(--quiet)
    (( QUIET_GROUPS )) && POLICY_ARGS+=(--quiet-groups)
    [[ -n "$BLESSED_DIR" ]] && POLICY_ARGS+=(--blessed-dir "$BLESSED_DIR")

    [[ -z "$SBATCH_SPOOL_DIR" ]] || POLICY_ARGS+=(--sbatch-spool-dir "$SBATCH_SPOOL_DIR")

    [[ -z "$JOB_SCOPE_ID" ]] || POLICY_ARGS+=(--job-scope-id "$JOB_SCOPE_ID")

    POLICY_FILE_EXPANDED_ARGS=("${POLICY_ARGS[@]}")
    POLICY_FILE_WORKDIR="$WORKDIR"
    POLICY_FILE_SITE_INIT="$SITE_INIT"
}
