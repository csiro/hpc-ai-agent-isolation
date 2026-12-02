#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
INSTALL="$ROOT/install.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/nsi-install-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT HUP INT TERM
PREFIX="$TMP/prefix"
mkdir -p "$PREFIX/profiles"
printf '# existing policy\n' > "$PREFIX/profiles/project.conf"
legacy_before="$(sha256sum "$PREFIX/profiles/project.conf" | awk '{print $1}')"

"$INSTALL" --shared "$PREFIX" >/dev/null 2>"$TMP/first.err"
[[ -x "$PREFIX/namespace-isolation-suite/namespace-isolation.sh" ]] || fail 'installed core missing'
[[ -x "$PREFIX/namespace-isolation-suite/install.sh" ]] || fail 'installed updater missing'
[[ -x "$PREFIX/blessed-job-scripts/blessed-job-example.sh" ]] || fail 'active blessed example missing'
[[ -f "$PREFIX/policy-files/example.conf" ]] || fail 'commented policy-file example missing'
if grep -Ev '^[[:space:]]*(#|$)|^QUIET=yes$' "$PREFIX/policy-files/example.conf" | grep -q .; then
    fail 'installed policy-file example contains unexpected active directives'
fi
grep -qx 'QUIET=yes' "$PREFIX/policy-files/example.conf" || fail 'quiet default missing'
( cd -- "$PREFIX/namespace-isolation-suite" && sha256sum -c .install-manifest.sha256 >/dev/null ) || fail 'installed manifest invalid'
[[ -x "$PREFIX/blessed-job-scripts/blessed-job-quota.sh" ]] || fail 'quota blessed job missing'
for name in example quota; do
    [[ -f "$PREFIX/blessed-job-scripts/SKILL-blessed-job-$name.md" ]] || fail 'blessed companion missing'
done
ok 'shared installer creates expected layout and valid manifest'

help_out="$("$PREFIX/namespace-isolation-suite/namespace-isolation.sh" --help)"
[[ "$help_out" == *"Default: $PREFIX/blessed-job-scripts"* ]] \
    || fail 'installed suite did not auto-select sibling blessed-job root'
ok 'installed suite defaults to sibling blessed-job root'

[[ ! -e "$PREFIX/.install.lock" ]] || fail 'installer left lock behind after successful install'
manifest_before_lock_test="$(sha256sum "$PREFIX/namespace-isolation-suite/.install-manifest.sha256" | awk '{print $1}')"
mkdir -- "$PREFIX/.install.lock"
printf 'host=synthetic-test\npid=999999\n' > "$PREFIX/.install.lock/owner"
if "$INSTALL" --shared "$PREFIX" >/dev/null 2>"$TMP/locked.err"; then
    fail 'installer ignored an existing per-prefix lock'
fi
grep -q 'installer lock already exists' "$TMP/locked.err" || fail 'installer lock failure diagnostic missing'
[[ -d "$PREFIX/.install.lock" ]] || fail 'installer removed a lock it did not own'
[[ "$(sha256sum "$PREFIX/namespace-isolation-suite/.install-manifest.sha256" | awk '{print $1}')" == "$manifest_before_lock_test" ]] \
    || fail 'locked installer attempt changed managed core'
rm -rf -- "$PREFIX/.install.lock"
ok 'per-prefix installer lock prevents concurrent updates without altering the core'

printf '\n# local quota customization\n' >> "$PREFIX/blessed-job-scripts/blessed-job-quota.sh"
quota_before="$(sha256sum "$PREFIX/blessed-job-scripts/blessed-job-quota.sh" | awk '{print $1}')"
printf '\n# local blessed customization\n' >> "$PREFIX/blessed-job-scripts/blessed-job-example.sh"
printf '\n# local policy-file customization\n' >> "$PREFIX/policy-files/example.conf"
blessed_before="$(sha256sum "$PREFIX/blessed-job-scripts/blessed-job-example.sh" | awk '{print $1}')"
policy_before="$(sha256sum "$PREFIX/policy-files/example.conf" | awk '{print $1}')"

# Update from the installed copy itself. This exercises replacement of the
# currently executing managed suite while preserving user-managed siblings.
"$PREFIX/namespace-isolation-suite/install.sh" --shared "$PREFIX" >/dev/null 2>"$TMP/second.err"
[[ "$(sha256sum "$PREFIX/blessed-job-scripts/blessed-job-example.sh" | awk '{print $1}')" == "$blessed_before" ]] \
    || fail 'installer overwrote active blessed script'
[[ "$(sha256sum "$PREFIX/policy-files/example.conf" | awk '{print $1}')" == "$policy_before" ]] \
    || fail 'installer overwrote policy file'
( cd -- "$PREFIX/namespace-isolation-suite" && sha256sum -c .install-manifest.sha256 >/dev/null ) || fail 'updated manifest invalid'
[[ ! -e "$PREFIX/.install.lock" ]] || fail 'installer left lock behind after update'
ok 'installer update preserves user-managed blessed scripts and policy files'

[[ "$(sha256sum "$PREFIX/profiles/project.conf" | awk '{print $1}')" == "$legacy_before" ]] \
    || fail 'installer changed a legacy policy'
ok 'legacy profiles directory preserved during install and update'

[[ "$(sha256sum "$PREFIX/blessed-job-scripts/blessed-job-quota.sh" | awk '{print $1}')" == "$quota_before" ]] || fail 'quota script overwritten'
