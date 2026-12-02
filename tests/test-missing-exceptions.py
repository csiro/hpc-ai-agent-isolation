#!/usr/bin/env python3
from pathlib import Path
import subprocess
import tempfile
r=Path(__file__).resolve().parent.parent
s=(r/'namespace-isolation.sh').read_text()
funcs='\n'.join(name+'() {'+s.split(name+'() {',1)[1].split('\n}',1)[0]+'\n}' for name in ['suite_message','missing_exception_is_safe','validate_policy_directory','omit_missing_exceptions'])
with tempfile.TemporaryDirectory() as td:
 p=subprocess.run(['bash','-eu','-c',funcs+'''
base=$1; mkdir "$base/hidden" "$base/exposed"
SUITE_DIR=/trusted-suite; BLESSED_DIR=/trusted-blessed; QUIET=0
HIDE_PATHS=("$base/hidden")
RO_PATHS=("$base/hidden/deep/missing-ro")
RW_PATHS=("$base/hidden/deep/missing-rw")
validate_policy_directory RO "${RO_PATHS[0]}"
validate_policy_directory RW "${RW_PATHS[0]}"
omit_missing_exceptions
[[ ${#RO_PATHS[@]} == 0 && ${#RW_PATHS[@]} == 0 ]]
! missing_exception_is_safe "$base/outside"
# Exposed ancestor makes skipping unsafe, even under HIDE.
RW_PATHS=("$base/hidden/deep")
! missing_exception_is_safe "$base/hidden/deep/missing-ro"
RW_PATHS=()
ln -s "$base/exposed" "$base/hidden/link"
! missing_exception_is_safe "$base/hidden/link/missing"
touch "$base/hidden/file"
! missing_exception_is_safe "$base/hidden/file"
! missing_exception_is_safe "$base/hidden/file/child"
# Protected sources remain mandatory via validate_common; no exception filtering.
''','test',td],stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
 assert p.returncode==0,p
 assert p.stderr.count('WARNING: skipping unavailable')==2,p
print('ok: missing hidden exceptions; exposed ancestors, symlink escape and non-directories rejected')
