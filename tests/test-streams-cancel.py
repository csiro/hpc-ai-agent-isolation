#!/usr/bin/env python3
"""Real local file/descriptor tests; fake isolation is ONLY a transport harness.
Mount-policy enforcement is covered separately by hpc-streams, never simulated
by chmod (test runners can be root).
"""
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
sys.path.insert(0,str(ROOT))
import nsi_sbatch_options as opts
import nsi_job_streams as streams
import nsi_cancel as cancel
spec = importlib.util.spec_from_file_location('helper',ROOT/'namespace-sbatch-helper.py')
helper = importlib.util.module_from_spec(spec); spec.loader.exec_module(helper)

class Parser(unittest.TestCase):
    def test_sdk_and_precedence(self):
        script = b'''#!/bin/bash
#SBATCH --job-name=probe
#SBATCH --account=OD-239291
#SBATCH --ntasks-per-node=1 --cpus-per-task=1
#SBATCH --mem=200MB
#SBATCH --time=0:02:00
#SBATCH --partition=io
#SBATCH --job-name=claude-science-09178562
#SBATCH --output='/scratch3/a directory/job'/slurm-%j.out
printf hello
#SBATCH --wrap=not-a-directive
'''
        body, args, meta, env = opts.prepare(script,['--parsable'],{'SBATCH_ACCOUNT':'env-account','SLURM_HOME':'/cm/slurm'},'/work','job.sh')
        self.assertIn('--job-name=claude-science-09178562',args)
        self.assertIn('--account=env-account',args)
        self.assertEqual(meta['output'],'/scratch3/a directory/job/slurm-%j.out')
        self.assertEqual(env,{'SLURM_HOME':'/cm/slurm','SBATCH_ACCOUNT':'env-account'})
        self.assertIn(b'#SBATCH --wrap=not-a-directive',body)
        self.assertNotIn(b'#SBATCH --output',body)
        _, args, meta, _ = opts.prepare(script,['-A','cli','--output=other'],{'SBATCH_ACCOUNT':'env'},'/work','job.sh')
        self.assertIn('--account=cli',args); self.assertEqual(meta['output'],'other')
    def test_nested_account(self):
        script = b'#!/bin/bash\n#SBATCH --account=directive\n'
        for cli, original, expected in [([], {}, 'directive'),
                ([], {'SBATCH_ACCOUNT':'env-account'}, 'env-account'),
                (['--account=cli-account'], {'SBATCH_ACCOUNT':'env-account'}, 'cli-account')]:
            with self.subTest(expected=expected):
                parentenv = dict(original, SBATCH_OUTPUT='parent-%j.out')
                _, args, _, jobenv = opts.prepare(script, cli, parentenv, '/w', 'parent')
                self.assertIn('--account=' + expected, args)
                self.assertEqual(jobenv['SBATCH_ACCOUNT'], expected)
                self.assertNotIn('SBATCH_OUTPUT', jobenv)
                _, childargs, streams, _ = opts.prepare(b'#!/bin/bash\n', [], jobenv, '/w', 'child')
                self.assertIn('--account=' + expected, childargs)
                self.assertEqual(streams['output'], 'slurm-%j.out')
    def test_rejections(self):
        for args in [['--out=x'],['-ox'],['--wrap=x'],['--chdir=/tmp'],[':'],['--export-file=/x'],['--export=NONE'],['--exclusive=user'],['--time'],['--time','--output=x']]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                opts.prepare(b'#!/bin/bash\n',args,{},'/w','x')
        for env in [{'SBATCH_UNKNOWN':'x'},{'SBATCH_EXPORT':'NONE'},{'SLURM_EXPORT_ENV':'ALL'},{'SBATCH_CLUSTERS':'a','SLURM_CLUSTERS':'b'}]:
            with self.assertRaises(ValueError): opts.prepare(b'#!/bin/bash\n',[],env,'/w','x')
        for directive in ['#PBS -o /x','#SBATCH --output="unclosed','#SBATCH --output=a\\ b','#DW foo']:
            with self.assertRaises(ValueError): opts.prepare(('#!/bin/bash\n'+directive+'\n').encode(),[],{},'/w','x')
        for value in ['a-%x','a-%02j','a-%','a-%J']:
            with self.assertRaises(ValueError): opts.validate_pattern(value)
    def test_array(self):
        _, args, meta, _ = opts.prepare(b'#!/bin/bash\n',['--array=1-3','--test-only'],{},'/w','x')
        self.assertEqual(meta['output'],'slurm-%A_%a.out')
        self.assertEqual(streams.expand(meta['output'],{'SLURM_JOB_ID':'43','SLURM_ARRAY_JOB_ID':'42','SLURM_ARRAY_TASK_ID':'2'}),'slurm-42_2.out')
        self.assertEqual(streams.expand('%%j-%j',{'SLURM_JOB_ID':'12'}),'%j-12')

