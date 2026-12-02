#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
HELPER="$ROOT/namespace-sbatch-helper.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/nsi-pdeath-test.XXXXXX")"
READY="$TMP/ready"
PIDFILE="$TMP/helper.pid"
BLESSED="$TMP/blessed"
mkdir -p "$BLESSED"

parent=''
helper=''
cleanup() {
    [[ -n "$helper" ]] && kill -TERM "$helper" 2>/dev/null || true
    [[ -n "$parent" ]] && kill -TERM "$parent" 2>/dev/null || true
    rm -rf -- "$TMP"
}
trap cleanup EXIT

(
    ppid=$BASHPID
    python3 "$HELPER" \
        --socket-name "nsi-test-pdeath.${UID}.${BASHPID}" \
        --owner-uid "$UID" \
        --parent-pid "$ppid" \
        --real-sbatch /bin/true \
        --job-launcher "$ROOT/namespace-job-launcher" \
        --blessed-job-launcher "$ROOT/blessed-job-launcher" \
        --isolation-script "$ROOT/namespace-isolation.sh" \
        --blessed-dir "$BLESSED" \
        --ready-file "$READY" &
    child=$!
    printf '%s\n' "$child" > "$PIDFILE"
    exec sleep 300
) &
parent=$!

for _ in {1..200}; do
    [[ -s "$READY" && -s "$PIDFILE" ]] && break
    kill -0 "$parent" 2>/dev/null || { echo "FAIL: test parent died during helper startup" >&2; exit 1; }
    sleep 0.01
done
[[ -s "$READY" && -s "$PIDFILE" ]] || { echo "FAIL: helper did not become ready" >&2; exit 1; }
helper=$(cat "$PIDFILE")
kill -0 "$helper" 2>/dev/null || { echo "FAIL: helper not alive before parent death" >&2; exit 1; }

kill -KILL "$parent"
wait "$parent" 2>/dev/null || true
parent=''

for _ in {1..200}; do
    if [[ ! -e "/proc/$helper" ]]; then
        helper=''
        echo "ok: helper exits after parent SIGKILL"
        exit 0
    fi
    state=$(awk '{print $3}' "/proc/$helper/stat" 2>/dev/null || true)
    if [[ "$state" == Z ]]; then
        helper=''
        echo "ok: helper terminated after parent SIGKILL (awaiting reap)"
        exit 0
    fi
    sleep 0.01
done

echo "FAIL: helper survived parent SIGKILL: $helper" >&2
exit 1
