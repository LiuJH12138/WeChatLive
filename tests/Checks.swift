import AppKit
import Darwin
import ImageIO

@main struct Tests {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--mock-launcher" {
            do { try mockLauncher() } catch { exit(91) }
            exit(0)
        }
        assert(Input.line("a\r\n9 Q") == "U 610a392051")
        assert(Input.line("\n") == "U 0a")
        assert(Input.line("汉") == "U e6b189")
        assert(Input.line("a\u{0}") == nil)
        assert(Input.line(String(repeating:"x",count:32769)) == nil)
        assert(Input.editing(36,shift:false) == nil)
        assert(Input.editing(51,shift:false) == "K back")
        assert(Upload.Receipt(uris:["file:///tmp/not-ours"]).command(count:1) == nil)
        assert(Upload.Receipt(uris:["file:///home/wechat/Downloads/WeChatLive/a/b"]).command(count:2) == nil)
        print("PASS native UTF-8 input, protocol escaping, key boundaries, upload receipts")
        var page = PageSelection()
        page.reset(query:"明细",count:3)
        page.toggle(1)
        assert(page.checked == IndexSet(integer:1))
        page.toggleAll()
        assert(page.checked == IndexSet(integersIn:0..<3))
        page.toggleAll()
        assert(page.checked.isEmpty)
        page.toggle(1)
        page.searchEdited("月报")
        page.toggleAll()
        assert(page.checked.isEmpty && page.needsSearch)
        page.reset(query:"明细",count:2)
        page.toggle(2)
        assert(page.checked.isEmpty)
        page.toggleAll()
        page.remove(0)
        assert(page.checked == IndexSet(integer:1))
        page.clear()
        assert(page.checked.isEmpty)
        page.reset(query:"明细",count:1)
        assert(page.checked.isEmpty)
        print("PASS  page selection, changed query and partial retry")

        let wide = NSRect(x:0,y:0,width:920,height:368)
        let tall = NSRect(x:0,y:0,width:560,height:768)
        for box in [wide,tall] {
            let r = Mapping.area(box)
            assert(r.width == 560 && r.height == 368)
            assert(Mapping.point(NSPoint(x:r.minX,y:r.minY),box)! == (0,0))
            assert(Mapping.point(NSPoint(x:r.midX,y:r.midY),box)! == (560,368))
            assert(Mapping.point(NSPoint(x:r.maxX-0.1,y:r.maxY-0.1),box)! == (1119,735))
            assert(Mapping.point(NSPoint(x:r.maxX,y:r.maxY),box) == nil)
            assert(Mapping.point(NSPoint(x:1,y:1),box) == nil)
        }
        for s in ["", "hi\n9 Q", "a\r", "b\u{2028}", "a\u{0}", String(repeating:"测",count:161)] {
            assert(Mapping.draft(s) == nil)
        }
        assert(Mapping.draft("测试 abc") == "T 测试 abc")
        for bytes in [[UInt8](), [UInt8](repeating:0,count:20), [87,76,88,52,255,255,255,255]+[UInt8](repeating:0,count:12),
                      [87,76,88,52,1]+[UInt8](repeating:0,count:16)] {
            let pipe = Pipe()
            pipe.fileHandleForWriting.write(Data(bytes))
            pipe.fileHandleForWriting.closeFile()
            assert(Packet.read(from:pipe.fileHandleForReading) == nil)
        }
        let ctx = CGContext(data:nil,width:240,height:240,bitsPerComponent:8,bytesPerRow:240,
                            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!

        // Dispatch synthetic input directly into an unattached view. Never
        // post system events or open a connection to a WeChat desktop.
        let input = Surface(frame:NSRect(x:0,y:0,width:1120,height:736))
        var sent:[String] = []
        input.frameData = Packet(image:ctx.makeImage()!,seq:1,ack:0,flags:0)
        input.event = { sent.append($0) }
        func key(_ code:UInt16,_ value:String,_ flags:NSEvent.ModifierFlags = [],repeatKey:Bool = false) {
            let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                  timestamp:0,windowNumber:0,context:nil,characters:value,charactersIgnoringModifiers:value,
                  isARepeat:repeatKey,keyCode:code)!
            input.keyDown(with:e)
        }
        key(36,"\r")
        assert(sent.isEmpty)
        input.focusedByClick = true
        input.setMarkedText("zhong",selectedRange:NSRange(location:5,length:0),replacementRange:NSRange(location:0,length:0))
        assert(sent.isEmpty && input.hasMarkedText())
        input.insertText("中",replacementRange:NSRange(location:0,length:5))
        assert(!input.hasMarkedText())
        key(36,"\r",.shift)
        key(36,"\r",repeatKey:true)
        key(51,"\u{7f}")
        key(36,"\r")
        assert(sent == ["U e4b8ad","U 0a","K back","R enter"])
        input.frameData = nil
        key(36,"\r")
        assert(sent.count == 4)
        print("PASS marked text, commit, Shift-Return, autorepeat, Backspace, Return, disconnected view")
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:240,height:240))
        for i in 0..<3 {
            let x = i==1 ? 186 : 30
            let y = i==2 ? 186 : 30
            for j in 0...2 {
                ctx.setFillColor(gray:j==1 ? 1:0,alpha:1)
                ctx.fill(CGRect(x:x+j*3,y:y+j*3,width:21-6*j,height:21-6*j))
            }
            assert(Markers.present(ctx.makeImage()!) == (i==2))
        }
        print("PASS  finder marks")
        print("PASS  viewport, draft boundaries, malformed and truncated frames")
        do { try lifecycleChecks() }
        catch { print("FAIL offline launcher tests", error); exit(1) }
    }
}

