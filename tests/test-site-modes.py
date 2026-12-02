#!/usr/bin/env python3
"""Exercise site-mode selection and gate refusal with isolated test doubles."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
root=Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory() as td:
    td=Path(td)
    for name in ['namespace-ssh-entrypoint','namespace-policy-file.sh','namespace-ssh-command']:
        shutil.copy2(root/name,td/name)
    (td/'ssh-site').mkdir()
    (td/'ssh-site/csiro-bash-env').write_text('unset BASH_ENV\nexport TEST_CURATED=yes\n')
    gate=td/'gate'
    gate.write_text('#!/bin/sh\nexit 0\n'); gate.chmod(0o700)
    entry=td/'namespace-ssh-entrypoint'
    entry.write_text(entry.read_text().replace('CSIRO_LOGIN_CHECK=/apps/scutils/etc/startup/sc.common.login',f'CSIRO_LOGIN_CHECK={gate}'))
    iso=td/'namespace-isolation.sh'
    iso.write_text('#!/bin/bash\nwhile [[ $1 != -- ]]; do shift; done\nshift\nexec "$@"\n'); iso.chmod(0o700)
    policy=td/'policy'; policy.touch(mode=0o600)
    env=dict(os.environ,SSH_ORIGINAL_COMMAND='printf "%s" "${TEST_CURATED-no}"')
    for mode, expected in [('none','no'),('csiro-login','no'),('csiro-fallback','yes')]:
        policy.write_text(f'SITE_INIT={mode}\n')
        p=subprocess.run([str(entry),'--policy-file',str(policy)],env=env,stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
        assert p.returncode==0 and p.stdout==expected,(mode,p)
        p=subprocess.run([str(root/'namespace-isolation.sh'),'--policy-file',str(policy),'--help'],stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        assert p.returncode==0
    gate.write_text('#!/bin/sh\nexit 1\n')
    for mode in ['csiro-login','csiro-fallback']:
        policy.write_text(f'SITE_INIT={mode}\n')
        p=subprocess.run([str(entry),'--policy-file',str(policy)],env=env,stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
        assert p.returncode!=0 and not p.stdout and 'refused' in p.stderr,p
    policy.write_text('SITE_INIT=invalid-mode\n')
    for command in [[str(entry),'--policy-file',str(policy)], [str(root/'namespace-isolation.sh'),'--policy-file',str(policy),'--help']]:
        p=subprocess.run(command,env=env,stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
        assert p.returncode!=0 and 'csiro-login' in p.stderr,p
print('ok: both site modes, curated setup selection, gate refusal, invalid value rejection')
