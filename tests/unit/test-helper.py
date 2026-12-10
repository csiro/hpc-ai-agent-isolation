#!/usr/bin/env python3
import base64
import importlib.util
import io
import json
import os
from pathlib import Path
import stat
import tempfile
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
HELPER_PATH = ROOT / "namespace-sbatch-helper.py"
spec = importlib.util.spec_from_file_location("nsi_helper", HELPER_PATH)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class HelperPolicyTests(unittest.TestCase):
    # StringIO supplies real file iteration on Python 3.6/3.7 as well;
    # mock_open only gained iteration over read_data in Python 3.8.
    def test_mount_scan_does_not_resolve_unrelated_paths(self):
        mounts = (
            "1 0 0:1 / / rw - rootfs rootfs rw\n"
            "2 1 0:2 / /datasets/lustre/unavailable rw - lustre fs rw\n"
            "3 1 0:3 / /trusted/blessed-other rw - tmpfs tmpfs rw\n"
        )
        def resolve(path):
            if path != "/alias/blessed":
                raise AssertionError("unexpected filesystem lookup: " + path)
            return "/trusted/blessed"
        with mock.patch.object(helper.os.path, "realpath", side_effect=resolve) as realpath:
            with mock.patch("builtins.open", return_value=io.StringIO(mounts)):
                helper.reject_mounts_beneath("/alias/blessed")
            realpath.assert_called_once_with("/alias/blessed")

    def test_mount_scan_rejects_root_and_descendants_with_escapes(self):
        root = "/trusted/blessed jobs"
        for mountpoint in (r"/trusted/blessed\040jobs",
                           r"/trusted/blessed\040jobs/sub",
                           r"/trusted/blessed\040jobs/sub\134name"):
            with self.subTest(mountpoint=mountpoint):
                mounts = "1 0 0:1 / " + mountpoint + " rw - tmpfs tmpfs rw\n"
                with mock.patch.object(helper.os.path, "realpath", return_value=root) as realpath:
                    with mock.patch("builtins.open", return_value=io.StringIO(mounts)):
                        with self.assertRaisesRegex(ValueError, "must not be a mount point"):
                            helper.reject_mounts_beneath("/alias/blessed")
                    realpath.assert_called_once_with("/alias/blessed")

    def test_reject_wrap_and_abbreviations(self):
        for opt in ("--w", "--wr", "--wra", "--wrap", "--wrap=echo x"):
            with self.subTest(opt=opt), self.assertRaises(ValueError):
                helper.reject_wrap([opt])
        helper.reject_wrap(["--time=00:01:00", "-p", "gpu"])


    def test_protected_transform_preserves_body_and_args(self):
        src = b"#!/bin/bash\necho PROTECTED\n"
        policy = [
            "--hide", "/datasets",
            "--ro", "/datasets/work/my-project/inputs",
            "--rw", "/scratch3/abc123/my-project",
        ]
        out = helper.transform_protected_script(
            src,
            ["a b", "semi;colon"],
            "job.sh",
            "/trusted/namespace-job-launcher",
            "/trusted/namespace-isolation.sh",
            policy,
        )
        self.assertTrue(out.startswith(b"#!/trusted/namespace-job-launcher\n# NSI_META_B64="))
        self.assertIn(b"echo PROTECTED\n", out)
        self.assertNotIn(src.splitlines()[0], out.splitlines()[:1])
        meta_line = out.splitlines()[1]
        meta = json.loads(base64.b64decode(meta_line.split(b"=", 1)[1]).decode("utf-8"))
        self.assertEqual(meta["policy_args"], policy)

    def test_blessed_transform_uses_blessed_launcher(self):
        src = b"#!/bin/bash\necho BLESSED\n"
        out = helper.transform_blessed_script(
            src, ["x"], "blessed.sh", "/trusted/blessed-job-launcher",
            "/trusted/namespace-isolation.sh", ["--hide", "/datasets"]
        )
        self.assertTrue(out.startswith(b"#!/trusted/blessed-job-launcher\n# NSI_BLESSED_META_B64="))
        self.assertIn(b"echo BLESSED\n", out)

    def test_canonical_blessed_path_requires_containment(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "root"
            root.mkdir()
            nested = root / "sub"
            nested.mkdir()
            script = nested / "job.sh"
            script.write_text("#!/bin/bash\n")
            outside = Path(td) / "outside.sh"
            outside.write_text("#!/bin/bash\n")
            self.assertEqual(helper.canonical_blessed_path(str(script), str(root)), str(script.resolve()))
            self.assertIsNone(helper.canonical_blessed_path(str(outside), str(root)))
            self.assertIsNone(helper.canonical_blessed_path(str(root), str(root)))

    def _fake_cfg(self, td, blessed_root, sbatch_path, capture_path):
        launcher = Path(td) / "launcher"
        launcher.write_text("#!/bin/sh\nexit 0\n")
        launcher.chmod(0o755)
        iso = Path(td) / "iso"
        iso.write_text('#!/bin/sh\nwhile [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n')
        iso.chmod(0o755)
        return types.SimpleNamespace(
            blessed_dir=str(blessed_root),
            blessed_dir_fd=os.open(blessed_root, os.O_RDONLY | os.O_DIRECTORY),
            blessed_job_launcher=str(launcher),
            job_launcher=str(launcher),
            isolation_script=str(iso),
            policy_arg=[],
            real_sbatch=str(sbatch_path),
            spool_dir=str(td),
        )

    def test_blessed_submission_ignores_client_script_bytes(self):
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            root = td / "blessed"
            (root / "nested").mkdir(parents=True)
            script = root / "nested" / "blessed-job-test.sh"
            script.write_text("#!/bin/bash\necho TRUE_BLESSED_CONTENT\n")

            capture = td / "captured"
            fake = td / "sbatch"
            fake.write_text(
                "#!/bin/sh\n"
                f"cat > {capture}\n"
                "printf 'Submitted batch job 123\\n'\n"
            )
            fake.chmod(0o755)
            cfg = self._fake_cfg(td, root, fake, capture)
            cfg.policy_arg = ["--quiet"]
            try:
                req = {
                    "version": 1,
                    "action": "submit",
                    "options": [],
                    "script_args": ["literal;arg"],
                    "script_name": script.name,
                    "script_path": str(script),
                    "cwd": str(td),
                    "script_b64": base64.b64encode(
                        b"#!/bin/bash\necho CLIENT_BOGUS_CONTENT\n"
                    ).decode("ascii"),
                }
                reply = helper.handle_submit(req, cfg)
            finally:
                os.close(cfg.blessed_dir_fd)

            self.assertTrue(reply["ok"])
            self.assertEqual(reply["mode"], "blessed")
            self.assertNotIn("submitted blessed job", reply["stderr"])
            submitted = capture.read_bytes()
            self.assertIn(b"TRUE_BLESSED_CONTENT", submitted)
            self.assertNotIn(b"CLIENT_BOGUS_CONTENT", submitted)

    def test_protected_submission_uses_client_snapshot(self):
        with tempfile.TemporaryDirectory() as td_s:
            td = Path(td_s)
            root = td / "blessed"
            root.mkdir()
            outside = td / "ordinary.sh"
            outside.write_text("#!/bin/bash\necho disk-copy\n")

            capture = td / "captured"
            fake = td / "sbatch"
            fake.write_text(
                "#!/bin/sh\n"
                f"cat > {capture}\n"
                "printf 'Submitted batch job 124\\n'\n"
            )
            fake.chmod(0o755)
            cfg = self._fake_cfg(td, root, fake, capture)
            cfg.policy_arg = ["--quiet"]
            try:
                payload = b"#!/bin/bash\necho CLIENT_SNAPSHOT\n"
                req = {
                    "version": 1,
                    "action": "submit",
                    "options": [],
                    "script_args": [],
                    "script_name": outside.name,
                    "script_path": str(outside),
                    "cwd": str(td),
                    "script_b64": base64.b64encode(payload).decode("ascii"),
                }
                reply = helper.handle_submit(req, cfg)
            finally:
                os.close(cfg.blessed_dir_fd)

            self.assertTrue(reply["ok"])
            self.assertEqual(reply["mode"], "protected")
            submitted = capture.read_bytes()
            self.assertIn(b"CLIENT_SNAPSHOT", submitted)
            self.assertNotIn(b"disk-copy", submitted)


if __name__ == "__main__":
    unittest.main(verbosity=2)