class Policy(unittest.TestCase):
    def test_policy_options(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/'policy';path.write_text('SBATCH_SPOOL_DIR=/shared/spool\nJOB_SCOPE_ID=0123456789abcdef\n');path.chmod(0o600)
            p=subprocess.run(['bash','-eu','-c','source "$1"; load_policy_file "$2"; printf "%s\\n" "${POLICY_FILE_EXPANDED_ARGS[@]}"','test',str(ROOT/'namespace-policy-file.sh'),str(path)],stdout=subprocess.PIPE, stderr=subprocess.PIPE,universal_newlines=True)
            self.assertEqual(p.returncode,0,p.stderr)
            self.assertEqual(p.stdout.splitlines(),['--sbatch-spool-dir','/shared/spool','--job-scope-id','0123456789abcdef'])
            for body in ['JOB_SCOPE_ID=short\n','SBATCH_SPOOL_DIR=relative\n','SBATCH_SPOOL_DIR=/shared/%j\n']:
                path.write_text(body)
                p=subprocess.run(['bash','-eu','-c','source "$1"; load_policy_file "$2"','test',str(ROOT/'namespace-policy-file.sh'),str(path)],stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                self.assertNotEqual(p.returncode,0)


class Streams(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.root=Path(self.tmp.name)
        self.cwd=os.getcwd(); os.chdir(self.root)
        self.meta={'version':1,'cwd':str(self.root),'input':'/dev/null','output':'out','error':None,'mode':'append'}
    def tearDown(self):
        os.chdir(self.cwd); self.tmp.cleanup()
    def test_append_truncate_and_merge(self):
        (self.root/'out').write_text('old')
        for mode, expected in [('append','oldAB'),('truncate','AB')]:
            self.meta['mode']=mode
            fds=streams.open_streams(self.meta)
            os.write(fds[1],b'A');os.write(fds[2],b'B')
            for fd in fds: os.close(fd)
            self.assertEqual((self.root/'out').read_text(),expected)
    def test_failure_does_not_truncate(self):
        (self.root/'out').write_text('keep')
        self.meta.update(mode='truncate',error='missing-parent/err')
        with self.assertRaises(OSError): streams.open_streams(self.meta)
        self.assertEqual((self.root/'out').read_text(),'keep')
    def test_special_symlink(self):
        os.mkfifo(self.root/'fifo'); (self.root/'link').symlink_to(self.root/'target')
        for name in ['fifo','link','/dev/zero',str(self.root)]:
            self.meta['output']=name
            with self.assertRaises((ValueError,OSError)): streams.open_streams(self.meta)
    def test_blessed_transport(self):
        stub=self.root/'iso'; stub.write_text('#!/bin/sh\nwhile [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n');stub.chmod(0o700)
        env=dict(os.environ,SLURM_JOB_ID='123')
        self.meta['output']='slurm-%j.out'
        fds=streams.blessed_streams(self.meta,{'isolation_script':str(stub),'policy_args':[]},env)
        os.write(fds[1],b'outside blessed output\n')
        for fd in fds: os.close(fd)
        self.assertEqual((self.root/'slurm-123.out').read_text(),'outside blessed output\n')
        self.meta['output']='missing/failed'
        with self.assertRaises(ValueError): streams.blessed_streams(self.meta,{'isolation_script':str(stub),'policy_args':[]},env)
    def test_launchers(self):
        stub=self.root/'iso'; stub.write_text('#!/bin/sh\nwhile [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n');stub.chmod(0o700)
        source=b'#!/bin/bash\nprintf "out:%s\\n" "$1"\nprintf err\\n >&2\nexit 7\n'
        for kind in ['protected','blessed']:
            launcher=ROOT/('namespace-job-launcher' if kind=='protected' else 'blessed-job-launcher')
            fn=getattr(helper,'transform_'+kind+'_script')
            self.meta['output']=kind
            job=self.root/'job'
            job.write_bytes(fn(source,['literal space'],'x',str(launcher),str(stub),[],streams=self.meta))
            p=subprocess.run([str(launcher),str(job)],stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(p.returncode,7,p.stderr)
            self.assertEqual(p.stdout,b'')
            self.assertIn('out:literal space',(self.root/kind).read_text())

class Submission(unittest.TestCase):
    def test_reconstructed_submission_and_spool(self):
        with tempfile.TemporaryDirectory() as td:
            t=Path(td); blessed=t/'blessed';blessed.mkdir()
            iso=t/'iso';iso.write_text('#!/bin/sh\nwhile [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n');iso.chmod(0o700)
            fake=t/'sbatch'
            fake.write_text('#!'+sys.executable+'\nimport os,sys,json\nfrom pathlib import Path\nPath("capture.json").write_text(json.dumps({"argv":sys.argv[1:],"env":dict(os.environ),"body":sys.stdin.read()}))\nprint("123;cluster")\n');fake.chmod(0o700)
            cfg=types.SimpleNamespace(blessed_dir=str(blessed),blessed_dir_fd=os.open(blessed,os.O_RDONLY|os.O_DIRECTORY),isolation_script=str(iso),policy_arg=['--quiet'],spool_dir=str(t),real_sbatch=str(fake),job_launcher=str(ROOT/'namespace-job-launcher'),blessed_job_launcher=str(ROOT/'blessed-job-launcher'),job_scope_id='0123456789abcdef')
            source=b'#!/bin/bash\n#SBATCH --output="requested-%j.out"\n#SBATCH --comment=original\nprintf application\n'
            (t/'job').write_bytes(source)
            req={'version':1,'action':'submit','options':['--parsable'],'script_args':[],'script_path':str(t/'job'),'script_name':'job','cwd':str(t),'script_b64':base64.b64encode(source).decode()}
            try:
                with patch.dict(os.environ,{'SBATCH_OUTPUT':'env-%j.out','SBATCH_ACCOUNT':'test-account'},clear=True):
                    result=helper.handle_submit(req,cfg)
                self.assertEqual(result['stdout'],'123;cluster\n')
                capture=json.loads((t/'capture.json').read_text())
                args=capture['argv'];self.assertIn('--comment=nsi:0123456789abcdef;original',args)
                self.assertIn('--input=/dev/null',args);self.assertIn('--open-mode=append',args)
                self.assertNotIn('SBATCH_OUTPUT',capture['env'])
                self.assertEqual(capture['env']['SBATCH_ACCOUNT'],'test-account')
                self.assertIn('--account=test-account',args)
                self.assertNotIn('#SBATCH',capture['body'])
                meta=json.loads(base64.b64decode(capture['body'].splitlines()[1].split('=',1)[1]))
                self.assertEqual(meta['streams']['output'],'env-%j.out')
                spool=Path(meta['streams']['spool'])
                self.assertTrue((spool/'submission.json').is_file())
                self.assertTrue(any(x.startswith('--output='+str(spool)+'/startup-') for x in args))
                self.assertEqual(spool.stat().st_mode & 0o777,0o700)
            finally: os.close(cfg.blessed_dir_fd)


class Cancellation(unittest.TestCase):
    def setUp(self):
        self.cfg=types.SimpleNamespace(job_scope_id='0123456789abcdef',owner_uid=123,real_scancel='/slurm/scancel',real_squeue='/slurm/squeue')
        self.req={'jobs':['42'],'cluster':None}
    def run_query(self, output):
        return patch.object(cancel.subprocess,'run',side_effect=[types.SimpleNamespace(returncode=0,stdout=output,stderr=''), types.SimpleNamespace(returncode=0,stdout='',stderr='')])
    def test_allowed_and_environment(self):
        with self.run_query('42|123|nsi:0123456789abcdef;original\n') as run, patch.dict(os.environ,{'SCANCEL_SIGNAL':'KILL','SQUEUE_FORMAT':'evil','SLURM_CLUSTERS':'wrong'}):
            self.assertTrue(cancel.handle_cancel(self.req,self.cfg)['ok'])
            argv=run.call_args_list[1][0][0]
            self.assertEqual(argv,['/slurm/scancel','--ctld','42'])
            self.assertNotIn('SCANCEL_SIGNAL',run.call_args[1]['env'])
    def test_refusals_do_not_cancel(self):
        for response in ['', '42|124|nsi:0123456789abcdef;x\n','42|123|nsi:0000000000000000;x\n','42|123|nsi:0123456789abcdef0;x\n','43|123|nsi:0123456789abcdef;x\n','bad']:
            with self.run_query(response) as run:
                with self.assertRaises(ValueError): cancel.handle_cancel(self.req,self.cfg)
                self.assertEqual(run.call_count,1)
        for ids in [['42_1'],['42.0'],['--user=me'],[],['0']]:
            with patch.object(cancel.subprocess,'run') as run:
                with self.assertRaises(ValueError): cancel.handle_cancel({'jobs':ids},self.cfg)
                run.assert_not_called()
    def test_array_and_cluster(self):
        with self.run_query('42|123|nsi:0123456789abcdef;x\n42|123|nsi:0123456789abcdef;x\n') as run:
            cancel.handle_cancel({'jobs':['42'],'cluster':'virga'},self.cfg)
            for call in run.call_args_list: self.assertIn('--clusters=virga',call[0][0])

if __name__=='__main__': unittest.main(verbosity=2)
