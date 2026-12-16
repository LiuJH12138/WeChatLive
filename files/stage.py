"""One-way local handoff. Accept only user-selected regular files via stdin."""
import hashlib
import json
import os
from pathlib import Path
import secrets
import stat
import subprocess
import sys
import threading
import time
import unicodedata
from contextlib import ExitStack

LIMIT = 2 * 1024**3
CHUNK = 1024**2
MAX_FILES = 9
DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def _find_docker():
    for candidate in ("/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                      "/Applications/Docker.app/Contents/Resources/bin/docker"):
        if os.access(candidate, os.X_OK):
            return candidate
    return "/usr/local/bin/docker"


DOCKER = [_find_docker(), "--context", "desktop-linux"]


def check(rows):
    if not isinstance(rows, list) or not 1 <= len(rows) <= MAX_FILES:
        raise ValueError("每次可选 1–9 个普通文件")
    seen = set()
    total = 0
    for item in rows:
        name, size = item["name"], item["size"]
        if (not isinstance(name, str) or not name or name.startswith(".") or
                len(name.encode()) > 255 or any(c in "/\\:" or
                (unicodedata.category(c).startswith("C") and c not in "\u200d\u200c") for c in name)):
            raise ValueError(f"文件名不支持：{name!r}")
        if type(size) is not int or size <= 0:
            raise ValueError(f"不支持空文件：{name}")
        if name in seen:
            raise ValueError(f"存在重名文件（{name}），请分批上传")
        seen.add(name)
        total += size
    if total > LIMIT:
        raise ValueError("所选文件总大小超过 2 GiB 上限")


def copy_bytes(reader, writer, size):
    digest = hashlib.sha256()
    while size:
        data = reader.read(min(size, CHUNK))
        if not data:
            raise EOFError("文件传输中断")
        writer.write(data)
        digest.update(data)
        size -= len(data)
    return digest.digest()


def prepare(path, stack):
    if not isinstance(path, str) or not path.startswith("/"):
        raise ValueError("请提供本机绝对路径")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as exc:
        if exc.errno == 62 or exc.errno == 40:  # ELOOP (symlink)
            raise ValueError(f"不支持符号链接：{Path(path).name}") from exc
        raise ValueError(f"无法读取文件（检查路径或权限）：{Path(path).name}") from exc
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f"仅支持普通文件，不支持文件夹或特殊文件：{Path(path).name}")
        source = os.fdopen(fd, "rb")
    except BaseException:
        os.close(fd)
        raise
    stack.enter_context(source)
    return source, info, {"name": Path(path).name, "size": info.st_size}


def send(files, pipe):
    rows = [i[2] for i in files]
    check(rows)
    pipe.write(json.dumps(rows).encode() + b"\n")
    for source, before, row in files:
        digest = copy_bytes(source, pipe, row["size"])
        after = os.fstat(source.fileno())
        if (after.st_size, after.st_mtime_ns, after.st_ctime_ns) != (
                before.st_size, before.st_mtime_ns, before.st_ctime_ns):
            raise ValueError(f"传输过程中源文件发生变化：{row['name']}")
        pipe.write(digest)
    pipe.write(b"OK")


def child(parent, name, stack):
    try:
        os.mkdir(name, 0o700, dir_fd=parent)
    except FileExistsError:
        pass
    fd = os.open(name, DIR, dir_fd=parent)
    stack.callback(os.close, fd)
    if os.fstat(fd).st_uid != os.getuid():
        raise ValueError("目标暂存目录权限异常")
    return fd


