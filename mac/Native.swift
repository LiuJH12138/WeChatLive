import AppKit

enum Input {
    static let maxTextBytes = 131_072
    static let maxImageBytes = 8 * 1024 * 1024

    static func line(_ text: String, files: Bool = false) -> String? {
        let s = files ? text : text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !s.isEmpty, s.utf8.count <= maxTextBytes,
              s.unicodeScalars.allSatisfy({
                  $0.value >= 32 && $0.value != 127 ||
                  $0.value == 10 || $0.value == 9 || (files && $0.value == 13)
              }) else { return nil }
        let alphabet = Array("0123456789abcdef".utf8)
        var digits = [UInt8]()
        digits.reserveCapacity(s.utf8.count * 2)
        for b in s.utf8 {
            digits.append(alphabet[Int(b >> 4)])
            digits.append(alphabet[Int(b & 15)])
        }
        return (files ? "F " : "U ") + String(decoding: digits, as: UTF8.self)
    }

    static func editing(_ code: UInt16, flags: NSEvent.ModifierFlags) -> String? {
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        let command = flags.contains(.command)
        let control = flags.contains(.control)
        if control { return nil }

        if command {
            switch code {
            case 123: return shift ? "K shiftHome" : "K home"
            case 124: return shift ? "K shiftEnd" : "K end"
            case 51:  return shift ? nil : "K lineBack"
            default:  return nil
            }
        }
        if option {
            switch code {
            case 123: return shift ? "K shiftWordLeft" : "K wordLeft"
            case 124: return shift ? "K shiftWordRight" : "K wordRight"
            case 51:  return "K wordBack"
            case 117: return "K wordDelete"
            default:  return nil
            }
        }
        switch code {
        case 51:  return "K back"
        case 117: return "K delete"
        case 53:  return "K escape"
        case 48:  return shift ? "K shiftTab" : "K tab"
        case 123: return shift ? "K shiftLeft" : "K left"
        case 124: return shift ? "K shiftRight" : "K right"
        case 125: return shift ? "K shiftDown" : "K down"
        case 126: return shift ? "K shiftUp" : "K up"
        case 115: return shift ? "K shiftHome" : "K home"
        case 119: return shift ? "K shiftEnd" : "K end"
        case 116: return shift ? "K shiftPageUp" : "K pageUp"
        case 121: return shift ? "K shiftPageDown" : "K pageDown"
        default:  return nil
        }
    }

    // Legacy 2-arg convenience for compatibility
    static func editing(_ code: UInt16, shift: Bool) -> String? {
        editing(code, flags: shift ? .shift : [])
    }

    static func pngData(from pasteboard: NSPasteboard) -> Data? {
        if let raw = pasteboard.data(forType: .png),
           raw.count >= 8, raw.count <= maxImageBytes {
            return raw
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           png.count >= 8, png.count <= maxImageBytes {
            return png
        }
        return nil
    }
}

extension Surface: NSTextInputClient {
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count)
    }
    func selectedRange() -> NSRange { markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard !marked.isEmpty, let part = Range(range, in: marked) else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: String(marked[part]))
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let r = NSRect(origin: compositionPoint, size: NSSize(width: 2, height: 22))
        return window?.convertToScreen(convert(r, to: nil)) ?? .zero
    }
    private func plain(_ value: Any) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String ?? "")
    }
    func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard event != nil, !readOnly else { return }
        marked = plain(value)
        markedSelection = selectedRange
        invalidateOverlay()
    }
    func unmarkText() {
        marked = ""
        markedSelection = NSRange(location: 0, length: 0)
        invalidateOverlay()
    }
    func insertText(_ value: Any, replacementRange: NSRange) {
        unmarkText()
        guard event != nil, !readOnly, !discarding else { return }
        sendText(plain(value))
    }
    func sendText(_ text: String) {
        guard let line = Input.line(text) else {
            warning?("文本为空、含不支持的控制字符或超过 128 KB")
            return
        }
        event?(line)
    }
    func resetEditing() {
        discarding = true
        if hasMarkedText() { inputContext?.discardMarkedText() }
        unmarkText()
        discarding = false
    }
    func paintComposition() {
        guard !marked.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: NSColor.controlAccentColor
        ]
        let text = NSMutableAttributedString(string: marked, attributes: attrs)
        if markedSelection.length > 0,
           markedSelection.location + markedSelection.length <= text.length {
            text.addAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.22),
                              range: markedSelection)
        }
        let size = text.size()
        let width = min(size.width + 20, max(40, bounds.width - 16))
        let height: CGFloat = 30
        let x = max(8, min(compositionPoint.x, bounds.width - width - 8))
        let y = max(8, min(compositionPoint.y - height - 6, bounds.height - height - 8))
        let r = NSRect(x: x, y: y, width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 8
        shadow.set()
        NSColor.controlBackgroundColor.withAlphaComponent(0.96).setFill()
        let pill = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
        pill.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.separatorColor.setStroke()
        pill.lineWidth = 1
        pill.stroke()
        text.draw(in: r.insetBy(dx: 10, dy: 5))
    }
    func acceptFiles(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    func pasteMac() {
        let board = NSPasteboard.general
        if board.types?.contains(.fileURL) == true {
            let urls = acceptFiles(board)
            if !urls.isEmpty {
                picked?(urls)
                return
            }
        }
        if let png = Input.pngData(from: board) {
            imagePaste?(png)
            return
        }
        if let s = board.string(forType: .string) {
            sendText(s)
            return
        }
        warning?("剪贴板中没有可粘贴的文字、截图或文件")
    }
}

enum Upload {
    struct StageError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Receipt: Decodable {
        let uris: [String]?
        let error: String?

        func command(count: Int) -> String? {
            guard let uris = uris, count > 0, uris.count == count,
                  uris.allSatisfy({
                      $0.hasPrefix("file:///home/wechat/Downloads/WeChatLive/") &&
                      !$0.contains("\n") && !$0.contains("\r")
                  }) else { return nil }
            return Input.line(uris.joined(separator: "\r\n") + "\r\n", files: true)
        }
    }

    static func stage(_ urls: [URL], launcher: URL? = nil, timeout: TimeInterval = 310) throws -> String {
        guard (1...9).contains(urls.count), urls.allSatisfy({ $0.isFileURL }) else {
            throw StageError(message: "每次可选 1–9 个本机普通文件")
        }
        guard let url = launcher ?? Bundle.main.resourceURL?.appendingPathComponent("wxlive") else {
            throw StageError(message: "未找到内置上传组件，请重新运行 ./build.sh")
        }
        let process = LocalProcess(stream: true)
        let data = try JSONEncoder().encode(urls.map { $0.path })
        try process.start(url, arguments: ["stage"])
        let stateLock = NSLock()
        var timedOut = false
        let watchdog = DispatchWorkItem {
            stateLock.lock(); timedOut = true; stateLock.unlock()
            process.stop()
        }
        if timeout > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        }
        defer {
            watchdog.cancel()
            process.stop()
        }
        process.writeData(data)
        process.closeInput()
        let bytes = (try? process.reader.readToEnd()) ?? Data()
        let status = process.waitForExit(timeout: 2)
        watchdog.cancel()
        if stateLock.withLock({ timedOut }) {
            throw StageError(message: "文件传输超时（超过 5 分钟）")
        }
        let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes)
        if let err = receipt?.error, !err.isEmpty {
            throw StageError(message: err)
        }
        guard status == 0, let command = receipt?.command(count: urls.count) else {
            throw StageError(message: "上传失败，请检查文件路径、大小、权限或微信容器状态")
        }
        return command
    }
}
