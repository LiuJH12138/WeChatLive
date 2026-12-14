"""Local CLI and viewer backend. No mounts, network listeners or container writes."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import threading
from contextlib import contextmanager

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from reader import safe_name

DOCKER = ["/usr/local/bin/docker", "--context", "desktop-linux"]
READER = (HERE / "reader.py").read_text(encoding="utf-8")
DIRECTORY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
STALE = "文件已变化或传输中断，未保存，请刷新后重试。"


class Failure(Exception):
    pass


@contextmanager
def request(container, payload):
    # Keep both names and file bytes out of shell commands and process arguments.
    command = DOCKER + ["exec", "-i", container, "/usr/bin/python3", "-I", "-B", "-c", READER]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as proc:
        timer = threading.Timer(300 if "ids" in payload else 30, proc.kill)
        timer.start()
        try:
            proc.stdin.write(json.dumps(payload).encode())
            proc.stdin.close()
            yield proc.stdout
            if proc.stdout.read(1) or proc.wait() != 0:
                raise Failure(STALE)
        finally:
            timer.cancel()
            if proc.poll() is None:
                proc.kill()


@contextmanager
def destination():
    base = Path.home() / "Downloads"
    parent = os.open(base, DIRECTORY)
    try:
        try:
            os.mkdir("WeChatLive", 0o700, dir_fd=parent)
        except FileExistsError:
            pass
        folder = os.open("WeChatLive", DIRECTORY, dir_fd=parent)
        try:
            if os.fstat(folder).st_uid != os.getuid():
                raise Failure("导出目录不属于当前用户。")
            yield base / "WeChatLive", folder
        finally:
            os.close(folder)
    finally:
        os.close(parent)


def publish(folder, temporary, name):
    stem, suffix = os.path.splitext(name)
    for index in range(1, 10001):
        tail = ("" if index == 1 else f" ({index})") + suffix
        room = 255 - len(tail.encode())
        if room < 1:
            raise Failure("文件扩展名过长。")
        candidate = (stem.encode()[:room].decode("utf-8", "ignore") or "_") + tail
        try:
            # Linking a complete private file is atomic and never replaces a name.
            os.link(temporary, candidate, src_dir_fd=folder, dst_dir_fd=folder,
                    follow_symlinks=False)
            return candidate
        except FileExistsError:
            continue
    raise Failure("同名文件过多，请先整理导出目录。")


def read_header(source):
    line = source.readline(2 * 1024 * 1024)
    if not line.endswith(b"\n"):
        raise Failure("未收到完整回执，请检查独立微信连接。")
    data = json.loads(line)
    if not isinstance(data, dict):
        raise Failure(STALE)
    return data


def receive(source, key, item, base, folder):
    remaining = item["size"]
    if (item["id"] != key or not safe_name(item["name"]) or
            not isinstance(remaining, int) or remaining <= 0):
        raise Failure(STALE)
    temp = ".wx-" + secrets.token_hex(16) + ".part"
    fd = os.open(temp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as out:
            digest = hashlib.sha256()
            while remaining:
                chunk = source.read(min(remaining, 1024 * 1024))
                if not chunk:
                    raise Failure(STALE)
                digest.update(chunk)
                out.write(chunk)
                remaining -= len(chunk)
            if source.read(32) != digest.digest():
                raise Failure(STALE)
            out.flush()
            os.fsync(fd)
        result = publish(folder, temp, item["name"])
        return dict(item, path=str(base / result), sha256=digest.hexdigest())
    finally:
        os.unlink(temp, dir_fd=folder)


def export_batch(container, keys, result):
    # Every record is framed independently. On a short read, never try to
    # parse leftover bytes as another file. Keep prior verified successes.
    done = 0
    try:
        with destination() as (base, folder), request(container, {"ids": keys}) as source:
            for key in keys:
                item = read_header(source)
                if "error" in item:
                    result["errors"].append({"id": key, "error": item["error"]})
                else:
                    result["files"].append(receive(source, key, item, base, folder))
                done += 1
    except (Failure, OSError, ValueError, KeyError, TypeError) as exc:
        reason = str(exc) if isinstance(exc, Failure) else "写入失败，请检查下载目录权限、剩余空间及微信连接。"
        if done == len(keys):
            result["errors"].append({"error": "传输结束异常，请先核对已保存文件。"})
        for key in keys[done:]:
            result["errors"].append({"id": key, "error": reason})
        return False
    return True


def execute(container, args):
    if args.action == "files":
        payload = {"query": args.exact if args.exact is not None else args.query,
                   "exact": args.exact is not None, "ext": args.ext.lstrip("."),
                   "offset": args.offset, "limit": 0 if args.count else args.limit}
        with request(container, payload) as source:
            data = read_header(source)
            if "error" in data:
                raise Failure(data["error"])
            return data
    result = {"files": [], "errors": []}
    valid = []
    for key in dict.fromkeys(args.ids):
        if re.fullmatch("[0-9a-f]{20}", key):
            valid.append(key)
        else:
            result["errors"].append({"error": "文件编号无效，请使用 files 返回的编号。"})
    # Bound the number of open descriptors and the lifetime of a single exec.
    for start in range(0, len(valid), 100):
        if not export_batch(container, valid[start:start+100], result):
            for key in valid[start+100:]:
                result["errors"].append({"id": key, "error": "前一批次中断，未开始。"})
            break
    return result


class Arguments(argparse.ArgumentParser):
    def error(self, message):
        if "--json" in sys.argv:
            print(json.dumps({"files": [], "errors": [{"error": message}]}, ensure_ascii=False))
            self.exit(2)
        super().error(message)


def main():
    parser = Arguments(prog="./wxlive")
    commands = parser.add_subparsers(dest="action", required=True)
    listing = commands.add_parser("files", help="按修改时间列出已下载附件")
    pattern = listing.add_mutually_exclusive_group()
    pattern.add_argument("--exact", help="完整文件名（含扩展名）")
    pattern.add_argument("--query", default="", help="文件名包含的文字")
    listing.add_argument("--ext", default="", help="扩展名，如 xlsx")
    listing.add_argument("--limit", default=20, type=int)
    listing.add_argument("--offset", default=0, type=int)
    listing.add_argument("--count", action="store_true", help="仅统计数量")
    exporting = commands.add_parser("export", help="把指定编号的附件复制到 Mac")
    exporting.add_argument("ids", nargs="+")
    for sub in (listing, exporting):
        sub.add_argument("--json", action="store_true")
    if not re.fullmatch("[0-9a-f]{64}", sys.argv[1]):
        parser.error("请从 ./wxlive 启动。")
    args = parser.parse_args(sys.argv[2:])
    if args.action == "files" and (not 1 <= args.limit <= 200 or args.offset < 0):
        parser.error("limit 应为 1–200，offset 不能小于 0。")
    try:
        result = execute(sys.argv[1], args)
    except Failure as exc:
        result = {"files": [], "errors": [{"error": str(exc)}]}
    except (OSError, ValueError, KeyError):
        result = {"files": [], "errors": [{"error": "读取失败，请检查独立微信连接。"}]}
    for row in result["files"]:
        row["modified"] = datetime.datetime.fromtimestamp(row.pop("mtime")).astimezone().isoformat()
    if args.json:
        print(json.dumps(result, ensure_ascii=False))
    else:
        if "total" in result:
            print("匹配", result["total"], "个文件")
        for f in result["files"]:
            print(f["id"], f["modified"], f["size"], f.get("path", f["name"]), sep="\t")
        for error in result.get("errors", []):
            print(error.get("id", ""), error["error"], file=sys.stderr)
    return 1 if result.get("errors") else 0


if __name__ == "__main__":
    sys.exit(main())
