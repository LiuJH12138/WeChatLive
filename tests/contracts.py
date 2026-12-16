"""Fast public CLI contracts; no Docker daemon or real user files required."""
import json
import os
import shlex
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

    def test_missing_container_arg_no_traceback(self):
        p = subprocess.run(["/usr/bin/python3","-I","-B", ROOT/"files/export.py"],
                           text=True, capture_output=True)
        self.assertEqual(p.returncode, 2)
        self.assertNotIn("Traceback", p.stderr)

    def test_transferctl_private_ip_validation(self):
        script = (ROOT / "transfer/transferctl").read_text()
        start = script.index("is_private(){")
        end = script.index("\n}", start) + 2
        fn = script[start:end]
        def check(value):
            return subprocess.run(["/bin/sh", "-c", fn + '\nis_private "$1"', "_", value]).returncode == 0
        for ok in ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.1.20"]:
            self.assertTrue(check(ok), ok)
        for bad in ["", "10.999.foo.bar", "10.0.0.256", "10.01.0.1", "10..0.1",
                    "172.15.0.1", "172.32.0.1", "192.168.1.1\n1.2.3.4", "127.0.0.1", "8.8.8.8"]:
            self.assertFalse(check(bad), bad)
        self.assertIn("'bridge 1'|'default 1'", script)

    def test_doctor_fails_when_no_engine(self):
        p = subprocess.run([self.launcher, "doctor"], text=True, capture_output=True)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("Docker", p.stdout + p.stderr)

    def test_docker_offline_and_missing_image_contracts(self):
        fake = self.base / "fake-docker"
        calls_file = self.base / "version-calls"
        fake.write_text(f"""#!/bin/sh
if [ "$1" = context ] && [ "$2" = inspect ]; then
    if [ "$FAKE_MODE" = remote_context ]; then
        printf 'unix:///tmp/remote.sock\\n'
    else
        printf 'unix://%s/.docker/run/docker.sock\\n' "$HOME"
    fi
    exit 0
fi
if [ "$1" = --context ] && [ "$2" = desktop-linux ]; then
    shift 2
fi
case "$1" in
    info)
        # Reproduce Docker Desktop offline quirk: exit 0 with empty output.
        exit 0 ;;
    version)
        case "$FAKE_MODE" in
            offline_rc) exit 1 ;;
            offline_empty) printf '' ; exit 0 ;;
            offline_novalue) printf '<no value>\\n' ; exit 0 ;;
            offline_spaces) printf '   \\n' ; exit 0 ;;
            missing_image) printf '27.5.1\\n' ; exit 0 ;;
            stop_mid_drop)
                echo x >> {shlex.quote(str(calls_file))}
                if [ "$(wc -l < {shlex.quote(str(calls_file))})" -le 1 ]; then
                    printf '27.5.1\\n' ; exit 0
                fi
                printf '' ; exit 0 ;;
        esac
        exit 1 ;;
    image)
        if [ "$FAKE_MODE" = stop_mid_drop ]; then
            printf 'sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\n'
            exit 0
        fi
        exit 1 ;;
    container)
        exit 1 ;;
esac
exit 1
""")
        fake.chmod(0o700)
        (self.base / "transfer").mkdir()
        scripts = {}
        for rel in ["wxlive", "transfer/transferctl", "build-linux.sh", "upgrade-bridge.sh"]:
            dst = self.base / rel
            text = (ROOT / rel).read_text()
            self.assertIn("docker=/usr/local/bin/docker", text, rel)
            dst.write_text(text.replace("docker=/usr/local/bin/docker", f"docker={shlex.quote(str(fake))}", 1))
            dst.chmod(0o700)
            scripts[rel] = dst

        def run(rel, *args, mode):
            env = dict(os.environ, FAKE_MODE=mode)
            return subprocess.run([scripts[rel], *args], text=True, capture_output=True, env=env)

        for mode in ["offline_rc", "offline_empty", "offline_novalue", "offline_spaces"]:
            with self.subTest(mode=mode):
                for cmd in [("status",), ("doctor",)]:
                    p = run("wxlive", *cmd, mode=mode)
                    self.assertEqual(p.returncode, 1, (mode, cmd))
                    self.assertIn("请先启动 Docker Desktop", p.stderr)
                    self.assertNotIn("build-linux.sh", p.stderr)
                for smode in ("open", "view", "readonly", "interactive", "personal"):
                    p = run("wxlive", "stream", smode, mode=mode)
                    self.assertEqual(p.returncode, 69, (mode, smode))
                    self.assertEqual(p.stdout, "")
                    self.assertIn("请先启动 Docker Desktop", p.stderr)
                for cmd in [("files", "--json"), ("export", "0123456789abcdef0123", "--json")]:
                    p = run("wxlive", *cmd, mode=mode)
                    self.assertNotEqual(p.returncode, 0, (mode, cmd))
                    data = json.loads(p.stdout)
                    self.assertEqual(data, {"files": [], "errors": [{"error": "请先启动 Docker Desktop"}]})
                for rel, args in [
                    ("transfer/transferctl", ("check",)),
                    ("transfer/transferctl", ("stop",)),
                    ("build-linux.sh", ()),
                    ("upgrade-bridge.sh", ()),
                ]:
                    p = run(rel, *args, mode=mode)
                    self.assertNotEqual(p.returncode, 0, (mode, rel, args))
                    self.assertIn("请先启动 Docker Desktop", p.stderr)
                    self.assertNotIn("build-linux.sh", p.stderr)

        with self.subTest(mode="missing_image"):
            for cmd in [("status",), ("doctor",)]:
                p = run("wxlive", *cmd, mode="missing_image")
                self.assertEqual(p.returncode, 1)
                self.assertIn("请先运行 ./build-linux.sh", p.stderr)
            p = run("wxlive", "stream", "view", mode="missing_image")
            self.assertEqual(p.returncode, 1)
            self.assertEqual(p.stdout, "")
            self.assertIn("请先运行 ./build-linux.sh", p.stderr)
            p = run("wxlive", "files", "--json", mode="missing_image")
            self.assertNotEqual(p.returncode, 0)
            self.assertEqual(json.loads(p.stdout), {"files": [], "errors": [{"error": "请先运行 ./build-linux.sh"}]})
            for sub in ("check", "stop"):
                p = run("transfer/transferctl", sub, mode="missing_image")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn("迁移镜像", p.stderr)
                self.assertNotIn("请先启动 Docker Desktop", p.stderr)

        with self.subTest(mode="stop_mid_drop"):
            if calls_file.exists():
                calls_file.unlink()
            p = run("transfer/transferctl", "stop", mode="stop_mid_drop")
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("请先启动 Docker Desktop", p.stderr)
            self.assertNotIn("已停止", p.stdout)

        with self.subTest(mode="remote_context"):
            for rel, args in [
                ("wxlive", ("status",)),
                ("wxlive", ("stream", "view")),
                ("transfer/transferctl", ("check",)),
                ("build-linux.sh", ()),
                ("upgrade-bridge.sh", ()),
            ]:
                p = run(rel, *args, mode="remote_context")
                self.assertEqual(p.returncode, 1, (rel, args))
                self.assertIn("本机 Docker Desktop", p.stderr)

    def test_bridge_path_alignment(self):
        self.assertIn("bridge=/usr/local/bin/wxpipe-5.0\n", (ROOT / "wxlive").read_text())
        self.assertIn("dest=/usr/local/bin/wxpipe-5.0\n", (ROOT / "upgrade-bridge.sh").read_text())
        dockerfile = (ROOT / "linux/Dockerfile").read_text()
        self.assertIn("/usr/local/bin/wxpipe-5.0", dockerfile)
        self.assertIn("ln -s wxpipe-5.0 /usr/local/bin/wxpipe", dockerfile)

    def test_local_batch(self):
        # Only replace the Docker transport. Exercise the real reader, byte
        # framing, dispatcher and publisher with an isolated synthetic home.
        src = self.base/"sources"
        batch = src/"account/msg/file/2026-12"
        batch.mkdir(parents=True)
        (batch/"日报.csv").write_text("first")
        (batch/"副本-日报.csv").write_text("second")
        (batch/"月报👩‍💻.csv").write_text("third")
        (batch/"batch-a.txt").write_text("alpha")
        (batch/"batch-b.txt").write_text("beta")
        (batch/"batch-c.txt").write_text("gamma")
        slow_payload = b"S" * (16 * 1024 * 8)
        (batch/"slow.bin").write_bytes(slow_payload)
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
        with self.subTest("multi-extension filter"):
            self.assertEqual(call("files","--ext","csv,txt")["total"],6)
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
        with self.subTest("three-file batch keeps first and third when middle disappears before open"):
            tri = [r for r in call("files", "--query", "batch-")["files"] if r["name"].startswith("batch-")]
            by_name = {r["name"]: r["id"] for r in tri}
            k1, k2, k3 = by_name["batch-a.txt"], by_name["batch-b.txt"], by_name["batch-c.txt"]
            clean = reader.read_text()
            needle = "    try:\n        fd = os.open("
            self.assertIn(needle, clean)
            hook = (
                f"    if item['id'] == {k2!r}:\n"
                f"        try: os.unlink('batch-b.txt', dir_fd=folder)\n"
                f"        except FileNotFoundError: pass\n"
                + needle
            )
            reader.write_text(clean.replace(needle, hook, 1))
            try:
                res = call("export", k1, k2, k3, expected=1)
            finally:
                reader.write_text(clean)
            self.assertEqual([r["id"] for r in res["files"]], [k1, k3])
            self.assertEqual([e["id"] for e in res["errors"]], [k2])
            self.assertEqual([Path(r["path"]).read_text() for r in res["files"]], ["alpha", "gamma"])
            self.assertEqual(list(target.glob("*.part")), [])
        with self.subTest("unreadable sibling directory is skipped"):
            blocked = src / "blocked-account"
            blocked.mkdir()
            blocked.chmod(0o000)
            try:
                listed = call("files", "--query", "月报")
                self.assertEqual(listed["total"], 1)
            finally:
                blocked.chmod(0o700)
        with self.subTest("2s ctime guard blocks fresh write but allows future clock skew"):
            fresh = batch / "fresh.txt"
            fresh.write_text("fresh-body")
            fresh_id = call("files", "--exact", "fresh.txt")["files"][0]["id"]
            clean = reader.read_text()
            needle = "age = time.time_ns() - st.st_ctime_ns"
            self.assertIn(needle, clean)
            reader.write_text(clean.replace(needle, "age = (st.st_ctime_ns + 500_000_000) - st.st_ctime_ns", 1))
            try:
                blocked_fresh = call("export", fresh_id, expected=1)
            finally:
                reader.write_text(clean)
            self.assertEqual(blocked_fresh["files"], [])
            self.assertEqual([e["id"] for e in blocked_fresh["errors"]], [fresh_id])
            reader.write_text(clean.replace(needle, "age = (st.st_ctime_ns - 600_000_000_000) - st.st_ctime_ns", 1))
            try:
                skew_ok = call("export", fresh_id)
            finally:
                reader.write_text(clean)
            self.assertEqual(len(skew_ok["files"]), 1)
            self.assertEqual(Path(skew_ok["files"][0]["path"]).read_text(), "fresh-body")
        with self.subTest("out-of-range mtime preserves saved files and appkit json contract"):
            clean = reader.read_text()
            reader.write_text(clean.replace(
                'item = {"id": key, "name": name, "size": st.st_size, "mtime": int(st.st_mtime)}',
                'item = {"id": key, "name": name, "size": st.st_size, "mtime": 10**20 if name == "batch-c.txt" else int(st.st_mtime)}'
            ))
            try:
                mixed = call("export", k1, k3, expected=1)
            finally:
                reader.write_text(clean)
            self.assertEqual([r["id"] for r in mixed["files"]], [k1, k3])
            for row in mixed["files"]:
                self.assertIsInstance(row["modified"], str)
                self.assertTrue(Path(row["path"]).is_file())
            self.assertTrue(mixed["files"][0]["modified"])
            self.assertEqual(mixed["files"][1]["modified"], "")
            self.assertEqual([e["id"] for e in mixed["errors"]], [k3])
        with self.subTest("mid-transfer mutation fails without deleting existing exports"):
            existing_before = {p.name: p.read_bytes() for p in target.iterdir()}
            clean = reader.read_text()
            mutate = (
                "            sys.stdout.buffer.write(block)\n"
                f"            if item['id'] == {k1!r}: os.utime('batch-a.txt', (1, 1), dir_fd=folder)\n"
            )
            reader.write_text(clean.replace("            sys.stdout.buffer.write(block)\n", mutate, 1))
            try:
                mutated = call("export", k1, expected=1)
            finally:
                reader.write_text(clean)
            self.assertEqual(mutated["files"], [])
            self.assertEqual([e["id"] for e in mutated["errors"]], [k1])
            self.assertEqual({p.name: p.read_bytes() for p in target.iterdir()}, existing_before)
            self.assertEqual(list(target.glob("*.part")), [])
        with self.subTest("slow steady stream succeeds while stalled stream hits single watchdog"):
            slow_id = call("files", "--exact", "slow.bin")["files"][0]["id"]
            clean_reader = reader.read_text()
            clean_export = script.read_text()
            # Set short idle timeout (0.6s); stream 16KB every 0.12s (>0.96s total, <1MB chunk).
            script.write_text(clean_export.replace("EXPORT_IDLE_TIMEOUT = 60", "EXPORT_IDLE_TIMEOUT = 0.6"))
            reader.write_text(clean_reader.replace(
                "block = source.read(min(remaining, 1024 * 1024))",
                "time.sleep(0.12); block = source.read(min(remaining, 16 * 1024))"
            ).replace(
                "sys.stdout.buffer.write(block)",
                "sys.stdout.buffer.write(block); sys.stdout.buffer.flush()"
            ))
            try:
                t0 = time.monotonic()
                slow_ok = call("export", slow_id)
                elapsed = time.monotonic() - t0
                self.assertGreater(elapsed, 0.8)
                self.assertEqual(len(slow_ok["files"]), 1)
                self.assertEqual(Path(slow_ok["files"][0]["path"]).read_bytes(), slow_payload)
                existing_after_slow = {p.name: p.read_bytes() for p in target.iterdir()}
                # Now stall mid-file past idle timeout and confirm quick abort + clean dir.
                reader.write_text(clean_reader.replace(
                    "sys.stdout.buffer.write(block)",
                    "sys.stdout.buffer.write(block[:1024]); sys.stdout.buffer.flush(); time.sleep(5)"
                ))
                t1 = time.monotonic()
                stalled = call("export", slow_id, expected=1)
                stall_elapsed = time.monotonic() - t1
                self.assertLess(stall_elapsed, 2.5)
                self.assertEqual(stalled["files"], [])
                self.assertEqual([e["id"] for e in stalled["errors"]], [slow_id])
                self.assertEqual({p.name: p.read_bytes() for p in target.iterdir()}, existing_after_slow)
                self.assertEqual(list(target.glob("*.part")), [])
            finally:
                reader.write_text(clean_reader)
                script.write_text(clean_export)


if __name__ == "__main__":
    unittest.main()
