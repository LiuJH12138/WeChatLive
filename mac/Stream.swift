import Foundation
import ImageIO
import Darwin

struct Packet {
    let image: CGImage
    let seq, ack, flags: UInt32
    var moved: Bool { flags & 2 != 0 }
    var supportsHome: Bool { flags & 4 != 0 }
    var mainActivated: Bool { flags & 8 != 0 }
    var mainUnavailable: Bool { flags & 16 != 0 }
    var changed: Bool { flags & 1 != 0 }

    static func read(from file: FileHandle) -> Packet? {
        var bytes = false
        return read(from:file, receivedBytes:&bytes)
    }

    static func read(from file: FileHandle, receivedBytes: inout Bool) -> Packet? {
        func receive(_ length: Int) -> Data? {
            var result = Data()
            while result.count < length {
                guard let part = try? file.read(upToCount: length-result.count), !part.isEmpty else { return nil }
                receivedBytes = true
                result.append(part)
            }
            return result
        }
        guard let header = receive(20) else { return nil }
        let words = header.withUnsafeBytes { bytes in
            (0..<5).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0*4, as: UInt32.self)) }
        }
        guard words[0] == 0x34584c57, (1...4_000_000).contains(words[1]),
              let jpeg = receive(Int(words[1])),
              let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString:Any],
              props[kCGImagePropertyPixelWidth] as? Int == 1120,
              props[kCGImagePropertyPixelHeight] as? Int == 736,
              let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
        else { return nil }
        return Packet(image:image, seq:words[2], ack:words[3], flags:words[4])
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
    private var partialLine = false
    private var status: Int32?

    init(stream: Bool = false) { input = stream ? Pipe() : nil }

    func start(_ url: URL, arguments: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, pid == 0, status == nil else { throw CocoaError(.userCancelled) }
        func check(_ error: Int32) throws {
            if error != 0 { throw NSError(domain:NSPOSIXErrorDomain, code:Int(error)) }
        }
        var attr: posix_spawnattr_t?
        var io: posix_spawn_file_actions_t?
        try check(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        try check(posix_spawn_file_actions_init(&io))
        defer { posix_spawn_file_actions_destroy(&io) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attr, Int16(flags)))
        // A file request may be launched from a worker with signals blocked.
        var mask = sigset_t()
        try check(posix_spawnattr_setsigmask(&attr, &mask))
        try check(posix_spawnattr_setpgroup(&attr, 0))
        if let input = input {
            let fd = input.fileHandleForWriting.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
                throw NSError(domain:NSPOSIXErrorDomain, code:Int(errno))
            }
            try check(posix_spawn_file_actions_adddup2(&io, input.fileHandleForReading.fileDescriptor, STDIN_FILENO))
        } else {
            try check(posix_spawn_file_actions_addopen(&io, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        }
        try check(posix_spawn_file_actions_adddup2(&io, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_addopen(&io, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        var argv = ([url.path] + arguments).map { (arg:String) in strdup(arg) }
        defer { for arg in argv { free(arg) } }
        guard !argv.contains(where: { $0 == nil }) else { throw CocoaError(.fileReadUnknown) }
        argv.append(nil)
        var child: pid_t = 0
        try check(posix_spawn(&child, url.path, &io, &attr, &argv, environ))
        pid = child
        try? input?.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        exited.enter()
        DispatchQueue.global(qos:.userInitiated).async { [self, child] in
            var info = siginfo_t(), result: Int32
            repeat { result = waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) }
            while result == -1 && errno == EINTR
            lock.lock()
            // No signal, including a delayed escalation, may outlive waitpid.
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
        guard exited.wait(timeout:.now() + timeout) == .success else { return nil }
        return lock.withLock { stopped ? nil : status }
    }

    // Only the event queue writes ordinary lines. Never hold the lock while
    // waiting for space, or append a quit command to a half-written input.
    func write(_ line: String) {
        guard let input = input, lock.withLock({ !stopped && pid > 1 }) else { return }
        Data((line + "\n").utf8).withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                lock.lock()
                guard !stopped, pid > 1 else { lock.unlock(); return }
                let n = Darwin.write(input.fileHandleForWriting.fileDescriptor, base + offset, bytes.count-offset)
                let error = errno
                if n > 0 {
                    offset += n
                    partialLine = offset < bytes.count
                }
                lock.unlock()
                if n < 0 && error == EAGAIN { usleep(5_000) }
                else if n == 0 || (n < 0 && error != EINTR) { stop(); return }
            }
        }
    }

    private func signalGroup(_ signal: Int32) {
        lock.withLock { if pid > 1 { kill(-pid, signal) } }
    }

    func stop() {
        lock.lock()
        let first = !stopped
        stopped = true
        if first, let input = input {
            if pid > 1 && !partialLine {
                _ = Darwin.write(input.fileHandleForWriting.fileDescriptor, "0 Q\n", 4)
            }
            try? input.fileHandleForWriting.close()
        }
        if first, input == nil, pid > 1 { kill(-pid, SIGINT) } // let the exporter unwind its temporary file
        lock.unlock()

        // Also finish during applicationWillTerminate, when async work may never run.
        if exited.wait(timeout:.now()+0.08) == .timedOut {
            signalGroup(SIGTERM)
            if exited.wait(timeout:.now()+0.08) == .timedOut {
                signalGroup(SIGKILL)
                _ = exited.wait(timeout:.now()+0.1)
            }
        }
        if first { try? reader.close() }
    }
}

final class LocalStream {
    private let process = LocalProcess(stream:true)
    private let writeQueue = DispatchQueue(label:"local.wxwindowkit.events")
    private let lock = NSRecursiveLock()
    private var ended = false
    private var latest: Packet?
    private var queued = false
    private(set) var dockerOffline = false
    var onFrame: ((Packet) -> Void)?
    var onClose: (() -> Void)?

    private var isEnded: Bool { lock.withLock { ended } }

    func start(interactive: Bool, personal: Bool = false, launcher: URL? = nil) throws {
        // Revalidate the local context and pin the inspected container ID
        // on each connection, including opening the .app directly and resume.
        guard let url = launcher ?? Bundle.main.resourceURL?.appendingPathComponent("wxlive") else {
            throw CocoaError(.fileNoSuchFile)
        }
        try process.start(url, arguments:["stream", interactive ? (personal ? "personal" : "interactive") : "view"])
        DispatchQueue.global(qos:.userInteractive).async { [weak self, process] in
            var anyBytes = false
            while let packet = autoreleasepool(invoking: { Packet.read(from:process.reader, receivedBytes:&anyBytes) }) {
                guard self?.enqueue(packet) == true else { break }
            }
            // Only an empty stream can be a preflight failure. waitpid
            // encodes the launcher's normal exit code in the high byte.
            let offline = !anyBytes && self?.isEnded == false &&
                process.waitForExit(timeout:0.08) == (69 << 8)
            process.stop()
            DispatchQueue.main.async { [weak self] in self?.closed(dockerOffline:offline) }
        }
    }
    private func enqueue(_ packet: Packet) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return false }
        latest = packet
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
    func end() {
        lock.lock()
        ended = true
        latest = nil
        onFrame = nil
        onClose = nil
        lock.unlock()
        process.stop()
    }
    deinit { end() }
}
