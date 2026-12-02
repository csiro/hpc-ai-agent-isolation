#!/usr/bin/env python3
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
runner = root / 'namespace-policy-run'
with tempfile.TemporaryDirectory() as td:
    td = Path(td)
    stub = td / 'isolation'
    stub.write_text('''#!/usr/bin/env python3
import os,sys
assert '--no-submissions' in sys.argv
assert not any(k.startswith('NAMESPACE_ISOLATION_') for k in os.environ)
a=sys.argv[sys.argv.index('--')+1:]
os.execvp(a[0],a)
''')
    stub.chmod(0o700)
    meta = base64.b64encode(json.dumps({'version':1,'isolation_script':str(stub), 'policy_args':['--quiet','--ro','/input with spaces']}).encode()).decode()
    env = dict(os.environ, NSI_BLESSED_POLICY_B64=meta, NAMESPACE_ISOLATION_SBATCH_SOCKET='stale')
    env.pop('NAMESPACE_ISOLATION_ACTIVE', None)
    for _ in range(2):
        p = subprocess.run([str(runner),'--','bash','-c','read -r x; printf "%s:%s" "$x" "$1"; exit 7','bash','a b; literal'], input='stdin\n', universal_newlines=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        assert p.returncode == 7 and p.stdout == 'stdin:a b; literal', p
    for payload in ['', 'invalid', base64.b64encode(b'{"version":99}').decode()]:
        p = subprocess.run([str(runner),'--metadata-b64',payload,'--','true'], env=env,stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        assert p.returncode == 126
    env['NAMESPACE_ISOLATION_ACTIVE']='1'
    assert subprocess.run([str(runner),'--','true'],env=env,stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode == 126
    # Exercise launcher metadata handoff and replacement of stale environment.
    source = '''#!/bin/bash
[[ -z ${NAMESPACE_ISOLATION_ACTIVE-} ]] || exit 40
[[ -z ${NAMESPACE_ISOLATION_SBATCH_SOCKET-} ]] || exit 41
"$NSI_BLESSED_POLICY_RUNNER" -- bash -c 'exit 9'
'''.encode()
    launchmeta = {'version':1,'original_first_line_b64':base64.b64encode(source.splitlines(True)[0]).decode(),'script_args':[], 'policy_snapshot':json.loads(base64.b64decode(meta))}
    job=td/'job'
    job.write_bytes(b'#!ignored\n# NSI_BLESSED_META_B64='+base64.b64encode(json.dumps(launchmeta).encode())+b'\n'+source.split(b'\n',1)[1])
    env['NSI_BLESSED_POLICY_B64']='stale'
    assert subprocess.run([str(root/'blessed-job-launcher'),str(job)],env=env).returncode == 9
print('ok: runner and blessed launcher transport, repeated calls, streams, statuses, invalid metadata')
