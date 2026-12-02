#!/usr/bin/env python3
from pathlib import Path
import subprocess
import tempfile
root=Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory() as td:
    td=Path(td)
    quota=td/'fake-quota'; quota.write_text('printf "quota report\\n"\n');quota.chmod(0o700)
    script=td/'blessed';script.write_text((root/'blessed-job-scripts/blessed-job-quota.sh').read_text().replace('readonly QUOTA=/usr/local/bin/quota',f'readonly QUOTA={quota}'));script.chmod(0o700)
    p=subprocess.run([str(script)],stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
    assert p.returncode==0 and p.stdout=='quota report\n' and not p.stderr,p
    quota.write_text('printf "backend failed\\n" >&2\nexit 0\n')
    p=subprocess.run([str(script)],stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
    assert p.returncode==1 and 'incomplete' in p.stderr,p
    quota.write_text('exit 7\n')
    assert subprocess.run([str(script)],stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode==7
    p=subprocess.run([str(script),'--input','arbitrary'],stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    assert p.returncode==2
print('ok: quota report streams, diagnostic detection, backend status and rejected arguments')
