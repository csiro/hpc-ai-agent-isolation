#!/usr/bin/env python3
"""Environment precedence and actual launcher exec, without pretending to mount."""
import base64
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import nsi_job_environment as envmod
spec = importlib.util.spec_from_file_location('helper', ROOT/'namespace-sbatch-helper.py')
helper = importlib.util.module_from_spec(spec); spec.loader.exec_module(helper)

class Environment(unittest.TestCase):
    def test_validation_and_precedence(self):
        for invalid in [[], {'x': 1}, {'': 'x'}, {'a=b': 'x'}, {'a': '\0'}, {'a': 'x' * envmod.MAX_ENVIRONMENT}]:
            with self.assertRaises(ValueError): envmod.validate(invalid)
        runtime = {'SLURM_JOB_ID':'200', 'NAMESPACE_ISOLATION_SBATCH_SOCKET':'new',
                   'HOME':'/destination/home', 'TMPDIR':'/job/tmp', 'SBATCH_ACCOUNT':'effective', 'PATH':'/usr/bin'}
        captured = dict.fromkeys(runtime, 'stale')
        captured.update(SLURM_ARRAY_TASK_ID='9', NAMESPACE_ISOLATION_FAKE='x', TMP='old',
                        SBATCH_OUTPUT='old', MODULEPATH='/modules', PATH='/apps/bin:/usr/bin', SLURM_HOME='/cm/slurm')
        result = envmod.workload_environment(captured, runtime)
        for key in runtime:
            if key != 'PATH': self.assertEqual(result[key], runtime[key])
        for key in ['SLURM_ARRAY_TASK_ID','NAMESPACE_ISOLATION_FAKE','SBATCH_OUTPUT','TMP']:
            self.assertNotIn(key, result)
        self.assertEqual(result['MODULEPATH'], '/modules')
        self.assertEqual(result['PATH'], captured['PATH'])
        self.assertEqual(result['SLURM_HOME'], '/cm/slurm')

    def test_replay_after_bootstrap_and_streams(self):
        with tempfile.TemporaryDirectory() as td:
            t = Path(td)
            startup = t/'startup.sh'
            startup.write_text('printf "startup:%s\\n" "$NAMESPACE_ISOLATION_ACTIVE"\n')
            # Transport-only harness: verifies the bootstrap gets no captured
            # startup variables; hpc-slurm verifies the actual mount boundary.
            iso = t/'iso'
            iso.write_text('#!/bin/bash\n[[ -z ${BASH_ENV-} && -z ${MODULEPATH-} ]] || exit 91\nexport NAMESPACE_ISOLATION_ACTIVE=1\nwhile [[ $1 != -- ]]; do shift; done\nshift\nexec "$@"\n')
            iso.chmod(0o700)
            captured = {'BASH_ENV':str(startup), 'MODULEPATH':'/captured/modules',
                        'BASH_FUNC_module%%':'() { printf "module:%s\\n" "$MODULEPATH"; }',
                        'SLURM_JOB_ID':'old', 'SLURM_ARRAY_TASK_ID':'7',
                        'NAMESPACE_ISOLATION_ACTIVE':'wrong'}
            source = b'#!/bin/bash\nmodule list\nprintf "id:%s array:%s\\n" "$SLURM_JOB_ID" "${SLURM_ARRAY_TASK_ID-unset}"\nexit 7\n'
            streams = {'version':1,'cwd':td,'input':'/dev/null','output':'result-%j','error':None,'mode':'truncate'}
            # Use several values to exceed argv's per-string limit without
            # exceeding that limit for any individual environment entry.
            for i in range(20): captured['LONG_'+str(i)] = 'x'*10000
            job = t/'job'
            job.write_bytes(helper.transform_protected_script(source, [], 'job', str(ROOT/'namespace-job-launcher'), str(iso), [], streams, captured))
            runtime = {'PATH':'/usr/bin:/bin', 'HOME':td, 'SLURM_JOB_ID':'200'}
            p = subprocess.run([sys.executable, str(ROOT/'namespace-job-launcher'), str(job)], env=runtime, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(p.returncode, 7, p.stderr)
            self.assertEqual(p.stdout, b'')
            self.assertEqual((t/'result-200').read_text(), 'startup:1\nmodule:/captured/modules\nid:200 array:unset\n')

    def test_helper_separates_environment_and_blessed(self):
        with tempfile.TemporaryDirectory() as td:
            t = Path(td); blessed = t/'blessed'; blessed.mkdir()
            iso = t/'iso'
            iso.write_text('#!/bin/sh\nwhile [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n'); iso.chmod(0o700)
            sbatch = t/'sbatch'
            sbatch.write_text('#!'+sys.executable+'\nimport os,sys,json\nopen("capture", "w").write(json.dumps({"env":dict(os.environ),"args":sys.argv,"body":sys.stdin.read()}))\nprint("200")\n'); sbatch.chmod(0o700)
            cfg = types.SimpleNamespace(blessed_dir=str(blessed), blessed_dir_fd=os.open(blessed, os.O_RDONLY|os.O_DIRECTORY), isolation_script=str(iso), policy_arg=['--quiet'], spool_dir=td, real_sbatch=str(sbatch), job_launcher=str(ROOT/'namespace-job-launcher'), blessed_job_launcher=str(ROOT/'blessed-job-launcher'), job_scope_id='')
            captured = {'PATH':'/untrusted', 'PYTHONPATH':'/untrusted', 'BASH_ENV':'/untrusted', 'LD_PRELOAD':'/untrusted', 'SBATCH_ACCOUNT':'request', 'SBATCH_OUTPUT':'application-%j', 'BASH_FUNC_module%%':'() { echo fake; }'}
            try:
                for kind in ['protected', 'blessed']:
                    script = (blessed if kind == 'blessed' else t)/'job'
                    source = b'#!/bin/bash\necho hello\n'; script.write_bytes(source)
                    request = dict(version=1, action='submit', options=['--parsable'], script_args=[], script_path=str(script), script_name='job', cwd=td, script_b64=base64.b64encode(source).decode(), environment=captured)
                    with patch.dict(os.environ, {'PATH':'/usr/bin:/bin', 'SBATCH_ACCOUNT':'helper'}, clear=True):
                        result = helper.handle_submit(request, cfg)
                    self.assertEqual(result['returncode'], 0, result)
                    record = json.loads((t/'capture').read_text())
                    self.assertEqual(record['env']['PATH'], '/usr/bin:/bin')
                    for key in ['PYTHONPATH','BASH_ENV','LD_PRELOAD','BASH_FUNC_module%%','SBATCH_OUTPUT']:
                        self.assertNotIn(key, record['env'])
                    self.assertIn('--account=request', record['args'])
                    meta = json.loads(base64.b64decode(record['body'].splitlines()[1].split('=',1)[1]))
                    if kind == 'protected': self.assertEqual(meta['environment'], captured)
                    else: self.assertNotIn('environment', meta)
                request['environment']['SBATCH_EXPORT'] = 'ALL'
                with self.assertRaises(ValueError): helper.handle_submit(request, cfg)
            finally: os.close(cfg.blessed_dir_fd)

if __name__ == '__main__': unittest.main(verbosity=2)
