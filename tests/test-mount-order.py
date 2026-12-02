#!/usr/bin/env python3
"""Check mount ordering without requiring user namespaces on the test host."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / 'namespace-isolation.sh').read_text()
names = ['apply_explicit_policy', 'path_is_beneath_hidden_dir']
functions = '\n'.join(name + '() {' + source.split(name + '() {', 1)[1].split('\n}', 1)[0] + '\n}' for name in names)
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    child = base / 'child'
    grandchild = child / 'grandchild'
    grandchild.mkdir(parents=True)
    # A longer alias to the parent must not sort after its canonical child.
    aliases = base / 'aliases' / 'deep'
    aliases.mkdir(parents=True)
    alias = aliases / 'parent'
    alias.symlink_to(child, target_is_directory=True)
    for ro, rw, expected in [
        ([str(child)], [str(grandchild), tmp], [('RW', tmp), ('RO', str(child)), ('RW', str(grandchild))]),
        ([str(grandchild), tmp], [str(alias)], [('RO', tmp), ('RW', str(child)), ('RO', str(grandchild))]),
    ]:
        result = subprocess.run(['bash', '-eu', '-c', functions + '''
bind_ro() { printf 'RO:%s\\n' "$1"; }
bind_rw() { printf 'RW:%s\\n' "$1"; }
suite_message() { printf 'deferred:%s\\n' "$1"; }
HIDE_PATHS=()
n=$1; shift
RO_PATHS=("${@:1:n}"); shift "$n"
RW_PATHS=("$@")
apply_explicit_policy
HIDE_PATHS=("$TEST_HIDDEN")
apply_explicit_policy
''', 'test', str(len(ro))] + ro + rw, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, env=dict(os.environ, TEST_HIDDEN=tmp))
        assert result.returncode == 0, result.stderr
        first = [mode + ':' + path for mode, path in expected]
        second = [(mode + ':' + path if path == tmp else 'deferred:' + mode + '    ' + path) for mode, path in expected]
        assert result.stdout.splitlines() == first + second, result.stdout
print('ok: explicit RO/RW binds apply parent before child, including canonical aliases')
