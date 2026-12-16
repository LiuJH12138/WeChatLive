import Foundation
import ImageIO
import Darwin

enum ClipboardPayload {
    case text(String)
    case png(Data)
}

struct Packet {
    let image: CGImage?
    let width, height: Int
    let seq, ack, flags: UInt32

    var changed: Bool { flags & 1 != 0 }
    var moved: Bool { flags & 2 != 0 }
    var supportsHome: Bool { flags & 4 != 0 }
    var supportsV5: Bool { flags & 4 != 0 }
    var mainActivated: Bool { flags & 8 != 0 }
    var mainUnavailable: Bool { flags & 16 != 0 }
    var inputOK: Bool { flags & 32 != 0 }
    var inputFailed: Bool { flags & 64 != 0 }
    var readOnly: Bool { flags & 128 != 0 }

    static let magic: UInt32 = 0x35584c57 // "WXL5"
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    enum Event {
        case frame(Packet)
        case clipboard(ClipboardPayload)
    }

    static func read(from file: FileHandle) -> Packet? {
        var bytes = false
        while let event = readEvent(from: file, receivedBytes: &bytes) {
            if case .frame(let packet) = event { return packet }
        }
        return nil
    }

    static func readEvent(from file: FileHandle, receivedBytes: inout Bool) -> Event? {
        func receive(_ length: Int) -> Data? {
            var result = Data()
            result.reserveCapacity(length)
            while result.count < length {
                guard let part = try? file.read(upToCount: length - result.count), !part.isEmpty else { return nil }
                receivedBytes = true
                result.append(part)
            }
            return result
        }
        guard let header = receive(24) else { return nil }
        let words = header.withUnsafeBytes { bytes in
            (0..<6).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        guard words[0] == magic else { return nil }
        let size = Int(words[1])
        let seq = words[2]
        let ack = words[3]
        let rawFlags = words[4]
        let dims = words[5]
        let kind = (rawFlags >> 8) & 0xff
        let flags = rawFlags & 0xff

        switch kind {
        case 0: // video frame or zero-byte heartbeat/ack
            let w = Int(dims >> 16), h = Int(dims & 0xffff)
            guard (320...4096).contains(w), (240...4096).contains(h), (0...8_388_608).contains(size) else { return nil }
            if size == 0 {
                return .frame(Packet(image: nil, width: w, height: h, seq: seq, ack: ack, flags: flags))
            }
            guard let jpeg = receive(size),
                  let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  props[kCGImagePropertyPixelWidth] as? Int == w,
                  props[kCGImagePropertyPixelHeight] as? Int == h,
                  let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return nil }
            return .frame(Packet(image: image, width: w, height: h, seq: seq, ack: ack, flags: flags))

        case 1: // clipboard UTF-8 text
            guard (1...262_144).contains(size),
                  let data = receive(size),
                  let text = String(data: data, encoding: .utf8)
            else { return nil }
            return .clipboard(.text(text))

        case 2: // clipboard PNG image
            guard (8...8_388_608).contains(size),
                  let data = receive(size),
                  data.prefix(8).elementsEqual(pngSignature)
            else { return nil }
            return .clipboard(.png(data))

        default:
            return nil
        }
    }
}

// A launcher can exit while a helper still holds its pipes. Create a private
// process group atomically and keep the leader's PID reserved until cleanup.
final class LocalProcess {
    private let input: Pipe?
    private let output = Pipe()
    var reader: FileHandle { output.fileHandleForReading }
    private let lock = NSLock()
    private let exited = DispatchGroup()
    private var pid: pid_t = 0
    private var stopped = false
    private var partialWrite = false
    private var status: Int32?

    init(stream: Bool = false) { input = stream ? Pipe() : nil }

