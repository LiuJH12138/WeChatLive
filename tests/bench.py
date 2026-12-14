#!/usr/bin/env python3
"""Run ONLY at a visible, centered WeChat login prompt. No account is needed."""
import os, select, statistics, struct, subprocess, time, zlib

BASE = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if subprocess.check_output([BASE+"/wxlive", "status"], text=True).strip() != "running":
    raise SystemExit("start the isolated desktop first")
process = subprocess.Popen(["/usr/local/bin/docker", "--context", "desktop-linux",
    "exec", "-i", "wxwindowkit-live-4", "/usr/local/bin/wxpipe"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
deadline = time.monotonic()+20

def exact(n):
    chunks = bytearray()
    while len(chunks)<n:
        if not select.select([process.stdout], [], [], max(0,deadline-time.monotonic()))[0]:
            raise TimeoutError("missing frame")
        data = os.read(process.stdout.fileno(), n-len(chunks))
        if not data:
            raise EOFError("pipe closed")
        chunks.extend(data)
    return chunks

def frame():
    magic,size,seq,ack,flags = struct.unpack("<5I",exact(20))
    if magic!=0x34584c57 or not 512<size<4000000:
        raise ValueError("frame format")
    jpeg=exact(size)
    if not (jpeg.startswith(b"\xff\xd8") and jpeg.endswith(b"\xff\xd9")):
        raise ValueError("JPEG format")
    return seq,ack,flags,zlib.crc32(jpeg),time.monotonic()

try:
    seq,ack,flags,prev,t0=frame()
    assert seq==1 and flags==1
    pings=[]
    for i in range(1,11):
        start=time.monotonic()
        process.stdin.write(f"{i} P\n".encode())
        while True:
            seq,ack,flags,prev,t0=frame()
            if ack==i:
                pings.append((t0-start)*1000)
                break
    process.stdin.write(b"11 B\n")
    times=[]
    different=0
    while True:
        seq,ack,flags,crc,t=frame()
        if ack!=11:
            continue
        if not flags&2:
            break
        if flags&1 and crc!=prev:
            different+=1
        prev=crc
        times.append(t)
    if not times:
        raise SystemExit("no moving login window; test was not started")
    duration=t-times[0]
    gaps=sorted((b-a)*1000 for a,b in zip(times,times[1:]))
    print(f"duration={duration:.3f}s frames={len(times)} changed={different} "
          f"changed_fps={different/duration:.2f} p95_gap={gaps[int(len(gaps)*.95)]:.1f}ms "
          f"ping_median={statistics.median(pings):.1f}ms")
    if different/duration<20:
        raise SystemExit("below 20 changed frames/s")
finally:
    try:
        process.stdin.write(b"12 Q\n")
    except BrokenPipeError:
        pass
    process.stdin.close()
    process.stdout.close()
    process.wait(timeout=5)
