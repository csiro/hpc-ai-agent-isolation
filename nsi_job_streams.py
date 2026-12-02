"""Open application streams under policy, or transfer them to a blessed parent.

Only this module opens application paths. Slurm and pre-isolation diagnostics
use private spool files. Descriptor transfer never reopens a checked path in
the parent namespace. Failure messages must stay on the original spool stderr.
"""
import array
import base64
import fcntl
import json
import os
import re
import socket
import stat
import subprocess
import sys
import tempfile

from nsi_sbatch_options import validate_pattern


def encode(meta):
    return base64.b64encode(json.dumps(meta, separators=(',', ':')).encode()).decode()


def expand(pattern, env):
    validate_pattern(pattern)
    def replacement(match):
        token = match.group(1)
        if token == '%':
            return '%'
        key = {'j':'SLURM_JOB_ID','A':'SLURM_ARRAY_JOB_ID','a':'SLURM_ARRAY_TASK_ID'}[token]
        value = env.get(key)
        if value is None and token == 'A':
            value = env.get('SLURM_JOB_ID')
        if value is None and token == 'a':
            value = '4294967294'  # Slurm's non-array NO_VAL convention.
        if not value or re.fullmatch(r'[0-9]+', value) is None:
            raise ValueError('missing/invalid job identifier: ' + key)
        return value
    return re.sub(r'%([jAa%])', replacement, pattern)


def open_streams(meta):
    if meta.get('version') != 1 or meta.get('mode') not in ('append', 'truncate'):
        raise ValueError('invalid stream metadata')
    cwd = meta.get('cwd')
    if not isinstance(cwd, str) or not os.path.isabs(cwd):
        raise ValueError('invalid stream working directory')
    # Discard any inherited cwd reference beneath a newly hidden mount.
    os.chdir('/')
    os.chdir(cwd)
    paths = [expand(meta['input'], os.environ), expand(meta['output'], os.environ)]
    paths.append(paths[1] if meta['error'] is None else expand(meta['error'], os.environ))
    paths = [os.path.abspath(p) for p in paths]
    fds = []; outputs = {}; identities = {}
    try:
        for i, path in enumerate(paths):
            if i and path in outputs:
                fds.append(os.dup(outputs[path])); continue
            # Reject special files before opening; O_NONBLOCK plus fstat handles
            # FIFO replacement races without hanging. Reject final symlinks;
            # parent-directory symlinks still resolve under the mount policy.
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                st = None
            if path != '/dev/null' and st is not None and not stat.S_ISREG(st.st_mode):
                raise ValueError('stream must be a regular file (no final symlink): ' + path)
            flags = (os.O_RDONLY if i == 0 else os.O_WRONLY | os.O_CREAT)
            flags |= os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC
            if i and meta['mode'] == 'append':
                flags |= os.O_APPEND
            fd = os.open(path, flags, 0o600)
            fds.append(fd)
            actual = os.fstat(fd)
            null = path == '/dev/null' and stat.S_ISCHR(actual.st_mode) and actual.st_rdev == os.makedev(1,3)
            if not stat.S_ISREG(actual.st_mode) and not null:
                raise ValueError('stream is not a regular file or /dev/null: ' + path)
            fcntl.fcntl(fd, fcntl.F_SETFL, fcntl.fcntl(fd, fcntl.F_GETFL) & ~os.O_NONBLOCK)
            if i:
                key = (actual.st_dev, actual.st_ino)
                if key in identities:
                    # Different path spellings/hardlinks to one output must
                    # share an offset, just like explicitly merged stderr.
                    os.close(fd)
                    fd = os.dup(identities[key]); fds[-1] = fd
                else:
                    identities[key] = fd
                outputs[path] = fd
        # Do not truncate any destination until all three opens have succeeded.
        # Creation is not transactional; earlier opens may leave empty files.
        if meta['mode'] == 'truncate':
            seen = set()
            for fd in fds[1:]:
                st = os.fstat(fd); key = (st.st_dev, st.st_ino)
                if stat.S_ISREG(st.st_mode) and key not in seen:
                    os.ftruncate(fd, 0); seen.add(key)
        return fds
    except BaseException:
        for fd in fds:
            os.close(fd)
        raise


def attach(fds):
    # All source descriptors are >= 3; attach without clobbering later sources.
    for i, fd in enumerate(fds):
        os.dup2(fd, i)
    for fd in fds:
        os.close(fd)


def blessed_streams(meta, snapshot, env):
    parent, child = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    command = [snapshot['isolation_script']] + snapshot['policy_args'] + [
        '--no-submissions', '--', sys.executable, os.path.realpath(__file__),
        'send', encode(meta), str(child.fileno())]
    fds = []
    try:
        # No helper pid/socket/ACTIVE state from the original submission.
        checkenv = {k:v for k,v in env.items() if not k.startswith('NAMESPACE_ISOLATION_')}
        with subprocess.Popen(command, env=checkenv, pass_fds=(child.fileno(),)) as process:
            child.close()
            # Poll process and socket together; no fixed timeout for slow shared
            # storage and no deadlock waiting for a failed checker to send.
            parent.settimeout(0.2)
            while True:
                try:
                    data, ancillary, flags, _ = parent.recvmsg(16, socket.CMSG_SPACE(3 * array.array('i').itemsize))
                    break
                except socket.timeout:
                    if process.poll() is not None:
                        raise ValueError('isolated stream checker failed; see startup log')
            for level, kind, raw in ancillary:
                if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                    got = array.array('i'); got.frombytes(raw[:len(raw) - len(raw)%got.itemsize]); fds.extend(got)
            if data != b'OK' or flags & socket.MSG_CTRUNC or len(fds) != 3 or process.wait() != 0:
                raise ValueError('incomplete isolated stream handoff')
        return fds
    except BaseException:
        for fd in fds:
            os.close(fd)
        raise
    finally:
        parent.close(); child.close()


def main(argv):
    if argv[0] == 'spool':
        root = argv[1]
        if not os.path.isabs(root) or '%' in root:
            raise ValueError('spool root must be absolute and contain no %')
        # Invoked under policy. Creating here tests the actual mounted view,
        # including RO mounts; no automatic RW exception is added.
        path = tempfile.mkdtemp(prefix='submission-', dir=root)
        print(json.dumps(path))
        return
    meta = json.loads(base64.b64decode(argv[1], validate=True))
    fds = open_streams(meta)
    if argv[0] == 'send':
        with socket.socket(fileno=int(argv[2])) as sock:
            sock.sendmsg([b'OK'], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', fds))])
        for fd in fds:
            os.close(fd)
    elif argv[0] == 'exec':
        tail = argv[2:]
        environment = dict(os.environ)
        if len(tail) >= 2 and tail[0] == '--environment-fd':
            from nsi_job_environment import workload_environment
            with os.fdopen(int(tail[1]), 'r') as snapshot:
                environment = workload_environment(json.load(snapshot), environment)
            tail = tail[2:]
        if len(tail) < 2 or tail[0] != '--':
            raise ValueError('invalid stream exec operation')
        attach(fds)
        os.execvpe(tail[1], tail[1:], environment)
    else:
        raise ValueError('invalid stream operation')


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except (ValueError, OSError, KeyError, TypeError, IndexError) as exc:
        print('namespace job streams: ' + str(exc), file=sys.stderr)
        sys.exit(126)
