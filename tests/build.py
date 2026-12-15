"""An unsuccessful update must not change the installed viewer or helper."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os, shutil, subprocess

ROOT = Path(__file__).resolve().parents[1]
with TemporaryDirectory() as folder:
    sandbox = Path(folder)
    tools = sandbox / "bin"
    tools.mkdir()
    compiler = tools / "xcrun"
    compiler.write_text("#!/bin/sh\nexit 42\n")
    compiler.chmod(0o755)
    env = dict(os.environ, PATH=f"{tools}:/usr/bin:/bin")
    for name in ["build.sh", "wxlive", "scripts", "files", "mac", "transfer"]:
        source = ROOT / name
        if source.is_dir():
            shutil.copytree(source, sandbox/name,ignore=shutil.ignore_patterns("*.app", ".build", "__pycache__"))
        else:
            shutil.copy2(source, sandbox/name)
    failed = []
    for command, relative in [("build.sh","WeChatLive.app"), ("transfer/build-mac.sh","transfer/WXTransfer.app")]:
        app = sandbox/relative
        (app/"Contents").mkdir(parents=True)
        original = app/"Contents/Info.plist"
        original.write_bytes(b"previous signed bundle")
        rc = subprocess.run([sandbox/command],env=env).returncode
        assert rc == 42, rc
        if original.read_bytes()!=b"previous signed bundle" or len(list((app/"Contents").iterdir()))!=1:
            failed.append(relative)
        build_dir = app.parent / ".build"
        if build_dir.exists() and list(build_dir.iterdir()):
            failed.append(f"{relative}:stale-staging")
    assert not failed, f"failed compiler changed {failed}"
print("PASS  both installed apps survive a failed rebuild and clean up failed staging")
