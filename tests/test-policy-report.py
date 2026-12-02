#!/usr/bin/env python3
"""Summary redaction, quiet-independent output and no-submission reporting."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root/'namespace-isolation.sh').read_text()
functions = '\n'.join(name+'() {'+source.split(name+'() {',1)[1].split('\n}',1)[0]+'\n}'
                      for name in ['report_default_path','format_policy_report'])
with tempfile.TemporaryDirectory() as td:
    t = Path(td)
    for name in ['home/.cache', 'home/.ssh', 'hidden', 'hidden/allowed', 'suite', 'blessed']:
        (t/name).mkdir(parents=True, exist_ok=True)
    p = subprocess.run(['bash','-eu','-c',functions+'''
base=$1
HOST_HOME="$base/home"; SSH_DIR="$HOST_HOME/.ssh"
SUITE_DIR="$base/suite"; BLESSED_DIR="$base/blessed"
NO_DEFAULT_HOME_RW=0; DEFAULT_RW_HOME=("$HOST_HOME/.cache")
HIDE_PATHS=("$HOST_HOME/.cache" "$base/hidden")
RO_PATHS=("$base/hidden/allowed"); RW_PATHS=()
NO_SUBMISSIONS=1; JOB_SCOPE_ID=test; ALLOW_SRUN=1; ALLOW_SSH=0
SBATCH_SPOOL_DIR=""; QUIET=1; QUIET_GROUPS=0
format_policy_report
''','test',td],stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
    assert p.returncode == 0, p.stderr
    lines = p.stdout.splitlines()
    assert 'RO    '+str(t/'hidden/allowed') in lines
    assert not any(line.endswith(str(t/'hidden')) or line.endswith(str(t/'home/.cache')) for line in lines)
    assert all(x in lines for x in ['sbatch: blocked','scancel: blocked','srun: blocked','QUIET=yes'])
    env = dict(os.environ, NAMESPACE_ISOLATION_ACTIVE='1', NAMESPACE_ISOLATION_POLICY_REPORT=p.stdout.rstrip())
    out = subprocess.run([str(root/'namespace-policy')],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
    assert out.returncode == 0 and out.stdout == p.stdout and not out.stderr, out
    env.pop('NAMESPACE_ISOLATION_ACTIVE')
    out = subprocess.run([str(root/'namespace-policy')],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    assert out.returncode != 0 and not out.stdout
print('ok: quiet-independent policy summary omits hidden paths and works without a helper')
