"""Submission environment is data until the final isolated workload exec.

Never use this snapshot as the environment of an out-of-namespace subprocess.
Keep scheduler/runtime state even when a captured counterpart has no runtime
replacement: a parent's array/task identifiers must not reappear in a child.
"""
import json

from nsi_sbatch_options import ENV, UNSUPPORTED_ENV

MAX_ENVIRONMENT = 1024 * 1024
SITE_SLURM = {'SLURM_HOME', 'SLURM_ACCOUNT'}
RUNTIME_NAMES = {
    'HOME', 'USER', 'LOGNAME', 'SHELL', 'HOSTNAME', 'PWD', 'OLDPWD',
    'TMPDIR', 'TMP', 'TEMP', 'SHLVL', '_', 'SHELLOPTS', 'BASHOPTS',
}


def validate(environment):
    if not isinstance(environment, dict):
        raise ValueError('submission environment must be an object')
    for key, value in environment.items():
        if (not isinstance(key, str) or not key or '=' in key or '\0' in key
                or not isinstance(value, str) or '\0' in value):
            raise ValueError('invalid submission environment entry')
    if len(json.dumps(environment, ensure_ascii=True).encode('ascii')) > MAX_ENVIRONMENT:
        raise ValueError('submission environment exceeds 1 MiB')
    return dict(environment)


def submission_controls(environment):
    # Only the bounded parser can turn received environment data into arguments
    # for real sbatch. Include unknown SBATCH_* names so it rejects them.
    return {k: v for k, v in environment.items()
            if k.startswith('SBATCH_') or k in ENV or k in UNSUPPORTED_ENV}


def workload_environment(captured, runtime):
    captured = validate(captured)
    result = dict(runtime)
    for key, value in captured.items():
        if (key.startswith(('NAMESPACE_ISOLATION_', 'SBATCH_'))
                or (key.startswith('SLURM_') and key not in SITE_SLURM)
                or key in RUNTIME_NAMES):
            continue
        result[key] = value
    return result
