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
        assert(Input.line(String(repeating: "x", count: 131_073)) == nil)
        assert(Input.line(String(repeating: "x", count: 40_000)) != nil)

        assert(Input.editing(36, flags: []) == nil)
        assert(Input.editing(51, flags: []) == "K back")
        assert(Input.editing(51, flags: .option) == "K wordBack")
        assert(Input.editing(51, flags: .command) == "K lineBack")
        assert(Input.editing(123, flags: .command) == "K home")
        assert(Input.editing(124, flags: [.command, .shift]) == "K shiftEnd")
        assert(Input.editing(123, flags: .option) == "K wordLeft")
        assert(Input.editing(124, flags: [.option, .shift]) == "K shiftWordRight")
        assert(Input.editing(48, flags: []) == "K tab")
        assert(Input.editing(48, flags: .shift) == "K shiftTab")
        assert(Input.editing(116, flags: []) == "K pageUp")
        assert(Input.editing(121, flags: .shift) == "K shiftPageDown")

        assert(Upload.Receipt(uris: ["file:///tmp/not-ours"], error: nil).command(count: 1) == nil)
        assert(Upload.Receipt(uris: ["file:///home/wechat/Downloads/WeChatLive/a/b"], error: nil).command(count: 2) == nil)
        assert(Upload.Receipt(uris: nil, error: "不支持空文件").command(count: 1) == nil)
        print("PASS native UTF-8 input, full Mac shortcuts, upload receipts")

        var page = PageSelection()
        page.reset(query: "明细", count: 3)
        page.toggle(1)
        assert(page.checked == IndexSet(integer: 1))
        page.toggleAll()
        assert(page.checked == IndexSet(integersIn: 0..<3))
        page.toggleAll()
        assert(page.checked.isEmpty)
        page.toggle(1)
        page.searchEdited("月报")
        page.toggleAll()
        assert(page.checked.isEmpty && page.needsSearch)
        page.reset(query: "明细", count: 2)
        page.toggle(2)
        assert(page.checked.isEmpty)
        page.toggleAll()
        page.remove(0)
        assert(page.checked == IndexSet(integer: 1))
        page.clear()
        assert(page.checked.isEmpty)
        print("PASS page selection, changed query and partial retry")

        // Dynamic resolution mapping checks (1120x736 and 1280x840)
        let wide = NSRect(x: 0, y: 0, width: 920, height: 368)
        let tall = NSRect(x: 0, y: 0, width: 560, height: 768)
        for box in [wide, tall] {
            let r = Mapping.area(box)
            assert(r.width == 560 && r.height == 368)
            assert(Mapping.point(NSPoint(x: r.minX, y: r.minY), box)! == (0, 0))
            assert(Mapping.point(NSPoint(x: r.midX, y: r.midY), box)! == (560, 368))
            assert(Mapping.point(NSPoint(x: r.maxX - 0.1, y: r.maxY - 0.1), box)! == (1119, 735))
            assert(Mapping.point(NSPoint(x: r.maxX, y: r.maxY), box) == nil)
            assert(Mapping.point(NSPoint(x: 1, y: 1), box) == nil)
        }
        let hd = NSSize(width: 1280, height: 840)
        let hdBox = NSRect(x: 0, y: 0, width: 640, height: 420)
        assert(Mapping.point(NSPoint(x: 320, y: 210), hdBox, source: hd)! == (640, 420))
        assert(Mapping.clampedPoint(NSPoint(x: -50, y: 999), hdBox, source: hd)! == (0, 839))

        // Malformed and truncated WXL5 frames
        for bytes in [
            [UInt8](),
            [UInt8](repeating: 0, count: 24),
            [87, 76, 88, 53, 255, 255, 255, 255] + [UInt8](repeating: 0, count: 16),
            [87, 76, 88, 53, 1, 0, 0, 0] + [UInt8](repeating: 0, count: 16)
        ] {
            let pipe = Pipe()
            pipe.fileHandleForWriting.write(Data(bytes))
            pipe.fileHandleForWriting.closeFile()
            assert(Packet.read(from: pipe.fileHandleForReading) == nil)
        }

        // Valid zero-byte WXL5 heartbeat packet + clipboard packets
        do {
            let pipe = Pipe()
            let hbHeader: [UInt32] = [Packet.magic, 0, 12, 9, 4 | 128, (1280 << 16) | 840]
            let clipText = Data("你好 WeChatLive 5.0".utf8)
            let clipHeader: [UInt32] = [Packet.magic, UInt32(clipText.count), 12, 9, 4 | (1 << 8), 0]
            var blob = hbHeader.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
            blob.append(clipHeader.map { $0.littleEndian }.withUnsafeBytes { Data($0) })
            blob.append(clipText)
            pipe.fileHandleForWriting.write(blob)
            pipe.fileHandleForWriting.closeFile()
            var got = false
            if case .frame(let p)? = Packet.readEvent(from: pipe.fileHandleForReading, receivedBytes: &got) {
                assert(got && p.image == nil && p.width == 1280 && p.height == 840 && p.seq == 12 && p.ack == 9 && p.readOnly)
            } else { assertionFailure("expected heartbeat frame") }
            if case .clipboard(.text(let s))? = Packet.readEvent(from: pipe.fileHandleForReading, receivedBytes: &got) {
                assert(s == "你好 WeChatLive 5.0")
            } else { assertionFailure("expected clipboard text") }
        }
        print("PASS WXL5 dynamic frames, zero-byte heartbeats and clipboard events")

        let ctx = CGContext(data: nil, width: 240, height: 240, bitsPerComponent: 8, bytesPerRow: 240,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        let input = Surface(frame: NSRect(x: 0, y: 0, width: 1120, height: 736))
        var sent: [String] = []
        input.frameData = Packet(image: ctx.makeImage()!, width: 1120, height: 736, seq: 1, ack: 0, flags: 5)
        input.event = { sent.append($0) }
        func key(_ code: UInt16, _ value: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                     timestamp: 0, windowNumber: 0, context: nil, characters: value,
                                     charactersIgnoringModifiers: value, isARepeat: repeatKey, keyCode: code)!
            input.keyDown(with: e)
        }
        // Immediate keyboard input works without prior click
        input.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: 0, length: 0))
        assert(sent.isEmpty && input.hasMarkedText())
        input.insertText("中", replacementRange: NSRange(location: 0, length: 5))
        assert(!input.hasMarkedText())
        key(36, "\r", .shift)
        key(36, "\r", .option)
        key(36, "\r", repeatKey: true)
        key(51, "\u{7f}")
        key(36, "\r")
        key(123, "", .option)
        assert(sent == ["U e4b8ad", "U 0a", "U 0a", "K back", "K return", "K wordLeft"])

        // Read-only lock blocks input
        input.readOnly = true
        key(36, "\r")
        assert(sent.count == 6)
        input.readOnly = false

        // Disconnected surface blocks input
        input.frameData = nil
        key(36, "\r")
        assert(sent.count == 6)
        print("PASS immediate typing, IME, Shift/Option-Return, shortcuts, readOnly and disconnected view")

        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
        for i in 0..<3 {
            let x = i == 1 ? 186 : 30
            let y = i == 2 ? 186 : 30
            for j in 0...2 {
                ctx.setFillColor(gray: j == 1 ? 1 : 0, alpha: 1)
                ctx.fill(CGRect(x: x + j * 3, y: y + j * 3, width: 21 - 6 * j, height: 21 - 6 * j))
            }
            assert(Markers.present(ctx.makeImage()!) == (i == 2))
        }
        print("PASS finder marks")
        do { try lifecycleChecks() }
        catch { print("FAIL offline launcher tests", error); exit(1) }
    }
}

