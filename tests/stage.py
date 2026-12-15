"""No WeChat, network or real Downloads folder."""
import importlib.util
from contextlib import ExitStack
from pathlib import Path
import io, os, tempfile, time

spec = importlib.util.spec_from_file_location("handoff", Path(__file__).resolve().parents[1]/"files/stage.py")
stage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)


def reject(call):
    try:
        call()
    except (ValueError, EOFError, OSError):
        return
    raise AssertionError("unexpected success")


with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
    top = Path(tmp)
    client = top/"test"
    client.mkdir()
    originals = [top/"月报 #1👩‍💻.csv", top/"budget.pdf"]
    originals[0].write_text("name\nmock\n")
    originals[1].write_bytes(b"0123456789"*123456)
    files = [stage.prepare(str(f),stack) for f in originals]
    buf = io.BytesIO()
    stage.send(files,buf)
    body = buf.getvalue()
    root = client/"Downloads/WeChatLive"
    for bad in [body[:-2],body+b"x",body[:-5]+b"0"*5,body[:500]]:
        reject(lambda:stage.receive(io.BytesIO(bad),client))
        assert not list(root.iterdir())
    folder = root/stage.receive(io.BytesIO(body),client)
    for f in originals:
        result = folder/f.name
        assert result.read_bytes()==f.read_bytes() and (result.stat().st_mode&0o777)==0o600
    print("PASS uploaded Unicode names, multi-block content, digest, failure cleanup and permissions")
    link = top/"link"
    link.symlink_to(originals[0])
    reject(lambda:stage.prepare(str(link),stack))
    reject(lambda:stage.prepare(str(client),stack))
    for badname in ["../other","hidden/other",".key","a\nb","a:b",""]:
        reject(lambda:stage.check([{"name":badname,"size":3}]))
    reject(lambda:stage.check([{"name":"q","size":stage.LIMIT+1}]))
    reject(lambda:stage.check([{"name":"q","size":1}]*2))
    reject(lambda:stage.check([{"name":str(i),"size":1} for i in range(10)]))
    other = top/"other"
    other.mkdir()
    (other/"Downloads").symlink_to(client/"Downloads")
    reject(lambda:stage.receive(io.BytesIO(body),other))
    originals[0].write_text("changed")
    files[0][0].seek(0)
    reject(lambda:stage.send(files,io.BytesIO()))
    (folder/originals[1].name).write_text("changed in container")
    past = time.time()-90000
    os.utime(folder/".wx-batch",(past,past))
    stage.receive(io.BytesIO(body),client)
    assert not (folder/originals[0].name).exists()
    assert (folder/originals[1].name).read_text()=="changed in container"
    print("PASS refuse links, truncation, modified sources, invalid names, duplicates, limits; expire only unchanged staged copies")
