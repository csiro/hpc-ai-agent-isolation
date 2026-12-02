#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
mkdir "$TMP/namespace-isolation-suite"
cp "$ROOT/namespace-ssh-entrypoint" "$ROOT/namespace-policy-file.sh" "$TMP/namespace-isolation-suite/"
cat > "$TMP/namespace-isolation-suite/namespace-isolation.sh" <<'STUB'
#!/usr/bin/env bash
printf 'PWD=%s\n' "$PWD"
printf 'ARG=%s\n' "$@"
STUB
cp "$TMP/namespace-isolation-suite/namespace-isolation.sh" "$TMP/namespace-isolation-suite/namespace-ssh-command"
chmod +x "$TMP/namespace-isolation-suite/"namespace-*
cat > "$TMP/policy.conf" <<EOF
RW=$TMP/output with spaces
RO=$TMP/input
HIDE=/datasets
WORKDIR=$TMP
SITE_INIT=none
ALLOW_SSH=yes
ALLOW_SSH=no
EOF
chmod 600 "$TMP/policy.conf"
SSH_ORIGINAL_COMMAND='echo hello; touch forbidden' "$TMP/namespace-isolation-suite/namespace-ssh-entrypoint" --policy-file "$TMP/policy.conf" > "$TMP/result"
grep -Fxq "PWD=$TMP" "$TMP/result"
grep -Fxq "ARG=$TMP/output with spaces" "$TMP/result"
grep -Fxq 'ARG=echo hello; touch forbidden' "$TMP/result"
! grep -Fxq 'ARG=--allow-ssh' "$TMP/result"
! grep -Fxq 'ARG=--policy-file' "$TMP/result"
[[ ! -e "$TMP/forbidden" ]]
source "$ROOT/namespace-policy-file.sh"
load_policy_file "$TMP/policy.conf"
[[ "$POLICY_FILE_WORKDIR" == "$TMP" && "$POLICY_FILE_SITE_INIT" == none ]]
[[ " ${POLICY_FILE_EXPANDED_ARGS[*]} " != *' --allow-ssh '* ]]
# Both front ends reject unsafe files and invalid session keys before execution.
for bad in 'SITE_INIT=invalid' 'WORKDIR=relative' 'UNKNOWN=yes' 'RW=$(touch forbidden)'; do
    printf '%s\n' "$bad" > "$TMP/policy.conf"
    if SSH_ORIGINAL_COMMAND=true "$TMP/namespace-isolation-suite/namespace-ssh-entrypoint" --policy-file "$TMP/policy.conf" >/dev/null 2>&1; then exit 1; fi
    if "$ROOT/namespace-isolation.sh" --policy-file "$TMP/policy.conf" --help >/dev/null 2>&1; then exit 1; fi
done
printf '%s\n' 'SITE_INIT=none' > "$TMP/policy.conf"
chmod 666 "$TMP/policy.conf"
if SSH_ORIGINAL_COMMAND=true "$TMP/namespace-isolation-suite/namespace-ssh-entrypoint" --policy-file "$TMP/policy.conf" >/dev/null 2>&1; then exit 1; fi
if "$ROOT/namespace-isolation.sh" --policy-file "$TMP/policy.conf" --help >/dev/null 2>&1; then exit 1; fi
printf '%s\n' 'ok: shared policy parser and forced-SSH literal handoff'
