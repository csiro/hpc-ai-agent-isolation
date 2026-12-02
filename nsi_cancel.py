"""Narrow cancellation authority: owner UID AND exact server-fixed scope marker.

Comments are labels, not credentials. Same-account host access remains outside
this opt-in boundary. Query and cancel are not an atomic scheduler operation;
job completion between them is normal, and job-id reuse is a residual race.
"""
import os
import re
import subprocess

SCOPE = re.compile(r'[0-9a-f]{16,64}\Z')
JOB = re.compile(r'[1-9][0-9]{0,19}\Z')
CLUSTER = re.compile(r'[A-Za-z0-9][A-Za-z0-9_-]{0,63}\Z')


def marker(scope):
    if not SCOPE.fullmatch(scope):
        raise ValueError('JOB_SCOPE_ID must be 16-64 lowercase hexadecimal characters')
    return 'nsi:' + scope + ';'


def handle_cancel(req, cfg):
    prefix = marker(getattr(cfg, 'job_scope_id', ''))
    jobs = req.get('jobs'); cluster = req.get('cluster')
    if not isinstance(jobs, list) or not 1 <= len(jobs) <= 32 or any(not isinstance(x,str) or not JOB.fullmatch(x) for x in jobs):
        raise ValueError('cancel requires 1-32 explicit whole-job IDs (array master IDs allowed)')
    if cluster is not None and (not isinstance(cluster,str) or not CLUSTER.fullmatch(cluster) or cluster.lower() == 'all'):
        raise ValueError('cancel requires one explicit cluster name, not all')
    jobs = list(dict.fromkeys(jobs))
    scancel = getattr(cfg, 'real_scancel', '')
    squeue = getattr(cfg, 'real_squeue', '')
    if not scancel or not squeue:
        raise ValueError('scoped cancellation tools are unavailable')
    # Host helper settings, not client-provided env. Filters/signals inherited
    # from SCANCEL_* or SQUEUE_* must not change the operation or its evidence.
    env = {k:v for k,v in os.environ.items() if not k.startswith(('SCANCEL_', 'SQUEUE_')) and k != 'SLURM_CLUSTERS'}
    env['LC_ALL'] = 'C'
    selection = [] if cluster is None else ['--clusters=' + cluster]
    query = subprocess.run([squeue] + selection + ['--local', '--all', '--noheader', '--array',
        '--states=all', '--jobs=' + ','.join(jobs), '--format=%F|%U|%k'],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=30)
    if query.returncode:
        raise ValueError('cannot verify cancellation targets: ' + query.stderr.strip())
    seen = set()
    for line in query.stdout.splitlines():
        parts = line.split('|', 2)
        if len(parts) != 3:
            raise ValueError('unrecognised scheduler response; cancellation refused')
        job, uid, comment = parts
        if job not in jobs or uid != str(cfg.owner_uid) or not comment.startswith(prefix):
            raise ValueError('job owner or scope mismatch; cancellation refused')
        seen.add(job)
    if seen != set(jobs):
        raise ValueError('job not found or no longer active; no cancellation issued')
    result = subprocess.run([scancel] + selection + ['--ctld'] + jobs,
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=30)
    return {'ok':result.returncode == 0, 'returncode':result.returncode,
            'stdout':result.stdout, 'stderr':result.stderr}
