"""Bounded sbatch grammar. Unknown syntax never reaches Slurm unchanged.

We interpret only argument boundaries and stream settings, not resource values.
All active directives are removed and rebuilt as argv, avoiding a second parser
interpreting our accepted quoting differently. No shell evaluates directive text.
"""
import os
import re
import shlex

VALUES = set('comment account job-name partition time time-min mem mem-per-cpu mem-per-gpu nodes ntasks ntasks-per-node cpus-per-task cpus-per-gpu gpus gpus-per-node gpus-per-task gres gres-flags constraint clusters array dependency qos reservation licenses hint distribution signal nice begin deadline mail-type mail-user output error input open-mode'.split())
FLAGS = set('parsable test-only hold no-requeue requeue exclusive oversubscribe'.split())
ALIASES = dict(zip(['A','J','p','t','N','n','c','G','C','M','a','d','q','L','o','e','i','H'], ['account','job-name','partition','time','nodes','ntasks','cpus-per-task','gpus','constraint','clusters','array','dependency','qos','licenses','output','error','input','hold']))
STREAMS = {'input','output','error','open-mode'}
# Explicit documented names, not a generated assumption that every long option
# has a matching SBATCH_* variable. Unknown SBATCH_* settings fail closed.
ENV = {
    'SBATCH_ACCOUNT':'account', 'SBATCH_JOB_NAME':'job-name',
    'SBATCH_PARTITION':'partition', 'SBATCH_TIMELIMIT':'time',
    'SBATCH_MEM_PER_NODE':'mem', 'SBATCH_MEM_PER_CPU':'mem-per-cpu',
    'SBATCH_MEM_PER_GPU':'mem-per-gpu', 'SBATCH_ARRAY_INX':'array',
    'SBATCH_CPUS_PER_GPU':'cpus-per-gpu', 'SBATCH_GPUS':'gpus',
    'SBATCH_GPUS_PER_NODE':'gpus-per-node', 'SBATCH_GPUS_PER_TASK':'gpus-per-task',
    'SBATCH_GRES':'gres', 'SBATCH_GRES_FLAGS':'gres-flags',
    'SBATCH_CONSTRAINT':'constraint', 'SBATCH_CLUSTERS':'clusters',
    'SBATCH_QOS':'qos', 'SBATCH_RESERVATION':'reservation',
    'SBATCH_HINT':'hint', 'SBATCH_DISTRIBUTION':'distribution',
    'SBATCH_SIGNAL':'signal', 'SBATCH_NO_REQUEUE':'no-requeue',
    'SBATCH_REQUEUE':'requeue', 'SBATCH_EXCLUSIVE':'exclusive',
    'SBATCH_INPUT':'input', 'SBATCH_OUTPUT':'output', 'SBATCH_ERROR':'error',
    'SBATCH_OPEN_MODE':'open-mode', 'SLURM_CLUSTERS':'clusters', 'SLURM_HINT':'hint',
}
# These documented sbatch aliases must not silently bypass the grammar. Other
# SLURM_* entries describe the parent allocation or site environment (HOME,
# ACCOUNT etc.) and are not interpreted here as submission controls.
UNSUPPORTED_ENV = {'SLURM_EXPORT_ENV','SLURM_CPU_BIND','SLURM_MEM_BIND'}

def parse_tokens(tokens):
    result = {}
    i = 0
    while i < len(tokens):
        token = tokens[i]; i += 1
        name, eq, value = token.partition('=')
        if name.startswith('--'):
            name = name[2:]
        elif len(name) == 2 and name[0] == '-' and name[1] in ALIASES and not eq:
            name = ALIASES[name[1]]
        else:
            raise ValueError('unsupported sbatch syntax: ' + token)
        if name in VALUES:
            if not eq:
                if i == len(tokens) or tokens[i].startswith('-'):
                    raise ValueError('missing value for --' + name + '; use --name=value for a leading minus')
                value = tokens[i]; i += 1
            if not value or '\0' in value or '\n' in value or '\r' in value:
                raise ValueError('invalid value for --' + name)
        elif name in FLAGS and not eq:
            value = None
        else:
            raise ValueError('unsupported sbatch option: ' + token)
        result[name] = value
    return result

def directives(script):
    lines = script.decode('utf-8', 'surrogateescape').splitlines(keepends=True)
    settings = {}; active = True; cleaned = []
    for n, line in enumerate(lines):
        stripped = line.lstrip(' \t')
        if active and stripped.startswith(('#PBS', '#BSUB', '#BB', '#DW')):
            raise ValueError('unsupported alternate scheduler/storage directive at line ' + str(n+1))
        if active and stripped.startswith('#SBATCH'):
            body = stripped[len('#SBATCH'):]
            if not body or not body[0].isspace() or '\\' in body:
                raise ValueError('unsupported #SBATCH directive/escape at line ' + str(n+1))
            tokens = shlex.split(body, comments=True, posix=True)
            settings.update(parse_tokens(tokens))
            cleaned.append('\n')
        else:
            cleaned.append(line)
            if stripped.strip() and not stripped.startswith('#'):
                active = False
    return settings, ''.join(cleaned).encode('utf-8', 'surrogateescape')

def validate_pattern(value):
    # Narrow grammar: substitution only, no shell/env expansion or padding.
    if not isinstance(value, str) or not value or any(c in value for c in '\0\n\r'):
        raise ValueError('invalid stream filename')
    if re.search(r'%(?![jAa%])', value.replace('%%', '')):
        raise ValueError('supported stream substitutions are %j, %A, %a and %%')
    return value

def prepare(script, options, environ, cwd, default_name):
    settings, cleaned = directives(script)
    envsettings = {}
    cleanenv = dict(environ)
    for key, value in environ.items():
        if key in UNSUPPORTED_ENV or (key.startswith('SBATCH_') and key not in ENV):
            raise ValueError('unsupported submission environment setting: ' + key)
        if key not in ENV:
            continue
        name = ENV[key]
        if name in envsettings:
            raise ValueError('multiple environment aliases for --' + name)
        if name in FLAGS:
            # Keep flag semantics bounded rather than guessing numeric values.
            if value not in ('', 'yes', '1'):
                raise ValueError('unsupported flag environment value: ' + key)
            envsettings[name] = None
        else:
            envsettings.update(parse_tokens(['--' + name + '=' + value]))
        cleanenv.pop(key, None)
    settings.update(envsettings)
    settings.update(parse_tokens(options))
    # Slurm exports this environment to the job. Preserve the effective account
    # for nested submissions, including CLI/directive overrides of the original
    # account. The explicit --account argv below has the same value. Other
    # consumed controls (especially streams) must not leak into child jobs.
    if 'account' in settings:
        cleanenv['SBATCH_ACCOUNT'] = settings['account']
    settings.setdefault('job-name', default_name)
    mode = settings.get('open-mode', 'append')
    if mode not in ('append', 'truncate'):
        raise ValueError('--open-mode must be append or truncate')
    out = settings.get('output', 'slurm-%A_%a.out' if 'array' in settings else 'slurm-%j.out')
    streams = {'version':1, 'cwd':cwd, 'input':validate_pattern(settings.get('input','/dev/null')),
               'output':validate_pattern(out), 'error':None if 'error' not in settings else validate_pattern(settings['error']), 'mode':mode}
    forwarded = ['--' + k + ('' if v is None else '=' + v) for k,v in settings.items() if k not in STREAMS]
    return cleaned, forwarded, streams, cleanenv