    func start(_ url: URL, arguments: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, pid == 0, status == nil else { throw CocoaError(.userCancelled) }
        func check(_ error: Int32) throws {
            if error != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(error)) }
        }
        var attr: posix_spawnattr_t?
        var io: posix_spawn_file_actions_t?
        try check(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        try check(posix_spawn_file_actions_init(&io))
        defer { posix_spawn_file_actions_destroy(&io) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attr, Int16(flags)))
        var mask = sigset_t()
        try check(posix_spawnattr_setsigmask(&attr, &mask))
        try check(posix_spawnattr_setpgroup(&attr, 0))
        if let input = input {
            let fd = input.fileHandleForWriting.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try check(posix_spawn_file_actions_adddup2(&io, input.fileHandleForReading.fileDescriptor, STDIN_FILENO))
        } else {
            try check(posix_spawn_file_actions_addopen(&io, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        }
        try check(posix_spawn_file_actions_adddup2(&io, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_addopen(&io, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        var argv = ([url.path] + arguments).map { (arg: String) in strdup(arg) }
        defer { for arg in argv { free(arg) } }
        guard !argv.contains(where: { $0 == nil }) else { throw CocoaError(.fileReadUnknown) }
        argv.append(nil)
        var child: pid_t = 0
        try check(posix_spawn(&child, url.path, &io, &attr, &argv, environ))
        pid = child
        try? input?.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        exited.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self, child] in
            var info = siginfo_t(), result: Int32
            repeat { result = waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) }
            while result == -1 && errno == EINTR
            lock.lock()
            if result == 0 {
                if child > 1 { kill(-child, SIGKILL) }
                var code: Int32 = 0
                repeat { result = waitpid(child, &code, 0) } while result == -1 && errno == EINTR
                if result == child { status = code }
            }
            pid = 0
            lock.unlock()
            exited.leave()
        }
    }

    func waitForExit(timeout: TimeInterval = 1) -> Int32? {
        guard exited.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { stopped ? nil : status }
    }

    func writeData(_ data: Data) {
        guard let input = input, lock.withLock({ !stopped && pid > 1 }) else { return }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                lock.lock()
                guard !stopped, pid > 1 else { lock.unlock(); return }
                let n = Darwin.write(input.fileHandleForWriting.fileDescriptor, base + offset, bytes.count - offset)
                let error = errno
                if n > 0 {
                    offset += n
                    partialWrite = offset < bytes.count
                }
                lock.unlock()
                if n < 0 && error == EAGAIN { usleep(4_000) }
                else if n == 0 || (n < 0 && error != EINTR) { stop(); return }
            }
        }
    }

    func write(_ line: String) {
        writeData(Data((line + "\n").utf8))
    }

    func closeInput() {
        lock.lock()
        let pipe = input
        lock.unlock()
        try? pipe?.fileHandleForWriting.close()
    }

    private func signalGroup(_ signal: Int32) {
        lock.withLock { if pid > 1 { kill(-pid, signal) } }
    }

    func stop() {
        lock.lock()
        let first = !stopped
        stopped = true
        if first, let input = input {
            if pid > 1 && !partialWrite {
                _ = Darwin.write(input.fileHandleForWriting.fileDescriptor, "0 Q\n", 4)
            }
            try? input.fileHandleForWriting.close()
        }
        if first, input == nil, pid > 1 { kill(-pid, SIGINT) }
        lock.unlock()

        if exited.wait(timeout: .now() + 0.08) == .timedOut {
            signalGroup(SIGTERM)
            if exited.wait(timeout: .now() + 0.08) == .timedOut {
                signalGroup(SIGKILL)
                _ = exited.wait(timeout: .now() + 0.1)
            }
        }
        if first { try? reader.close() }
    }
}

final class LocalStream {
    private let process = LocalProcess(stream: true)
    private let writeQueue = DispatchQueue(label: "local.wxwindowkit.events")
    private let lock = NSRecursiveLock()
    private var ended = false
    private var latest: Packet?
    private var queued = false
    private(set) var dockerOffline = false
    var onFrame: ((Packet) -> Void)?
    var onClipboard: ((ClipboardPayload) -> Void)?
    var onClose: (() -> Void)?

    private var isEnded: Bool { lock.withLock { ended } }

    func start(readOnly: Bool = false, launcher: URL? = nil) throws {
        guard let url = launcher ?? Bundle.main.resourceURL?.appendingPathComponent("wxlive") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let args = readOnly ? ["stream", "readonly"] : ["stream"]
        try process.start(url, arguments: args)
        DispatchQueue.global(qos: .userInteractive).async { [weak self, process] in
            var anyBytes = false
            while let event = autoreleasepool(invoking: { Packet.readEvent(from: process.reader, receivedBytes: &anyBytes) }) {
                switch event {
                case .frame(let packet):
                    guard self?.enqueue(packet) == true else { break }
                case .clipboard(let payload):
                    guard self?.isEnded == false else { break }
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, !self.isEnded else { return }
                        self.onClipboard?(payload)
                    }
                }
            }
            let offline = !anyBytes && self?.isEnded == false &&
                process.waitForExit(timeout: 0.08) == (69 << 8)
            process.stop()
            DispatchQueue.main.async { [weak self] in self?.closed(dockerOffline: offline) }
        }
    }

    private func enqueue(_ packet: Packet) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return false }
        if packet.image == nil, let prev = latest?.image {
            // Preserve an undrawn new video frame when a zero-byte heartbeat/ACK catches up.
            latest = Packet(image: prev, width: packet.width, height: packet.height,
                            seq: packet.seq, ack: packet.ack, flags: packet.flags | 1)
        } else {
            latest = packet
        }
        if !queued {
            queued = true
            DispatchQueue.main.async { [weak self] in self?.flush() }
        }
        return true
    }

    private func flush() {
        lock.lock()
        defer { lock.unlock() }
        let packet = latest
        latest = nil
        queued = false
        if !ended, let packet = packet { onFrame?(packet) }
    }

    private func closed(dockerOffline: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return }
        self.dockerOffline = dockerOffline
        let callback = onClose
        end()
        callback?()
    }

    func write(_ line: String) {
        guard !lock.withLock({ ended }) else { return }
        writeQueue.async { [weak process] in process?.write(line) }
    }

    func writeBinary(header: String, body: Data) {
        guard !lock.withLock({ ended }) else { return }
        var combined = Data((header + "\n").utf8)
        combined.append(body)
        writeQueue.async { [weak process] in process?.writeData(combined) }
    }

    func end() {
        lock.lock()
        ended = true
        latest = nil
        onFrame = nil
        onClipboard = nil
        onClose = nil
        lock.unlock()
        process.stop()
    }

    deinit { end() }
}
