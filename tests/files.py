"""Run against an ephemeral, offline desktop image. No WeChat client is started."""
import csv
import hashlib
import json
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
DOCKER = ["/usr/local/bin/docker", "--context", "desktop-linux"]
NAME = "wxwindowkit-files-test-" + secrets.token_hex(6)
SAMPLE = "项目 明细 (测试).csv"
DATA = "名称,数量\n苹果,12\n梨,7\n".encode("utf-8-sig")
FIXTURE = """
import os
from pathlib import Path
base = Path.home() / "xwechat_files" / "test-account"
folder = base / "msg/file/2026-12"
folder.mkdir(parents=True)
(folder / "项目 明细 (测试).csv").write_bytes(%r)
(folder / "第二份.PDF").write_bytes(b"simulated" * 140000)
(folder / ".hidden").write_text("hidden")
(folder / "temp.part").write_text("partial")
(folder / "empty.csv").touch()
(folder / "bad\\nname").write_text("invalid")
(base / "out-of-scope").write_text("ignored")
(folder / "link").symlink_to(base / "out-of-scope")
os.link(base / "out-of-scope", folder / "hardlink")
(folder.parent / "2026-11").symlink_to(folder)
os.mkfifo(folder / "fifo")
""" % DATA


def docker(*args, data=None):
    return subprocess.check_output(DOCKER + list(args), input=data, text=True).strip()


def fixture(target, container):
    # Redirect a private launcher copy to the single test container. Keep the
    # production launcher and Docker context completely unchanged.
    script = (ROOT / "wxlive").read_text()
    assert "name=wxwindowkit-live-4\n" in script
    script = script.replace("name=wxwindowkit-live-4\n", "name=" + NAME + "\n")
    script = script.replace('0 0 bridge "', '0 0 none "')
    launcher = target / "wxlive"
    launcher.write_text(script)
    launcher.chmod(0o700)
    shutil.copytree(ROOT / "files", target / "files")
    backend = target / "files/export.py"
    backend.write_text(backend.read_text().replace('Path.home() / "Downloads"', reprpath(target) + ' / "Downloads"'))
    (target / "Downloads").mkdir()
    docker("exec", "-i", container, "/usr/bin/python3", "-I", "-B", "-", data=FIXTURE)
    return launcher


def reprpath(path):
    return "Path(" + repr(str(path)) + ")"


def exercise(target, container):
    launcher = fixture(target, container)
    from urllib.parse import unquote, urlsplit
    source = target / "mock 中文 #.csv"
    source.write_bytes(DATA)
    receipt = subprocess.run([launcher,"stage"], input=json.dumps([str(source)]),
                             text=True,capture_output=True,timeout=90,check=True)
    remote = unquote(urlsplit(json.loads(receipt.stdout)["uris"][0]).path)
    assert remote.startswith("/home/wechat/Downloads/WeChatLive/") and remote.endswith("/"+source.name)
    assert docker("exec",container,"sha256sum",remote).split()[0]==hashlib.sha256(DATA).hexdigest()
    print("PASS  upload via launcher, actual container readback and UTF-8 URI",flush=True)

    def run(*args, ok=True):
        p = subprocess.run([launcher, *args, "--json"], capture_output=True, text=True, timeout=75)
        assert (p.returncode == 0) == ok, (args, p.returncode, p.stderr, p.stdout)
        assert "test-account" not in p.stdout
        return json.loads(p.stdout)

    matches = run("files", "--query", "明细", "--ext", "CSV")
    assert matches["total"] == 1 and matches["files"][0]["name"] == SAMPLE
    key = matches["files"][0]["id"]
    time.sleep(2.1)
    result = run("export", key)["files"][0]
    first = Path(result["path"])
    output = target / "Downloads/WeChatLive"
    assert first == output / SAMPLE and first.read_bytes() == DATA
    assert result["sha256"] == hashlib.sha256(DATA).hexdigest()
    with first.open(encoding="utf-8-sig") as fh:
        assert sum(int(r["数量"]) for r in csv.DictReader(fh)) == 19
    assert (first.stat().st_mode & 0o777) == 0o600
    print("PASS  lookup, UTF-8 CSV, hash, AI readback and permissions", flush=True)

    assert run("files", "--count") == {"total": 2, "offset": 0, "files": []}
    assert run("files", "--offset", "1", "--limit", "1")["total"] == 2
    assert not run("files", "--query", "missing")["files"]
    assert run("export", "../file", ok=False)["errors"]
    assert run("export", "0"*20, ok=False)["errors"]
    print("PASS  scope, symlinks, hardlinks, FIFO, partial, invalid and missing IDs", flush=True)

    assert run("files", "--exact", SAMPLE)["total"] == 1
    assert run("files", "--exact", "明细")["total"] == 0
    first.write_bytes(b"existing")
    pdf = run("files", "--ext", ".pdf")["files"][0]["id"]
    # Count real reader starts inside this disposable container only.
    probe = target / "files/reader.py"
    clean = probe.read_text()
    probe.write_text("with open('/tmp/read-count','a') as f: f.write('x')\n" + clean)
    batch = run("export", key, key, pdf, "0"*20, ok=False)
    probe.write_text(clean)
    starts = docker("exec", container, "cat", "/tmp/read-count")
    print("batch reader processes:", len(starts), flush=True)
    assert starts == "x"
    assert len(batch["errors"]) == 1 and len(batch["files"]) == 2
    second, large = [Path(f["path"]) for f in batch["files"]]
    assert first.read_bytes() == b"existing" and first != second and second.read_bytes() == DATA
    assert large.read_bytes() == b"simulated" * 140000
    docker("exec", container, "/usr/bin/python3", "-I", "-B", "-c",
           "from pathlib import Path; Path('xwechat_files/test-account/msg/file/2026-12/第二份.PDF').write_text('changed')")
    assert run("export", pdf, ok=False)["errors"]
    print("PASS  collisions, multi-block batch, partial results and stale IDs", flush=True)

    reader = target / "files/reader.py"
    original = reader.read_text()
    for value in ["b'X'*32", "b''"]:
        reader.write_text(original.replace("digest.digest()", value))
        assert run("export", key, ok=False)["errors"]
        assert set(output.iterdir()) == {first, second, large}
    reader.write_text(original)
    moved = output.rename(target / "store")
    output.symlink_to(moved)
    assert run("export", key, ok=False)["errors"]
    assert len(list(moved.iterdir())) == 3
    print("PASS  hash mismatch, interrupted stream, cleanup and destination symlink", flush=True)


if __name__ == "__main__":
    assert docker("context","inspect","desktop-linux","--format",'{{(index .Endpoints "docker").Host}}') == "unix://" + str(Path.home()/".docker/run/docker.sock")
    container = docker("run", "--rm", "-d", "--name", NAME, "--network", "none", "--cap-drop", "ALL",
                       "--security-opt", "no-new-privileges", "--label", "local.wxwindowkit.live=4",
                       "--entrypoint", "/bin/sleep", "wxwindowkit/live:4.0", "600")
    try:
        with tempfile.TemporaryDirectory() as tmp:
            exercise(Path(tmp), container)
    finally:
        subprocess.run(DOCKER + ["stop","--time","1",container], check=True, stdout=subprocess.DEVNULL)
