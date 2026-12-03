#!/usr/bin/env python3
"""Out-of-namespace Slurm submission helper.

The helper stays in the original mount namespace, owns a unique Linux abstract
AF_UNIX socket, checks SO_PEERCRED, snapshots/transforms submitted scripts, and
invokes the true sbatch binary.

Ordinary scripts are transformed to enter namespace-isolation.sh on the
compute node. Scripts whose canonical path lies beneath the configured true
blessed-job-scripts root are loaded by THIS helper from its original mount
namespace and transformed to use blessed-job-launcher instead. Client-supplied
script bytes are never trusted for a blessed submission.
"""

import argparse
import base64
import ctypes
import json
import os
import pwd
import re
import signal
import socket
import stat
import struct
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from nsi_sbatch_options import prepare
from nsi_job_environment import validate as validate_environment, submission_controls
from nsi_cancel import handle_cancel, marker

MAX_REQUEST = 16 * 1024 * 1024
MAX_SCRIPT = 8 * 1024 * 1024
PR_SET_PDEATHSIG = 1
PR_SET_DUMPABLE = 4


def set_parent_death_signal(expected_parent_pid):
    """Exit if the namespace-isolation parent disappears, even via SIGKILL.

    PR_SET_PDEATHSIG is not retroactive, so verify the parent both before and
    after arming it.  The launcher passes the expected PID explicitly, which
    also detects a helper that was reparented before it reached this point.
    """
    if expected_parent_pid <= 1:
        raise RuntimeError("invalid namespace-isolation parent PID")
    if os.getppid() != expected_parent_pid:
        raise RuntimeError("namespace-isolation parent disappeared during helper startup")

    libc = ctypes.CDLL(None, use_errno=True)
    rc = libc.prctl(PR_SET_PDEATHSIG, int(signal.SIGTERM), 0, 0, 0)
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))

    if os.getppid() != expected_parent_pid:
        raise RuntimeError("namespace-isolation parent disappeared while arming helper cleanup")


def set_nondumpable():
    """Defense in depth for /proc/<pid> inspection from sibling processes."""
    libc = ctypes.CDLL(None, use_errno=True)
    rc = libc.prctl(PR_SET_DUMPABLE, 0, 0, 0, 0)
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def recv_exact(conn, n):
    chunks = []
    left = n
    while left:
        chunk = conn.recv(left)
        if not chunk:
            raise RuntimeError("client disconnected")
        chunks.append(chunk)
        left -= len(chunk)
    return b"".join(chunks)


def recv_message(conn):
    size = struct.unpack("!Q", recv_exact(conn, 8))[0]
    if size > MAX_REQUEST:
        raise ValueError("request too large")
    return json.loads(recv_exact(conn, size).decode("utf-8"))


def send_message(conn, obj):
    data = json.dumps(obj, separators=(",", ":")).encode("utf-8")
    conn.sendall(struct.pack("!Q", len(data)) + data)


def peer_uid(conn):
    raw = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
    _pid, uid, _gid = struct.unpack("3i", raw)
    return uid


def reject_wrap(options):
    forbidden = {"--w", "--wr", "--wra", "--wrap"}
    for opt in options:
        key = str(opt).split("=", 1)[0]
        if key in forbidden:
            raise ValueError("--wrap is disabled by the isolation policy")


def _validate_script_bytes(script):
    if len(script) > MAX_SCRIPT:
        raise ValueError(f"batch script exceeds {MAX_SCRIPT} bytes")
    if b"\x00" in script:
        raise ValueError("batch script contains NUL bytes")

    nl = script.find(b"\n")
    first = script if nl < 0 else script[: nl + 1]
    rest = b"" if nl < 0 else script[nl + 1 :]
    if not first.startswith(b"#!"):
        raise ValueError("batch script must begin with a #! interpreter line")
    return first, rest


def transform_protected_script(script, args, script_name, job_launcher, isolation_script, policy_args, streams=None, environment=None):
    first, rest = _validate_script_bytes(script)
    if any(c.isspace() for c in job_launcher):
        raise ValueError("namespace-job-launcher path must not contain whitespace")

    meta = {
        "version": 1,
        "original_first_line_b64": base64.b64encode(first).decode("ascii"),
        "original_script_name": script_name,
        "script_args": args,
        "isolation_script": isolation_script,
        "policy_args": policy_args,
    }
    if streams is not None:
        meta["streams"] = streams
    if environment is not None:
        meta["environment"] = validate_environment(environment)
    meta_b64 = base64.b64encode(json.dumps(meta, separators=(",", ":")).encode("utf-8")).decode("ascii")
    return (
        f"#!{job_launcher}\n".encode("utf-8")
        + f"# NSI_META_B64={meta_b64}\n".encode("ascii")
        + (b"exit 126 # NSI_DIRECTIVE_BOUNDARY\n" if streams is not None else b"")
        + rest
    )


