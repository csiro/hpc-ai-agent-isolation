#!/usr/bin/env python3
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
from unittest.mock import patch
root=Path(__file__).resolve().parent.parent
loader=importlib.machinery.SourceFileLoader('client',str(root/'namespace-sbatch'))
spec=importlib.util.spec_from_loader(loader.name,loader)
client=importlib.util.module_from_spec(spec); loader.exec_module(client)
with tempfile.TemporaryDirectory() as td:
    td=Path(td)
    job=td/'job with spaces.sh'; job.write_text('#!/bin/bash\ntrue\n')
    for opts in [['--parsable',str(job),'--','literal'],['--parsable','--',str(job),'--','literal']]:
        with patch.object(client.socket,'socket'), patch.object(client,'send_message') as send, patch.object(client,'recv_message',return_value={'ok':True,'stdout':'12345\n','returncode':0}), patch.dict(os.environ,{'NAMESPACE_ISOLATION_SBATCH_SOCKET':'test','NSI_CAPTURE_PROBE':'literal value'}):
            assert client.main(opts)==0
            req=send.call_args[0][1]
            assert req['environment']['NSI_CAPTURE_PROBE']=='literal value'
            assert req['options']==['--parsable'] and req['script_args']==['--','literal']
    for opts in [['--parsable','--wrap=true'],['--parsable','--wrap=true','--',str(job)],['--pars',str(job)]]:
        try: client.main(opts)
        except SystemExit as exc: assert exc.code==2
        else: raise AssertionError(opts)
print('ok: SDK parsable syntax, literal script arguments and rejected options')
