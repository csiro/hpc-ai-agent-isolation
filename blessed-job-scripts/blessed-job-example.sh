#!/usr/bin/env bash
#
# blessed-job-example.sh
#
# Trivial template for a "blessed" Slurm job script that is intentionally
# allowed to run outside namespace-isolation.sh.
#
# The important property is NOT that the script tries to remove dangerous
# characters from arbitrary input. Instead it exposes a narrow interface and
# rejects anything outside that interface.
#
# This example accepts:
#
#   --input FILE          required existing input file
#   --output-dir DIR      required existing output directory
#   --mode MODE           required value: fast | accurate
#   --threads N           optional integer, 1..64 (default: 8)
#   --label NAME          optional simple label
#
# Before using this as a real blessed script:
#
#   * change ALLOWED_INPUT_ROOT and ALLOWED_OUTPUT_ROOT to site-approved roots;
#   * replace the demonstration command at the bottom with a fixed application;
#   * set appropriate #SBATCH directives;
#   * keep the blessed-job-scripts tree free of nested filesystem mounts;
#   * the isolation script bind-mounts the blessed tree read-only inside the
#     opted-in namespace (modification from a separate non-isolated session is
#     outside this example's opt-in isolation boundary);
#   * keep the interface narrow -- do not add arbitrary command or shell-string
#     arguments.
#
# Example invocation:
#
#   blessed-job-example.sh \
#       --input /datasets/project-A/sample.fa \
#       --output-dir /scratch3/me/project-A \
#       --mode accurate \
#       --threads 16 \
#       --label sample-01
#
#SBATCH --job-name=blessed-job-example
#SBATCH --nodes=1
#SBATCH --ntasks=1

set -euo pipefail

###############################################################################
# Site policy -- EDIT THESE for the real blessed workflow.
###############################################################################

readonly ALLOWED_INPUT_ROOT="/datasets"
readonly ALLOWED_OUTPUT_ROOT="/scratch3"
readonly DEFAULT_THREADS=8
readonly MAX_THREADS=64

###############################################################################
# Helpers
###############################################################################

usage()
{
    cat >&2 <<EOF_USAGE
Usage:
  $0 --input FILE --output-dir DIR --mode MODE [options]

Required:
  --input FILE          Existing input file below $ALLOWED_INPUT_ROOT
  --output-dir DIR      Existing output directory below $ALLOWED_OUTPUT_ROOT
  --mode MODE           One of: fast, accurate

Optional:
  --threads N           Integer 1..$MAX_THREADS (default: $DEFAULT_THREADS)
  --label NAME          1..64 characters from [A-Za-z0-9._-]
  -h, --help            Show this help
EOF_USAGE
}

die()
{
    printf 'blessed-job-example: ERROR: %s\n' "$*" >&2
    exit 2
}

