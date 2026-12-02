#!/usr/bin/env python3
"""Exercise unconditional command masking without mounting on the test host."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / 'namespace-isolation.sh').read_text()
function = 'block_account_commands() {' + source.split('block_account_commands() {', 1)[1].split('\n}', 1)[0] + '\n}'
assert '    block_account_commands\n    enforce_slurm_cli_policy' in source
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    for directory in ('first', 'second', 'alias'):
        (base / directory).mkdir()
    targets = []
    for directory in ('first', 'second'):
        for name in ('sudo', 'passwd'):
            target = base / directory / name
            target.write_text('#!/bin/sh\nexit 0\n')
            target.chmod(0o755)
            targets.append(str(target))
    (base / 'alias' / 'sudo').symlink_to(base / 'first' / 'sudo')
    env = dict(os.environ, PATH=':'.join(str(base / d) for d in ('first', 'second', 'alias')) + ':' + os.environ['PATH'])
    for enabled in ('0', '1'):
        result = subprocess.run(['bash', '-eu', '-c', function + """
block_executable() { printf '%s\\n' "$1"; }
ALLOW_SSH=$1
ALLOW_SRUN=$1
NO_SUBMISSIONS=$1
block_account_commands
""", 'test', enabled], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        assert result.returncode == 0, result.stderr
        blocked = result.stdout.splitlines()
        assert all(blocked.count(target) == 1 for target in targets), blocked
print('ok: sudo/passwd masks cover multiple PATH entries and symlinks regardless of opt-outs')
