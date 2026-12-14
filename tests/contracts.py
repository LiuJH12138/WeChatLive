"""Fast public CLI contracts; no Docker daemon or real user files required."""
import json
import time
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class CLI(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.base = Path(sandbox.name)
        self.launcher = self.base / "wxlive"
        self.launcher.write_text((ROOT / "wxlive").read_text().replace(
            "docker=/usr/local/bin/docker", "docker=/usr/bin/false"))
        self.launcher.chmod(0o700)

    def test_offline_error_is_machine_readable(self):
        p = subprocess.run([self.launcher, "files", "--json"], text=True, capture_output=True)
        self.assertNotEqual(p.returncode, 0)
        self.assertTrue(p.stdout, "No JSON when Docker is unavailable")
        result = json.loads(p.stdout)
        self.assertEqual(result["files"], [])
        self.assertTrue(result["errors"][0]["error"])

    def test_bad_option_is_machine_readable(self):
        p = subprocess.run(["/usr/bin/python3","-I","-B", ROOT/"files/export.py",
                            "0"*64, "files", "--limit", "0", "--json"], capture_output=True)
        self.assertEqual(p.returncode, 2)
        self.assertTrue(p.stdout, "Missing JSON for invalid limit")
        self.assertTrue(json.loads(p.stdout)["errors"])

    def test_doctor_fails_when_no_engine(self):
        p = subprocess.run([self.launcher, "doctor"], text=True, capture_output=True)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("Docker", p.stdout + p.stderr)

    def test_local_batch(self):
        # Only replace the Docker transport. Exercise the real reader, byte
        # framing, dispatcher and publisher with an isolated synthetic home.
        src = self.base/"sources"
        batch = src/"account/msg/file/2026-12"
        batch.mkdir(parents=True)
        (batch/"日报.csv").write_text("first")
        (batch/"副本-日报.csv").write_text("second")
        (batch/"月报👩‍💻.csv").write_text("third")
        for i in range(101):
            (batch / f"sample-{i:03d}.bin").write_bytes(bytes([i]))
        (self.base/"Downloads").mkdir()
        runner = self.base/"local"
        runner.write_text("""#!/bin/sh
echo run >> starts
exec /usr/bin/python3 -I -B -c "$8"
""")
        runner.chmod(0o700)
        shutil.copytree(ROOT/"files",self.base/"files")
        reader = self.base/"files/reader.py"
        reader.write_text(reader.read_text().replace('"/home/wechat/xwechat_files"', repr(str(src))))
        script = self.base/"files/export.py"
        script.write_text(script.read_text().replace('["/usr/local/bin/docker", "--context", "desktop-linux"]','["./local"]')
                          .replace('Path.home() / "Downloads"', 'Path.cwd() / "Downloads"'))
        def call(*args, expected=0):
            p = subprocess.run(["/usr/bin/python3","-I","-B",script,"1"*64,*args,"--json"],
                               cwd=self.base,text=True,capture_output=True)
            self.assertEqual(p.returncode,expected,(p.stdout,p.stderr))
            return json.loads(p.stdout)
        matches = call("files","--query","日报")
        self.assertEqual(matches["total"],2)
        time.sleep(2.05)
        (self.base/"starts").write_text("")
        result = call("export", *[f["id"] for f in matches["files"]])
        self.assertEqual({Path(f["path"]).read_text() for f in result["files"]},{"first","second"})
        with self.subTest("one reader per batch"):
            self.assertEqual(len((self.base/"starts").read_text().splitlines()),1)
        with self.subTest("joined emoji"):
            self.assertEqual(call("files","--query","月报")["total"],1)
        with self.subTest("exact filename"):
            self.assertEqual(call("files","--exact","日报.CSV")["total"],1)
        with self.subTest("interrupted batch and unstarted files"):
            keys = [r["id"] for r in call("files", "--ext", "bin", "--limit", "101")["files"]]
            self.assertEqual(len(keys), 101)
            clean = reader.read_text()
            # Truncate the second trailer. Do not attempt to decode file 3.
            reader.write_text(clean.replace("sys.stdout.buffer.write(digest.digest())",
                "if item['id'] == " + repr(keys[1]) + ": sys.exit(2)\n        sys.stdout.buffer.write(digest.digest())"))
            (self.base/"starts").write_text("")
            interrupted = call("export", *keys, expected=1)
            self.assertEqual([r["id"] for r in interrupted["files"]],keys[:1])
            self.assertEqual([r["id"] for r in interrupted["errors"]],keys[1:])
            self.assertEqual((self.base/"starts").read_text().splitlines(),["run"])
            target = self.base/"Downloads/WeChatLive"
            self.assertEqual(len(list(target.glob("*.bin"))),1)
            self.assertEqual(list(target.glob("*.part")),[])
            reader.write_text(clean)
        with self.subTest("batch boundary and duplicate ids"):
            (self.base/"starts").write_text("")
            full = call("export", *keys, keys[0])
            self.assertEqual([r["id"] for r in full["files"]],keys)
            self.assertEqual((self.base/"starts").read_text().splitlines(),["run","run"])
            self.assertEqual(len(list(target.glob("*.bin"))),102)


if __name__ == "__main__":
    unittest.main()