# Return success if $1 is $2 itself or a descendant of $2.  Both arguments
# must already be canonical absolute paths.
path_is_within()
{
    local path=$1
    local root=$2

    [[ "$path" == "$root" || "$path" == "$root"/* ]]
}

# Avoid newline/control-sequence ambiguity in diagnostics and downstream logs.
validate_path_text()
{
    local value=$1
    local what=$2

    [[ -n "$value" ]] || die "$what must not be empty"
    [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || \
        die "$what must not contain newline characters"
    [[ "$value" == /* ]] || die "$what must be an absolute path: $value"
}

###############################################################################
# Parse arguments.  Unknown options and positional arguments are rejected.
###############################################################################

input=''
output_dir=''
mode=''
threads=$DEFAULT_THREADS
label=''

while (($#)); do
    case "$1" in
        --input)
            (($# >= 2)) || die '--input requires a value'
            input=$2
            shift 2
            ;;
        --output-dir)
            (($# >= 2)) || die '--output-dir requires a value'
            output_dir=$2
            shift 2
            ;;
        --mode)
            (($# >= 2)) || die '--mode requires a value'
            mode=$2
            shift 2
            ;;
        --threads)
            (($# >= 2)) || die '--threads requires a value'
            threads=$2
            shift 2
            ;;
        --label)
            (($# >= 2)) || die '--label requires a value'
            label=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            (($# == 0)) || die 'positional arguments are not accepted'
            break
            ;;
        -* )
            die "unknown option: $1"
            ;;
        *)
            die "unexpected positional argument: $1"
            ;;
    esac
done

###############################################################################
# Validate values.  Prefer allowlists/rejection to "sanitising" by deleting
# characters: silently changing user input can create surprising behaviour.
###############################################################################

[[ -n "$input" ]]      || die '--input is required'
[[ -n "$output_dir" ]] || die '--output-dir is required'
[[ -n "$mode" ]]       || die '--mode is required'

case "$mode" in
    fast|accurate) ;;
    *) die "invalid --mode: $mode (expected fast or accurate)" ;;
esac

[[ "$threads" =~ ^[0-9]+$ ]] || die '--threads must be an integer'
(( threads >= 1 && threads <= MAX_THREADS )) || \
    die "--threads must be between 1 and $MAX_THREADS"

if [[ -n "$label" ]]; then
    ((${#label} <= 64)) || die '--label must be at most 64 characters'
    [[ "$label" =~ ^[A-Za-z0-9._-]+$ ]] || \
        die '--label may contain only letters, digits, dot, underscore and hyphen'
fi

validate_path_text "$input" '--input'
validate_path_text "$output_dir" '--output-dir'

command -v readlink >/dev/null 2>&1 || die 'readlink is required'

# Require these roots to exist and resolve them once.  readlink -f resolves
# symlinks and '..', preventing a syntactically in-tree path from escaping the
# approved root through a symlink.
input_root=$(readlink -f -- "$ALLOWED_INPUT_ROOT") || \
    die "cannot resolve allowed input root: $ALLOWED_INPUT_ROOT"
output_root=$(readlink -f -- "$ALLOWED_OUTPUT_ROOT") || \
    die "cannot resolve allowed output root: $ALLOWED_OUTPUT_ROOT"

[[ -d "$input_root" ]]  || die "allowed input root is not a directory: $input_root"
[[ -d "$output_root" ]] || die "allowed output root is not a directory: $output_root"

[[ -f "$input" ]] || die "input is not an existing regular file: $input"
[[ -r "$input" ]] || die "input is not readable: $input"
[[ -d "$output_dir" ]] || die "output directory does not exist: $output_dir"
[[ -w "$output_dir" ]] || die "output directory is not writable: $output_dir"

input=$(readlink -f -- "$input") || die 'cannot canonicalise --input'
output_dir=$(readlink -f -- "$output_dir") || die 'cannot canonicalise --output-dir'

path_is_within "$input" "$input_root" || \
    die "input lies outside approved root $input_root: $input"
path_is_within "$output_dir" "$output_root" || \
    die "output directory lies outside approved root $output_root: $output_dir"

# Optional grouped checks under the submitting policy. Enable/adapt for the
# real workflow; explicitly document any supplementary-group exception.
# "$NSI_BLESSED_POLICY_RUNNER" -- bash -eu -s -- "$input" "$output_dir" <<'CHECKS'
# exec 3< "$1"
# exec 3<&-
# probe=$(mktemp -- "$2/.nsi-check.XXXXXXXX")
# trap 'rm -f -- "$probe"' EXIT
# CHECKS
# See docs/BLESSED-POLICY-BLOCKS.md. This template keeps checks optional so its
# existing direct invocation remains usable without submitted-job metadata.

###############################################################################
# Demonstration workload.
#
# A real blessed script should execute ONE fixed application (or a similarly
# narrow fixed workflow).  Never construct shell source from these variables;
# never use eval; and do not accept an arbitrary command from the caller.
#
# For example, a real script might use an argv array:
#
#   cmd=(
#       /site/apps/example/bin/example-program
#       --input "$input"
#       --output-dir "$output_dir"
#       --mode "$mode"
#       --threads "$threads"
#   )
#   [[ -z "$label" ]] || cmd+=( --label "$label" )
#   exec "${cmd[@]}"
#
# This template only prints the validated values so that it is harmless when
# used for testing.
###############################################################################

printf 'Blessed example arguments validated successfully.\n'
printf '  input:      %s\n' "$input"
printf '  output-dir: %s\n' "$output_dir"
printf '  mode:       %s\n' "$mode"
printf '  threads:    %s\n' "$threads"
printf '  label:      %s\n' "${label:-<none>}"
