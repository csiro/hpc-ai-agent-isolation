#!/usr/bin/env bash
# Real mount enforcement plus descriptor handoff; does not submit Slurm jobs.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
T=$(mktemp -d "$HOME/.cache/nsi-streams-test.XXXXXX")
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/ro" "$T/rw" "$T/hidden" "$T/blessed"
printf keep > "$T/ro/existing"
printf secret > "$T/hidden/input"
mkfifo "$T/rw/fifo"
python3 - "$ROOT" "$T" <<'PY'
import os,sys,json,subprocess
from pathlib import Path
root,t=map(Path,sys.argv[1:]);sys.path.insert(0,str(root))
from nsi_job_streams import encode,blessed_streams
policy=['--quiet','--blessed-dir',str(t/'blessed'),'--rw',str(t),'--ro',str(t/'ro'),'--hide',str(t/'hidden')]
iso=str(root/'namespace-isolation.sh');tool=str(root/'nsi_job_streams.py')
base={'version':1,'cwd':str(t),'mode':'truncate','input':'/dev/null','output':str(t/'rw/out'),'error':None}
for label,changes,allowed in [('rw',{},True),('ro-existing',{'output':str(t/'ro/existing')},False),('ro-create',{'output':str(t/'ro/new')},False),('hidden-output',{'output':str(t/'hidden/new')},False),('hidden-input',{'input':str(t/'hidden/input')},False),('fifo',{'output':str(t/'rw/fifo')},False)]:
    meta=dict(base,**changes)
    p=subprocess.run([iso]+policy+['--no-submissions','--',sys.executable,tool,'exec',encode(meta),'--','/bin/sh','-c','printf application'],stdout=subprocess.PIPE, stderr=subprocess.PIPE,timeout=60)
    assert (p.returncode==0)==allowed,(label,p.stderr)
    try:
        fds=blessed_streams(meta,{'isolation_script':iso,'policy_args':policy},dict(os.environ))
    except (ValueError,OSError):
        assert not allowed,label
    else:
        assert allowed,label
        os.write(fds[1],b'blessed outside');[os.close(fd) for fd in fds]
    print('ok: protected and blessed stream policy:',label)
assert (t/'ro/existing').read_text()=='keep'
assert not (t/'ro/new').exists() and not (t/'hidden/new').exists()
# Parent remains outside the mount policy after handoff.
(t/'ro/parent-write').write_text('outside')
print('ok: blessed parent remains outside isolation; rejected targets unchanged')
p=subprocess.run([iso]+policy+['--no-submissions','--','/bin/bash','-c','"$NAMESPACE_ISOLATION_POLICY_COMMAND"'],stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
assert p.returncode==0,p.stderr
assert 'RO    '+str(t/'ro') in p.stdout and 'RW    '+str(t) in p.stdout,p.stdout
assert str(t/'hidden') not in p.stdout and 'Namespace established:' not in p.stdout,p.stdout
assert 'sbatch: blocked' in p.stdout and 'QUIET=yes' in p.stdout,p.stdout
assert not p.stderr,p.stderr
print('ok: on-demand policy summary works with quiet and no submission helper')
PY
