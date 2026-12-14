import Foundation
import ImageIO

struct Packet {
    let image: CGImage
    let seq, ack, flags: UInt32
    var moved: Bool { flags & 2 != 0 }
    var supportsHome: Bool { flags & 4 != 0 }
    var mainActivated: Bool { flags & 8 != 0 }
    var mainUnavailable: Bool { flags & 16 != 0 }
    var changed: Bool { flags & 1 != 0 }

    static func read(from file: FileHandle) -> Packet? {
        func receive(_ length: Int) -> Data? {
            var result = Data()
            while result.count < length {
                guard let part = try? file.read(upToCount: length-result.count), !part.isEmpty else { return nil }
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

final class LocalStream {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let writeQueue = DispatchQueue(label:"local.wxwindowkit.events")
    private let lock = NSLock()
    private var latest: Packet?
    private var queued = false
    var onFrame: ((Packet) -> Void)?
    var onClose: (() -> Void)?

    func start(interactive: Bool) throws {
        process.executableURL = URL(fileURLWithPath:"/usr/local/bin/docker")
        // An in-place upgrade leaves the original 4.0 executable intact.
        let selectBridge = """
        if [ -x /usr/local/bin/wxpipe-4.1 ]; then exec /usr/local/bin/wxpipe-4.1 "$@"; fi
        exec /usr/local/bin/wxpipe "$@"
        """
        process.arguments = ["--context","desktop-linux","exec","-i","wxwindowkit-live-4",
                             "/bin/sh","-ec",selectBridge,"wxpipe"] + (interactive ? ["--interactive"] : [])
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global(qos:.userInteractive).async { [self] in
            while let packet = autoreleasepool(invoking: { Packet.read(from: output.fileHandleForReading) }) {
                lock.lock()
                latest = packet
                let schedule = !queued
                queued = true
                lock.unlock()
                if schedule { DispatchQueue.main.async { self.flush() } }
            }
            DispatchQueue.main.async { self.onClose?() }
        }
    }
    private func flush() {
        lock.lock()
        let packet = latest
        latest = nil
        queued = false
        lock.unlock()
        if let packet = packet { onFrame?(packet) }
    }
    func write(_ line: String) {
        let data = Data((line + "\n").utf8)
        writeQueue.async { [input] in try? input.fileHandleForWriting.write(contentsOf: data) }
    }
    func end() {
        onFrame = nil
        onClose = nil
        writeQueue.async { [input] in
            try? input.fileHandleForWriting.write(contentsOf:Data("0 Q\n".utf8))
            try? input.fileHandleForWriting.close()
        }
    }
}
