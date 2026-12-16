"""Read the standard Linux WeChat attachment tree. Runs in the existing desktop."""
import hashlib
import json
import os
import re
import stat
import sys
import time
import unicodedata
from contextlib import contextmanager, ExitStack

ROOT = "/home/wechat/xwechat_files"
DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
PARTIAL = (".tmp", ".temp", ".part", ".partial", ".download", ".crdownload", ".downloading")


def safe_name(name):
    return (bool(name) and not name.startswith((".", "~$")) and
            not name.lower().endswith(PARTIAL) and
            not any(c in "/\\:" or (unicodedata.category(c) in ("Cc", "Cf", "Cs") and c not in ("\u200c", "\u200d")) for c in name))


def folded(text):
    return unicodedata.normalize("NFC", text).casefold()


@contextmanager
def directory(parent, name):
    fd = os.open(name, DIR, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


def identifier(account, month, name, st):
    parts = (account, month, name, st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
    return hashlib.sha256(json.dumps(parts).encode()).hexdigest()[:20]


def eligible(st):
    return stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_size > 0


def candidates(root):
    for account in os.listdir(root):
        if account.startswith("."):
            continue
        try:
            with directory(root, account) as user, directory(user, "msg") as msg, directory(msg, "file") as files:
                for month in os.listdir(files):
                    if not re.fullmatch(r"[0-9]{4}-(0[1-9]|1[0-2])", month):
                        continue
                    try:
                        with directory(files, month) as folder:
                            for name in os.listdir(folder):
                                if not safe_name(name):
                                    continue
                                try:
                                    st = os.stat(name, dir_fd=folder, follow_symlinks=False)
                                except (FileNotFoundError, PermissionError):
                                    continue
                                if eligible(st):
                                    yield account, month, folder, name, st
                    except (FileNotFoundError, NotADirectoryError, PermissionError):
                        continue
        except (FileNotFoundError, NotADirectoryError, PermissionError):
            continue


def header(data):
    sys.stdout.buffer.write(json.dumps(data, ensure_ascii=True).encode() + b"\n")
    sys.stdout.buffer.flush()


def stream(folder, account, month, item):
    name = item["name"]
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    except OSError:
        return header({"error": "文件刚写入或已变化，请稍后刷新。"})
    try:
        source = os.fdopen(fd, "rb")
    except BaseException:
        os.close(fd)
        raise
    with source:
        def unchanged(st):
            return eligible(st) and identifier(account, month, name, st) == item["id"]

        try:
            st = os.fstat(fd)
        except OSError:
            return header({"error": "文件刚写入或已变化，请稍后刷新。"})
        age = time.time_ns() - st.st_ctime_ns
        if not unchanged(st) or 0 <= age < 2_000_000_000:
            return header({"error": "文件刚写入或已变化，请稍后刷新。"})
        header(item)
        digest = hashlib.sha256()
        remaining = st.st_size
        while remaining:
            block = source.read(min(remaining, 1024 * 1024))
            if not block:
                raise OSError("short read")
            digest.update(block)
            sys.stdout.buffer.write(block)
            remaining -= len(block)
        if not unchanged(os.fstat(fd)) or not unchanged(os.stat(name, dir_fd=folder, follow_symlinks=False)):
            raise OSError("changed")
        # The trailer is sent only after a complete, stable read.
        sys.stdout.buffer.write(digest.digest())


def process(request):
    wanted = request.get("ids", [])
    targets = dict.fromkeys(wanted)
    query = folded(request.get("query", ""))
    exact = request.get("exact", False)
    ext_raw = folded(request.get("ext", ""))
    exts = tuple("." + part.lstrip(".") for part in ext_raw.split(",") if part.strip().lstrip("."))
    rows = []
    total = 0
    try:
        root = os.open(ROOT, DIR)
    except FileNotFoundError:
        return header({"error": "未找到微信附件目录，请先在独立微信中下载文件。"})
    with ExitStack() as stack:
        stack.callback(os.close, root)
        for account, month, folder, name, st in candidates(root):
            normalized = folded(name)
            if (normalized != query if exact else query not in normalized):
                continue
            if exts and not normalized.endswith(exts):
                continue
            total += 1
            if not wanted and not request["limit"]:
                continue
            key = identifier(account, month, name, st)
            item = {"id": key, "name": name, "size": st.st_size, "mtime": int(st.st_mtime)}
            if not wanted:
                rows.append((st.st_mtime_ns, key, item))
            elif key in targets:
                # Pin only the requested directories. Recheck each inode at
                # open and EOF. Filenames never leave this tree as paths.
                pinned = os.dup(folder)
                stack.callback(os.close, pinned)
                targets[key] = (pinned, account, month, item)
        if wanted:
            for key in wanted:
                target = targets[key]
                if target is None:
                    header({"error": "编号已失效或文件不存在，请重新查找。"})
                else:
                    stream(*target)
            return
    rows.sort(reverse=True)
    offset = request["offset"]
    page = [item for _, _, item in rows[offset:offset + request["limit"]]]
    header({"total": total, "offset": offset, "files": page})


if __name__ == "__main__":
    try:
        process(json.load(sys.stdin))
    except (OSError, ValueError, KeyError):
        sys.exit(2)
