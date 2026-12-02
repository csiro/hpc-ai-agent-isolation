#!/usr/bin/env python3
from pathlib import Path
import subprocess
import tempfile
root=Path(__file__).resolve().parent.parent
source=(root/'namespace-isolation.sh').read_text()
names=['suite_message','warn_supplementary_groups','warn_relaxations','policy_args_for_job']
functions='\n'.join(source.split(name+'() {',1)[1].split('\n}',1)[0].join([name+'() {','\n}']) for name in names)
p=subprocess.run(['bash','-eu','-c',functions+'''
QUIET=1; QUIET_GROUPS=0; ALLOW_SSH=1; ALLOW_SRUN=1
NO_DEFAULT_HOME_RW=0; BLESSED_DIR=/trusted
RW_PATHS=(); RO_PATHS=(); HIDE_PATHS=(); ALLOW_SSH_KEYS=()
suite_message status
warn_supplementary_groups
warn_relaxations
policy_args_for_job
printf 'application stderr\n' >&2
'''],stdout=subprocess.PIPE, stderr=subprocess.PIPE)
assert p.returncode==0 and b'--quiet\0' in p.stdout and p.stderr==b'application stderr\n',p
with tempfile.TemporaryDirectory() as td:
    f=Path(td)/'policy';f.write_text('QUIET=yes\n');f.chmod(0o600)
    p=subprocess.run(['bash','-eu','-c','source "$1"; load_policy_file "$2"; printf "%s\\n" "${POLICY_FILE_EXPANDED_ARGS[@]}"','test',str(root/'namespace-policy-file.sh'),str(f)],stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
    assert p.returncode==0 and '--quiet' in p.stdout,p
p=subprocess.run([str(root/'namespace-isolation.sh'),'--quiet','--not-an-option'],stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
assert p.returncode!=0 and 'ERROR:' in p.stderr,p
print('ok: quiet suppresses suite diagnostics, retains command stderr/errors and propagates in policy')