// Each generated shell launcher execs this binary in a separate, time-limited
// helper mode. No viewer, installed launcher, real files or desktop required.
private func mockLauncher() throws {
    signal(SIGALRM, SIG_DFL)
    alarm(8)
    let url = URL(fileURLWithPath:CommandLine.arguments[2])
    let name = url.lastPathComponent
    let args = Array(CommandLine.arguments.dropFirst(3))
    func mark(_ ext:String, _ value:String = "ok") throws {
        try Data(value.utf8).write(to:url.appendingPathExtension(ext), options:.atomic)
    }
    if ["ignore","pressure","busy","hung-files"].contains(name) || name.hasSuffix(".holder") {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
    }
    try mark("pid",String(getpid()))
    let out = FileHandle.standardOutput
    if args.first != "stream" {
        guard args.last == "--json" else { exit(92) }
        switch name {
        case "list": print(#"{"files":[],"total":0}"#)
        case "partial": print(#"{"files":[],"errors":[{"error":"partial"}]}"#); exit(1)
        case "invalid": print(#"{"files":[]}"#); exit(1)
        case "linger":
            try mark("ready",String(uptime))
            try out.close()
            while true { pause() }
        case "busy", "hung-files": while true { pause() }
        default: exit(93)
        }
        return
    }
    let mode = name == "normal" ? "personal" : name == "ignore" ? "interactive" : "view"
    guard args == ["stream",mode] else { exit(94) }
    let frame = url.deletingLastPathComponent().appendingPathComponent("frame")
    switch name {
    case "normal":
        try out.write(contentsOf:Data(contentsOf:frame))
        guard readLine() == "7 P" else { exit(95) }
        try mark("input")
        guard readLine() == "0 Q" else { exit(96) }
        try mark("quit")
        return
    case "ignore":
        try out.write(contentsOf:Data(contentsOf:frame))
        while readLine() != nil {}
    case "pending":
        try out.write(contentsOf:Data(contentsOf:frame))
        try mark("written")
        return
    case "bad": try out.write(contentsOf:Data(count:20))
    case "short":
        try out.write(contentsOf:Data(contentsOf:frame).prefix(27))
        try out.close()
    case "eof": try out.close()
    case "offline": exit(69)
    case "fail1": exit(1)
    case "pressure":
        var input = pollfd(fd:STDIN_FILENO,events:Int16(POLLIN),revents:0)
        if poll(&input,1,3_000) > 0 && input.revents & Int16(POLLIN) != 0 { try mark("buffered") }
    case "orphan":
        while !FileManager.default.fileExists(atPath:url.path+".holder.pid") { usleep(1_000) }
        return
    default: break // no frame and no stdin read
    }
    while true { pause() }
}

private struct CheckFailure: Error { let line: Int }
private func check(_ ok: Bool, line: Int = #line) throws {
    if !ok { throw CheckFailure(line:line) }
}

private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
private func until(_ timeout:TimeInterval = 1.5, _ condition:() -> Bool) -> Bool {
    let deadline = uptime + timeout
    while !condition() && uptime < deadline {
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.005))
    }
    return condition()
}
private func gone(_ pid:pid_t) -> Bool { pid > 1 && kill(pid,0) == -1 && errno == ESRCH }

private func lifecycleChecks() throws {
    let fm = FileManager.default
    let tmp = getenv("TMPDIR").map { URL(fileURLWithPath:String(cString:$0)) } ?? fm.temporaryDirectory
    let dir = tmp.appendingPathComponent("wxlive-mocks-" + UUID().uuidString)
    try fm.createDirectory(at:dir, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
    defer { if fm.fileExists(atPath:dir.path) { try? fm.removeItem(at:dir) } }
    func file(_ name:String) -> URL { dir.appendingPathComponent(name) }
    func exists(_ name:String) -> Bool { fm.fileExists(atPath:file(name).path) }
    try fm.createSymbolicLink(at:file("runner"), withDestinationURL:URL(fileURLWithPath:CommandLine.arguments[0]))
    func launcher(_ name:String) throws -> URL {
        let script = #"""
        #!/bin/sh
        runner="${0%/*}/runner"
        case "$0" in
          */inherited|*/orphan) "$runner" --mock-launcher "$0.holder" "$@" & ;;
        esac
        exec "$runner" --mock-launcher "$0" "$@"
        """#
        try check(fm.createFile(atPath:file(name).path,contents:Data(script.utf8),attributes:[.posixPermissions:0o700]))
        return file(name)
    }
    func pid(_ name:String) throws -> pid_t {
        try check(until(4) { exists(name+".pid") })
        let text = try String(contentsOf:file(name+".pid"),encoding:.utf8)
        guard let value = pid_t(text), value > 1 else { throw CheckFailure(line:#line) }
        return value
    }
    let ctx = CGContext(data:nil,width:1120,height:736,bitsPerComponent:8,bytesPerRow:1120,
                        space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
    ctx.setFillColor(gray:0.5,alpha:1)
    ctx.fill(CGRect(x:0,y:0,width:1120,height:736))
    let jpeg = NSMutableData()
    let encoder = CGImageDestinationCreateWithData(jpeg,"public.jpeg" as CFString,1,nil)!
    CGImageDestinationAddImage(encoder,ctx.makeImage()!,nil)
    try check(CGImageDestinationFinalize(encoder))
    let header: [UInt32] = [0x34584c57,UInt32(jpeg.length),7,3,5]
    var frame = header.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
    frame.append(jpeg as Data)
    try frame.write(to:file("frame"))

    func stream(_ name:String) throws {
        var session: LocalStream? = LocalStream()
        defer { session?.end() }
        let released = { [weak session] in session == nil }
        var frames = 0, closes = 0, valid = true, offline = false
        session?.onFrame = { p in
            frames += 1
            valid = p.image.width == 1120 && p.image.height == 736 && p.seq == 7 && p.ack == 3 && p.flags == 5
        }
        session?.onClose = { [weak session] in
            closes += 1
            offline = session?.dockerOffline == true
        }
        try session?.start(interactive:name == "normal" || name == "ignore", personal:name == "normal",
                           launcher:launcher(name))
        if name == "pending" {
            // Keep the main queue blocked until the frame and EOF have been produced.
            let deadline = uptime + 4.0
            while !exists("pending.written") && uptime < deadline { usleep(1_000) }
            try check(exists("pending.written"))
            usleep(50_000)
            session?.end()
        }
        let leader = try pid(name)
        let holder = name == "inherited" || name == "orphan" ? try pid(name+".holder") : nil
        let connected = name == "normal" || name == "ignore"
        let failed = ["bad","short","eof","orphan","offline","fail1"].contains(name)
        if connected { try check(until { frames == 1 }) }
        if name == "normal" {
            session?.write("7 P")
            try check(until { exists("normal.input") })
        }
        if name == "pressure" {
            let large = "9 U " + String(repeating:"61",count:32768)
            for _ in 0..<128 { session?.write(large) }
            try check(until { exists("pressure.buffered") })
        }
        let start = uptime
        if failed {
            try check(until { closes == 1 && gone(leader) })
        } else if name == "release" {
            session = nil // dropping the owner must also stop a blocked reader
        } else {
            session?.end()
            try check(gone(leader)) // no old launcher at the next connect
            session?.write("8 P")
            session?.end()
        }
        if name == "normal" { try check(exists("normal.quit")) }
        if let holder = holder { try check(until { gone(holder) }) }
        if !name.hasPrefix("rapid-") { RunLoop.current.run(until:Date(timeIntervalSinceNow:0.02)) }
        session = nil
        try check(until { released() && gone(leader) })
        try check(uptime-start < 1.5 && valid && frames == (connected ? 1 : 0) && closes == (failed ? 1 : 0) && offline == (name == "offline"))
        print("PASS stream",name,"pid",leader,"frames",frames,"close",closes,"offline",offline,"stop ms",Int((uptime-start)*1000))
    }
    for name in ["normal","stalled","ignore","bad","short","eof","offline","fail1","inherited","orphan","release","pending"] {
        try stream(name)
    }
    for i in 0..<5 { try stream("rapid-\(i)") }

    let list = try FileReply.run(["files"],process:LocalProcess(),launcher:launcher("list"))
    try check(list.total == 0 && list.listMessage(offset:0).contains("请先在微信里下载"))
    try check(list.listMessage(offset:50).contains("上一页") && !list.listMessage(offset:50).contains("下载"))
    let partial = try FileReply.run(["export"],process:LocalProcess(),launcher:launcher("partial"))
    try check(partial.errors?.first?.error == "partial")
    for name in ["invalid","linger"] {
        do {
            _ = try FileReply.run(["files"],process:LocalProcess(),launcher:launcher(name))
            throw CheckFailure(line:#line)
        } catch CocoaError.fileReadUnknown {}
        let child = try pid(name)
        try check(gone(child))
        if name == "linger" {
            // Measure from pipe closure, excluding loading this AppKit-linked helper.
            let text = try String(contentsOf:file("linger.ready"),encoding:.utf8)
            guard let ready = Double(text) else { throw CheckFailure(line:#line) }
            let delay = uptime - ready
            print("FileReply EOF to exit ms",Int(delay*1000),"pid",child)
            try check(delay < 2)
        }
    }
    let early = LocalProcess()
    early.stop()
    do {
        _ = try FileReply.run(["files"],process:early,launcher:launcher("cancelled"))
        throw CheckFailure(line:#line)
    } catch CocoaError.userCancelled {}
    try check(!exists("cancelled.pid"))
    let task = LocalProcess(), cancelled = DispatchSemaphore(value:0)
    defer { task.stop() }
    let busy = try launcher("busy")
    DispatchQueue.global().async {
        do { _ = try FileReply.run(["export"],process:task,launcher:busy) }
        catch { cancelled.signal() }
    }
    let exporting = try pid("busy")
    try stream("pressure") // its forced kill must leave the file request alone
    try check(kill(exporting,0) == 0)
    task.stop()
    try check(cancelled.wait(timeout:.now()+1) == .success && gone(exporting))
    // A hung list/export that emits no bytes at all must time out and reap its child.
    final class FlagBox {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    let hungDone = DispatchSemaphore(value:0)
    let hungLauncher = try launcher("hung-files")
    let hungBox = FlagBox()
    let hungStart = uptime
    DispatchQueue.global().async {
        do { _ = try FileReply.run(["files"],process:LocalProcess(),launcher:hungLauncher,timeout:0.9) }
        catch CocoaError.fileReadUnknown { hungBox.set(); hungDone.signal() }
        catch { hungDone.signal() }
    }
    let hungPid = try pid("hung-files")
    try check(hungDone.wait(timeout:.now()+3) == .success)
    let hungElapsed = uptime - hungStart
    try check(hungBox.get() && hungElapsed >= 0.4 && hungElapsed < 2.5 && gone(hungPid))
    print("PASS file reply, empty pages, partial errors, cancel before/during export and hung timeout")
    let names = try fm.contentsOfDirectory(atPath:dir.path).filter { $0.hasSuffix(".pid") }
    let pids = try names.map { try pid(String($0.dropLast(4))) }.sorted()
    // 18 streams, 2 inherited writers and 6 file requests. Early cancel must not launch.
    try check(pids.count == 26 && pids.allSatisfy(gone))
    try fm.removeItem(at:dir)
    try check(!fm.fileExists(atPath:dir.path))
    print("PASS reaped all \(pids.count) PIDs",pids,"removed",dir.path)
}