private func mockLauncher() throws {
    signal(SIGALRM, SIG_DFL)
    alarm(8)
    let url = URL(fileURLWithPath: CommandLine.arguments[2])
    let name = url.lastPathComponent
    let args = Array(CommandLine.arguments.dropFirst(3))
    func mark(_ ext: String, _ value: String = "ok") throws {
        try Data(value.utf8).write(to: url.appendingPathExtension(ext), options: .atomic)
    }
    if ["ignore", "pressure", "busy", "hung-files"].contains(name) || name.hasSuffix(".holder") {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
    }
    try mark("pid", String(getpid()))
    let out = FileHandle.standardOutput
    if args.first != "stream" {
        guard args.last == "--json" else { exit(92) }
        switch name {
        case "list": print(#"{"files":[],"total":0}"#)
        case "partial": print(#"{"files":[],"errors":[{"error":"partial"}]}"#); exit(1)
        case "invalid": print(#"{"files":[]}"#); exit(1)
        case "linger":
            try mark("ready", String(uptime))
            try out.close()
            while true { pause() }
        case "busy", "hung-files": while true { pause() }
        default: exit(93)
        }
        return
    }
    let expectedArgs = name == "readonly" ? ["stream", "readonly"] : ["stream"]
    guard args == expectedArgs else { exit(94) }
    let frame = url.deletingLastPathComponent().appendingPathComponent("frame")
    switch name {
    case "normal":
        try out.write(contentsOf: Data(contentsOf: frame))
        let clip = Data("hello-sync".utf8)
        let ch: [UInt32] = [Packet.magic, UInt32(clip.count), 7, 3, 4 | (1 << 8), 0]
        var pkt = ch.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
        pkt.append(clip)
        try out.write(contentsOf: pkt)
        guard readLine() == "7 P" else { exit(95) }
        try mark("input")
        guard readLine() == "0 Q" else { exit(96) }
        try mark("quit")
        return
    case "readonly", "ignore":
        try out.write(contentsOf: Data(contentsOf: frame))
        while readLine() != nil {}
    case "pending":
        try out.write(contentsOf: Data(contentsOf: frame))
        try mark("written")
        return
    case "bad": try out.write(contentsOf: Data(count: 24))
    case "short":
        try out.write(contentsOf: Data(contentsOf: frame).prefix(31))
        try out.close()
    case "eof": try out.close()
    case "offline": exit(69)
    case "fail1": exit(1)
    case "pressure":
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        if poll(&input, 1, 3_000) > 0 && input.revents & Int16(POLLIN) != 0 { try mark("buffered") }
    case "orphan":
        while !FileManager.default.fileExists(atPath: url.path + ".holder.pid") { usleep(1_000) }
        return
    default: break
    }
    while true { pause() }
}

private struct CheckFailure: Error { let line: Int }
private func check(_ ok: Bool, line: Int = #line) throws {
    if !ok { throw CheckFailure(line: line) }
}

private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
private func until(_ timeout: TimeInterval = 1.5, _ condition: () -> Bool) -> Bool {
    let deadline = uptime + timeout
    while !condition() && uptime < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    }
    return condition()
}
private func gone(_ pid: pid_t) -> Bool { pid > 1 && kill(pid, 0) == -1 && errno == ESRCH }

private func lifecycleChecks() throws {
    let fm = FileManager.default
    let tmp = getenv("TMPDIR").map { URL(fileURLWithPath: String(cString: $0)) } ?? fm.temporaryDirectory
    let dir = tmp.appendingPathComponent("wxlive-mocks-" + UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { if fm.fileExists(atPath: dir.path) { try? fm.removeItem(at: dir) } }
    func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
    func exists(_ name: String) -> Bool { fm.fileExists(atPath: file(name).path) }
    try fm.createSymbolicLink(at: file("runner"), withDestinationURL: URL(fileURLWithPath: CommandLine.arguments[0]))
    func launcher(_ name: String) throws -> URL {
        let script = #"""
        #!/bin/sh
        runner="${0%/*}/runner"
        case "$0" in
          */inherited|*/orphan) "$runner" --mock-launcher "$0.holder" "$@" & ;;
        esac
        exec "$runner" --mock-launcher "$0" "$@"
        """#
        try check(fm.createFile(atPath: file(name).path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]))
        return file(name)
    }
    func pid(_ name: String) throws -> pid_t {
        try check(until(4) { exists(name + ".pid") })
        let text = try String(contentsOf: file(name + ".pid"), encoding: .utf8)
        guard let value = pid_t(text), value > 1 else { throw CheckFailure(line: #line) }
        return value
    }

    let ctx = CGContext(data: nil, width: 1120, height: 736, bitsPerComponent: 8, bytesPerRow: 1120,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    ctx.setFillColor(gray: 0.5, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 1120, height: 736))
    let jpeg = NSMutableData()
    let encoder = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(encoder, ctx.makeImage()!, nil)
    try check(CGImageDestinationFinalize(encoder))
    let header: [UInt32] = [Packet.magic, UInt32(jpeg.length), 7, 3, 5, (1120 << 16) | 736]
    var frame = header.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
    frame.append(jpeg as Data)
    try frame.write(to: file("frame"))

    func stream(_ name: String) throws {
        var session: LocalStream? = LocalStream()
        defer { session?.end() }
        let released = { [weak session] in session == nil }
        var frames = 0, closes = 0, valid = true, offline = false
        var syncedText: String?
        session?.onFrame = { p in
            frames += 1
            valid = p.image?.width == 1120 && p.image?.height == 736 && p.seq == 7 && p.ack == 3 && p.flags == 5
        }
        session?.onClipboard = { payload in
            if case .text(let s) = payload { syncedText = s }
        }
        session?.onClose = { [weak session] in
            closes += 1
            offline = session?.dockerOffline == true
        }
        try session?.start(readOnly: name == "readonly", launcher: launcher(name))
        if name == "pending" {
            let deadline = uptime + 4.0
            while !exists("pending.written") && uptime < deadline { usleep(1_000) }
            try check(exists("pending.written"))
            usleep(50_000)
            session?.end()
        }
        let leader = try pid(name)
        let holder = name == "inherited" || name == "orphan" ? try pid(name + ".holder") : nil
        let connected = name == "normal" || name == "ignore" || name == "readonly"
        let failed = ["bad", "short", "eof", "orphan", "offline", "fail1"].contains(name)
        if connected { try check(until { frames == 1 }) }
        if name == "normal" {
            try check(until { syncedText == "hello-sync" })
            session?.write("7 P")
            try check(until { exists("normal.input") })
        }
        if name == "pressure" {
            let large = "9 U " + String(repeating: "61", count: 32768)
            for _ in 0..<128 { session?.write(large) }
            try check(until { exists("pressure.buffered") })
        }
        let start = uptime
        if failed {
            try check(until { closes == 1 && gone(leader) })
        } else if name == "release" {
            session = nil
        } else {
            session?.end()
            try check(gone(leader))
            session?.write("8 P")
            session?.end()
        }
        if name == "normal" { try check(exists("normal.quit")) }
        if let holder = holder { try check(until { gone(holder) }) }
        if !name.hasPrefix("rapid-") { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        session = nil
        try check(until { released() && gone(leader) })
        try check(uptime - start < 1.5 && valid && frames == (connected ? 1 : 0) && closes == (failed ? 1 : 0) && offline == (name == "offline"))
        print("PASS stream", name, "pid", leader, "frames", frames, "close", closes, "offline", offline, "stop ms", Int((uptime - start) * 1000))
    }

    for name in ["normal", "readonly", "stalled", "ignore", "bad", "short", "eof", "offline", "fail1", "inherited", "orphan", "release", "pending"] {
        try stream(name)
    }
    for i in 0..<5 { try stream("rapid-\(i)") }

    let list = try FileReply.run(["files"], process: LocalProcess(), launcher: launcher("list"))
    try check(list.total == 0 && list.listMessage(offset: 0).contains("请先在微信里下载"))
    try check(list.listMessage(offset: 50).contains("上一页") && !list.listMessage(offset: 50).contains("下载"))
    let partial = try FileReply.run(["export"], process: LocalProcess(), launcher: launcher("partial"))
    try check(partial.errors?.first?.error == "partial")
    for name in ["invalid", "linger"] {
        do {
            _ = try FileReply.run(["files"], process: LocalProcess(), launcher: launcher(name))
            throw CheckFailure(line: #line)
        } catch CocoaError.fileReadUnknown {}
        let child = try pid(name)
        try check(gone(child))
        if name == "linger" {
            let text = try String(contentsOf: file("linger.ready"), encoding: .utf8)
            guard let ready = Double(text) else { throw CheckFailure(line: #line) }
            let delay = uptime - ready
            print("FileReply EOF to exit ms", Int(delay * 1000), "pid", child)
            try check(delay < 2)
        }
    }
    let early = LocalProcess()
    early.stop()
    do {
        _ = try FileReply.run(["files"], process: early, launcher: launcher("cancelled"))
        throw CheckFailure(line: #line)
    } catch CocoaError.userCancelled {}
    try check(!exists("cancelled.pid"))
    let task = LocalProcess(), cancelled = DispatchSemaphore(value: 0)
    defer { task.stop() }
    let busy = try launcher("busy")
    DispatchQueue.global().async {
        do { _ = try FileReply.run(["export"], process: task, launcher: busy) }
        catch { cancelled.signal() }
    }
    let exporting = try pid("busy")
    try stream("pressure")
    try check(kill(exporting, 0) == 0)
    task.stop()
    try check(cancelled.wait(timeout: .now() + 1) == .success && gone(exporting))

    final class FlagBox {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    let hungDone = DispatchSemaphore(value: 0)
    let hungLauncher = try launcher("hung-files")
    let hungBox = FlagBox()
    let hungStart = uptime
    DispatchQueue.global().async {
        do { _ = try FileReply.run(["files"], process: LocalProcess(), launcher: hungLauncher, timeout: 0.9) }
        catch CocoaError.fileReadUnknown { hungBox.set(); hungDone.signal() }
        catch { hungDone.signal() }
    }
    let hungPid = try pid("hung-files")
    try check(hungDone.wait(timeout: .now() + 3) == .success)
    let hungElapsed = uptime - hungStart
    try check(hungBox.get() && hungElapsed >= 0.4 && hungElapsed < 2.5 && gone(hungPid))
    print("PASS file reply, empty pages, partial errors, cancel before/during export and hung timeout")

    let names = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pid") }
    let pids = try names.map { try pid(String($0.dropLast(4))) }.sorted()
    // 19 streams, 2 inherited writers and 6 file requests.
    try check(pids.count == 27 && pids.allSatisfy(gone))
    try fm.removeItem(at: dir)
    try check(!fm.fileExists(atPath: dir.path))
    print("PASS reaped all \(pids.count) PIDs removed \(dir.path)")
}
