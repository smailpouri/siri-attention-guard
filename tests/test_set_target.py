import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class SetTargetTests(unittest.TestCase):
    def test_set_target_preserves_other_config_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            script_dir = tmp / "scripts"
            script_dir.mkdir()
            shutil.copy(ROOT / "guard.sh", script_dir / "guard.sh")
            tmpd = tmp / "tmp"
            tmpd.mkdir()
            shared = tmpd / f"siri-attention-guard-{os.getuid()}.conf"
            shared.write_text(json.dumps({"notifyOnHide": True, "targetBundleID": "old.id"}))
            env = dict(os.environ, TMPDIR=str(tmpd))
            subprocess.run(["/bin/sh", str(script_dir / "guard.sh"), "set-target", "com.example.New"],
                           env=env, check=True, capture_output=True)
            merged = json.loads(shared.read_text())
            self.assertEqual(merged["targetBundleID"], "com.example.New")
            self.assertTrue(merged["notifyOnHide"])


if __name__ == "__main__":
    unittest.main()
