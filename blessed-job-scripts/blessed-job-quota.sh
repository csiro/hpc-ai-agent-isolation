#!/bin/bash
#SBATCH --job-name=blessed-quota
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
#SBATCH --time=00:05:00
# CSIRO host-view quota report. No script arguments or user-selected commands.
# Submit the installed copy in PREFIX/blessed-job-scripts through namespace-sbatch.
# Select site account/partition and approved output paths using sbatch options.
# The site wrapper may create /datastore/USER/.quota.USER.empty.
set -euo pipefail
if (($#)); then
    echo 'blessed-job-quota: no script arguments are accepted' >&2
    exit 2
fi
readonly QUOTA=/usr/local/bin/quota
[[ -x "$QUOTA" ]] || { echo "blessed-job-quota: site quota wrapper unavailable: $QUOTA" >&2; exit 1; }
account=$(/usr/bin/id -un)
account_home=$(/usr/bin/getent passwd "$(/usr/bin/id -u)" | /usr/bin/cut -d: -f6)
[[ -n "$account_home" ]] || { echo 'blessed-job-quota: cannot determine account home' >&2; exit 1; }
# Use host credentials and mounts, but no inherited shell hooks/functions/PATH.
# Keep report output on stdout and diagnostics on stderr. Treat any diagnostic
# conservatively as an incomplete report: the site wrapper itself exits zero
# even after some backend failures. This cannot detect errors printed to stdout.
umask 077
err=$(/usr/bin/mktemp /tmp/nsi-quota-errors.XXXXXXXX)
trap '/usr/bin/rm -f -- "$err"' EXIT
rc=0
/usr/bin/env -i HOME="$account_home" USER="$account" LOGNAME="$account" \
    PATH=/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin LC_ALL=C \
    /bin/bash --noprofile --norc "$QUOTA" 2>"$err" || rc=$?
if [[ -s "$err" ]]; then
    /usr/bin/cat -- "$err" >&2
    echo 'blessed-job-quota: quota emitted diagnostics; treat the report as incomplete' >&2
    (( rc != 0 )) || rc=1
fi
exit "$rc"