def transform_blessed_script(script, args, script_name, blessed_job_launcher, isolation_script, policy_args, streams=None):
    first, rest = _validate_script_bytes(script)
    if any(c.isspace() for c in blessed_job_launcher):
        raise ValueError("blessed-job-launcher path must not contain whitespace")

    meta = {
        "version": 1,
        "policy_snapshot": {"version": 1, "isolation_script": isolation_script, "policy_args": policy_args},
        "original_first_line_b64": base64.b64encode(first).decode("ascii"),
        "original_script_name": script_name,
        "script_args": args,
    }
    if streams is not None:
        meta["streams"] = streams
    meta_b64 = base64.b64encode(json.dumps(meta, separators=(",", ":")).encode("utf-8")).decode("ascii")
    return (
        f"#!{blessed_job_launcher}\n".encode("utf-8")
        + f"# NSI_BLESSED_META_B64={meta_b64}\n".encode("ascii")
        + (b"exit 126 # NSI_DIRECTIVE_BOUNDARY\n" if streams is not None else b"")
        + rest
    )


def decode_mountinfo_path(text):
    """Decode the octal escapes used in /proc/*/mountinfo path fields."""
    def repl(match):
        return chr(int(match.group(1), 8))
    return re.sub(r"\\([0-7]{3})", repl, text)


def reject_mounts_beneath(root):
    """Require blessed root to be an ordinary directory tree, not a mount tree."""
    root = os.path.realpath(root)
    with open("/proc/self/mountinfo", "r", encoding="utf-8", errors="surrogateescape") as fh:
        for line in fh:
            fields = line.split()
            if len(fields) < 5:
                continue
            # mountinfo already records mountpoints in this process's mount
            # namespace. Compare decoded paths lexically: realpath() would
            # access every unrelated mount and can hang on unavailable storage.
            # Only the trusted root above needs symlink resolution.
            mountpoint = decode_mountinfo_path(fields[4])
            try:
                contained = os.path.commonpath([root, mountpoint]) == root
            except ValueError:
                contained = False
            if contained:
                raise ValueError(
                    f"blessed-job-scripts must not be a mount point or contain mounts: {mountpoint}"
                )


def canonical_blessed_path(requested_path, root):
    """Return canonical path iff it lies strictly beneath the blessed root."""
    try:
        resolved = os.path.realpath(requested_path, strict=True)
    except TypeError:  # Python < 3.10 compatibility
        resolved = os.path.realpath(requested_path)
        if not os.path.exists(resolved):
            raise ValueError("requested blessed script does not exist")
    except OSError as exc:
        raise ValueError(f"cannot resolve requested script in helper namespace: {exc}")

    try:
        if os.path.commonpath([root, resolved]) != root or resolved == root:
            return None
    except ValueError:
        return None
    return resolved