def expire(base):
    # Only expire unchanged, individually tracked copies. No recursive deletion.
    for token in os.listdir(base):
        if len(token) != 32 or not all(c in "0123456789abcdef" for c in token):
            continue
        try:
            with ExitStack() as stack:
                folder = os.open(token, DIR, dir_fd=base)
                stack.callback(os.close, folder)
                stamp = os.stat(".wx-batch", dir_fd=folder, follow_symlinks=False)
                if not stat.S_ISREG(stamp.st_mode) or time.time() - stamp.st_mtime < 86400:
                    continue
                with os.fdopen(os.open(".wx-batch", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                       dir_fd=folder), "rb") as record:
                    entries = json.loads(record.read(32768))
                for name, inode, size, mtime in entries:
                    if not name or "/" in name or name.startswith("."):
                        continue
                    try:
                        st = os.stat(name, dir_fd=folder, follow_symlinks=False)
                    except FileNotFoundError:
                        continue
                    if stat.S_ISREG(st.st_mode) and (st.st_ino, st.st_size, st.st_mtime_ns) == (inode, size, mtime):
                        os.unlink(name, dir_fd=folder)
                if os.listdir(folder) == [".wx-batch"]:
                    os.unlink(".wx-batch", dir_fd=folder)
                    os.rmdir(token, dir_fd=base)
        except (OSError, ValueError, TypeError, AttributeError):
            continue


def receive(pipe, home):
    rows = json.loads(pipe.readline(32768))
    check(rows)
    token = secrets.token_hex(16)
    with ExitStack() as stack:
        root = os.open(home, DIR)
        stack.callback(os.close, root)
        downloads = child(root, "Downloads", stack)
        base = child(downloads, "WeChatLive", stack)
        expire(base)
        os.mkdir(token, 0o700, dir_fd=base)
        folder = os.open(token, DIR, dir_fd=base)
        stack.callback(os.close, folder)
        created, entries = [], []
        try:
            for item in rows:
                name = item["name"]
                fd = os.open(name, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW,
                             0o600, dir_fd=folder)
                created.append(name)
                with os.fdopen(fd, "wb") as out:
                    digest = copy_bytes(pipe, out, item["size"])
                    if digest != pipe.read(32):
                        raise ValueError("文件校验失败")
                    out.flush()
                    os.fsync(fd)
                    st = os.fstat(fd)
                    entries.append([name, st.st_ino, st.st_size, st.st_mtime_ns])
            if pipe.read(2) != b"OK" or pipe.read(1):
                raise ValueError("传输结尾校验失败")
            fd = os.open(".wx-batch", os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600, dir_fd=folder)
            created.append(".wx-batch")
            with os.fdopen(fd, "w") as record:
                json.dump(entries, record)
            return token
        except BaseException:
            for name in created:
                os.unlink(name, dir_fd=folder)
            os.rmdir(token, dir_fd=base)
            raise


def upload(container):
    paths = json.load(sys.stdin)
    if not isinstance(paths, list) or not 1 <= len(paths) <= MAX_FILES:
        raise ValueError("每次可选 1–9 个文件")
    with ExitStack() as stack:
        files = [prepare(p, stack) for p in paths]
        check([i[2] for i in files])
        code = Path(__file__).read_text(encoding="utf-8")
        cmd = DOCKER + ["exec", "-i", container, "/usr/bin/python3", "-I", "-B", "-c", code, "receive"]
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as proc:
            timer = threading.Timer(300, proc.kill)
            timer.start()
            try:
                send(files, proc.stdin)
                proc.stdin.close()
                token = proc.stdout.read(64).decode().strip()
                if proc.wait() or len(token) != 32 or not all(c in "0123456789abcdef" for c in token):
                    raise OSError("容器接收文件失败，请检查磁盘空间与容器状态")
            finally:
                timer.cancel()
                if proc.poll() is None:
                    proc.kill()
        folder = Path("/home/wechat/Downloads/WeChatLive") / token
        return {"uris": [(folder / row["name"]).as_uri() for _, _, row in files]}


if __name__ == "__main__":
    try:
        if sys.argv[1] == "receive":
            print(receive(sys.stdin.buffer, Path("/home/wechat")))
        else:
            print(json.dumps(upload(sys.argv[1]), ensure_ascii=False))
    except (OSError, ValueError, EOFError, TypeError, KeyError, IndexError) as exc:
        if len(sys.argv) < 2 or sys.argv[1] != "receive":
            msg = str(exc) or "上传失败，请检查文件路径、大小或权限"
            print(json.dumps({"error": msg}, ensure_ascii=False))
        sys.exit(1)