def read_blessed_script(cfg, requested_path):
    """Load a blessed script only through the helper's retained true-root fd."""
    resolved = canonical_blessed_path(requested_path, cfg.blessed_dir)
    if resolved is None:
        return None, None

    rel = os.path.relpath(resolved, cfg.blessed_dir)
    if rel == "." or rel.startswith("../") or os.path.isabs(rel):
        return None, None

    parts = [p for p in rel.split(os.sep) if p not in ("", ".")]
    if not parts or any(p == ".." for p in parts):
        return None, None

    current_fd = os.dup(cfg.blessed_dir_fd)
    try:
        for comp in parts[:-1]:
            next_fd = os.open(
                comp,
                os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0),
                dir_fd=current_fd,
            )
            os.close(current_fd)
            current_fd = next_fd

        fd = os.open(
            parts[-1],
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0),
            dir_fd=current_fd,
        )
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise ValueError("blessed job target is not a regular file")
            chunks = []
            total = 0
            while True:
                chunk = os.read(fd, 1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > MAX_SCRIPT:
                    raise ValueError(f"blessed batch script exceeds {MAX_SCRIPT} bytes")
                chunks.append(chunk)
            script = b"".join(chunks)
        finally:
            os.close(fd)
    except OSError as exc:
        raise ValueError(f"cannot open blessed script from trusted root: {exc}")
    finally:
        os.close(current_fd)

    return resolved, script


def handle_submit(req, cfg):
    if req.get("version") != 1 or req.get("action") != "submit":
        raise ValueError("unsupported request")

    options = req.get("options")
    script_args = req.get("script_args")
    if not isinstance(options, list) or not all(isinstance(x, str) for x in options):
        raise ValueError("invalid sbatch option list")
    if not isinstance(script_args, list) or not all(isinstance(x, str) for x in script_args):
        raise ValueError("invalid script argument list")
    reject_wrap(options)

    requested_name = req.get("script_name")
    script_path = req.get("script_path")
    cwd = req.get("cwd")
    if not isinstance(requested_name, str) or not requested_name or "/" in requested_name:
        raise ValueError("invalid script name")
    if not isinstance(script_path, str) or not os.path.isabs(script_path):
        raise ValueError("invalid script path")
    if not isinstance(cwd, str) or not os.path.isabs(cwd) or not os.path.isdir(cwd):
        raise ValueError("invalid submission working directory")

    # Blessed decision and blessed file load happen entirely in the helper's
    # original mount namespace. If blessed, ignore script_b64 from the client.
    blessed_path, blessed_script = read_blessed_script(cfg, script_path)
    if blessed_path is not None:
        script = blessed_script
        script_name = os.path.basename(blessed_path)
        mode = "blessed"
    else:
        try:
            script = base64.b64decode(req.get("script_b64", ""), validate=True)
        except Exception as exc:
            raise ValueError(f"invalid script payload: {exc}")
        script_name = requested_name
        mode = "protected"
    _validate_script_bytes(script)
    captured = validate_environment(req['environment']) if 'environment' in req else None
    parser_env = dict(os.environ)
    if captured is not None:
        parser_env.update(submission_controls(captured))
    script, options, streams, parsed_env = prepare(script, options, parser_env, cwd, script_name)
    # parsed_env contains only trusted helper values plus validated submission
    # controls; arbitrary captured workload variables never enter this mapping.
    submission_env = parsed_env
    scope = getattr(cfg, 'job_scope_id', '')
    if scope:
        prefix = marker(scope)
        original_comment = next((x.split('=',1)[1] for x in options if x.startswith('--comment=')), '')
        options = [x for x in options if not x.startswith('--comment=')]
        options.append('--comment=' + prefix + original_comment)
    spool_root = getattr(cfg, 'spool_dir', '')
    if not spool_root:
        raise ValueError('submissions require SBATCH_SPOOL_DIR in the policy (and RW access)')
    if not os.path.isabs(spool_root) or '%' in spool_root:
        raise ValueError('spool directory must be absolute without %')
    stream_tool = os.path.join(os.path.dirname(os.path.realpath(__file__)), 'nsi_job_streams.py')
    checkenv = {k:v for k,v in submission_env.items() if not k.startswith('NAMESPACE_ISOLATION_')}
    check = subprocess.run([cfg.isolation_script] + cfg.policy_arg +
        ['--quiet', '--no-submissions', '--', sys.executable, stream_tool, 'spool', spool_root],
        env=checkenv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if check.returncode:
        raise ValueError('cannot create spool under filesystem policy: ' + check.stderr.decode('utf-8','replace'))
    spool = json.loads(check.stdout)
    if not isinstance(spool, str) or os.path.dirname(spool) != spool_root.rstrip('/'):
        raise ValueError('invalid spool checker response')
    streams['spool'] = spool
    transform = transform_blessed_script if mode == 'blessed' else transform_protected_script
    launcher = cfg.blessed_job_launcher if mode == 'blessed' else cfg.job_launcher
    extra = {'environment': captured} if mode == 'protected' else {}
    submitted = transform(script, script_args, script_name, launcher,
                          cfg.isolation_script, cfg.policy_arg, streams=streams, **extra)
    # No unexamined directive or submission setting can override these streams.
    # Numeric-only substitutions prevent a job name from affecting spool paths.
    pattern = 'startup-%A_%a-%j'
    cmd = [cfg.real_sbatch] + options + ['--ignore-pbs', '--input=/dev/null',
        '--open-mode=append', '--output=' + spool + '/' + pattern + '.out',
        '--error=' + spool + '/' + pattern + '.err']
    # This index survives failed startup and the submitting SSH session. Never
    # generate SDK-specific state files; their format belongs to the SDK.
    with open(os.path.join(spool, 'request.json'), 'x') as record:
        json.dump({'mode':mode, 'streams':streams, 'script':script_name}, record)

    proc = subprocess.run(
        cmd,
        input=submitted,
        env=submission_env,
        cwd=cwd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )

    stderr = proc.stderr.decode("utf-8", "replace")
    try:
        with open(os.path.join(spool, "submission.json"), "x") as record:
            json.dump({"returncode":proc.returncode, "stdout":proc.stdout.decode("utf-8","replace"), "stderr":stderr}, record)
    except OSError as exc:
        # Submission may already have succeeded. Never discard its job ID or
        # report failure solely because the diagnostic index could not be saved.
        stderr += "\nnamespace-sbatch-helper: cannot record submission result: " + str(exc) + "\n"
    if "--quiet" not in cfg.policy_arg:
        stderr = "namespace-sbatch-helper: startup logs: " + spool + "\n" + stderr
    if mode == "blessed" and "--test-only" not in options and proc.returncode == 0 and "--quiet" not in cfg.policy_arg:
        # Make the bypass visible without altering sbatch stdout / parsable job id.
        stderr = f"namespace-sbatch-helper: submitted blessed job: {blessed_path}\n" + stderr

    return {
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "stdout": proc.stdout.decode("utf-8", "replace"),
        "stderr": stderr,
        "mode": mode,
    }


def parse_args():
    p = argparse.ArgumentParser()
    p.add_argument("--spool-dir", default="")
    p.add_argument("--job-scope-id", default="")
    p.add_argument("--real-scancel", default="")
    p.add_argument("--real-squeue", default="")
    p.add_argument("--socket-name", required=True)
    p.add_argument("--owner-uid", required=True, type=int)
    p.add_argument("--parent-pid", required=True, type=int)
    p.add_argument("--real-sbatch", required=True)
    p.add_argument("--job-launcher", required=True)
    p.add_argument("--blessed-job-launcher", required=True)
    p.add_argument("--isolation-script", required=True)
    p.add_argument(
        "--blessed-dir",
        default=None,
        help="trusted blessed-job-script directory (default: $HOME/blessed-job-scripts)",
    )
    p.add_argument("--ready-file", required=True)
    p.add_argument("--policy-arg", action="append", default=[])
    return p.parse_args()


def main():
    cfg = parse_args()

    # The shell trap handles normal teardown.  PDEATHSIG handles abnormal
    # teardown, including SIGKILL of the parent, so this out-of-namespace
    # helper cannot linger with the original mount view.
    try:
        set_parent_death_signal(cfg.parent_pid)
    except (OSError, RuntimeError) as exc:
        raise SystemExit(f"cannot arm helper parent-death cleanup: {exc}")

    if cfg.blessed_dir is None:
        cfg.blessed_dir = os.path.join(pwd.getpwuid(cfg.owner_uid).pw_dir, "blessed-job-scripts")

    for path in (
        cfg.real_sbatch,
        cfg.job_launcher,
        cfg.blessed_job_launcher,
        cfg.isolation_script,
        cfg.blessed_dir,
    ):
        if not os.path.isabs(path):
            raise SystemExit(f"helper path must be absolute: {path}")
        if not os.path.exists(path):
            raise SystemExit(f"helper path does not exist: {path}")

    if not os.access(cfg.real_sbatch, os.X_OK):
        raise SystemExit(f"real sbatch is not executable: {cfg.real_sbatch}")
    if not os.access(cfg.job_launcher, os.X_OK):
        raise SystemExit(f"job launcher is not executable: {cfg.job_launcher}")
    if not os.access(cfg.blessed_job_launcher, os.X_OK):
        raise SystemExit(f"blessed job launcher is not executable: {cfg.blessed_job_launcher}")
    if not os.path.isdir(cfg.blessed_dir):
        raise SystemExit(f"blessed-job-scripts path is not a directory: {cfg.blessed_dir}")

    try:
        cfg.blessed_dir = os.path.realpath(cfg.blessed_dir, strict=True)
    except TypeError:  # Python < 3.10
        cfg.blessed_dir = os.path.realpath(cfg.blessed_dir)

    try:
        reject_mounts_beneath(cfg.blessed_dir)
    except ValueError as exc:
        raise SystemExit(str(exc))

    cfg.blessed_dir_fd = os.open(
        cfg.blessed_dir,
        os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0),
    )

    set_nondumpable()
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)

    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind("\0" + cfg.socket_name)
    server.listen(8)

    with open(cfg.ready_file, "w", encoding="ascii") as fh:
        fh.write(str(os.getpid()) + "\n")
        fh.flush()

    while True:
        conn, _ = server.accept()
        with conn:
            try:
                if peer_uid(conn) != cfg.owner_uid:
                    send_message(conn, {
                        "ok": False,
                        "returncode": 1,
                        "error": "peer UID rejected",
                        "stdout": "",
                        "stderr": "namespace-sbatch-helper: peer UID rejected\n",
                    })
                    continue
                req = recv_message(conn)
                if req.get('version') != 1:
                    raise ValueError('unsupported request version')
                reply = handle_cancel(req, cfg) if req.get('action') == 'cancel' else handle_submit(req, cfg)
            except Exception as exc:
                reply = {
                    "ok": False,
                    "returncode": 1,
                    "error": str(exc),
                    "stdout": "",
                    "stderr": f"namespace-sbatch-helper: {exc}\n",
                }
            try:
                send_message(conn, reply)
            except OSError:
                pass


if __name__ == "__main__":
    main()
