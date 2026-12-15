import AppKit

enum Input {
    static func line(_ text: String, files: Bool = false) -> String? {
        let s = files ? text : text.replacingOccurrences(of:"\r\n",with:"\n")
            .replacingOccurrences(of:"\r",with:"\n")
        guard !s.isEmpty, s.utf8.count <= 32768,
              s.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 ||
                  $0.value == 10 || $0.value == 9 || files && $0.value == 13 }) else { return nil }
        let alphabet = Array("0123456789abcdef".utf8)
        var digits = [UInt8]()
        digits.reserveCapacity(s.utf8.count * 2)
        for b in s.utf8 { digits.append(alphabet[Int(b >> 4)]); digits.append(alphabet[Int(b & 15)]) }
        return (files ? "F " : "U ") + String(decoding:digits,as:UTF8.self)
    }

    static func editing(_ code: UInt16, shift: Bool) -> String? {
        let keys: [UInt16:String] = [51:"back",117:"delete",53:"escape",123:"left",124:"right",
                                      125:"down",126:"up",115:"home",119:"end"]
        guard var name = keys[code] else { return nil }
        if shift && (123...126).contains(code) { name = "shift" + name.capitalized }
        return "K " + name
    }
}

extension Surface: NSTextInputClient {
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location:NSNotFound,length:0) : NSRange(location:0,length:marked.utf16.count)
    }
    func selectedRange() -> NSRange { markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range:NSRange,actualRange:NSRangePointer?) -> NSAttributedString? {
        guard !marked.isEmpty, let part = Range(range, in:marked) else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string:String(marked[part]))
    }
    func characterIndex(for point:NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range:NSRange,actualRange:NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let r = NSRect(origin:compositionPoint,size:NSSize(width:2,height:20))
        return window?.convertToScreen(convert(r,to:nil)) ?? .zero
    }
    private func plain(_ value: Any) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String ?? "")
    }
    func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard event != nil else { return }
        marked = plain(value)
        markedSelection = selectedRange
        needsDisplay = true
    }
    func unmarkText() {
        marked = ""
        markedSelection = NSRange(location:0,length:0)
        needsDisplay = true
    }
    func insertText(_ value: Any, replacementRange: NSRange) {
        unmarkText()
        guard event != nil, !discarding else { return }
        sendText(plain(value))
    }
    func sendText(_ text: String) {
        guard let line = Input.line(text) else { warning?("文本为空、含控制字符或超过 32 KB"); return }
        event?(line)
    }
    func resetEditing() {
        discarding = true
        if hasMarkedText() { inputContext?.discardMarkedText() }
        unmarkText()
        discarding = false
        focusedByClick = false
    }
    func paintComposition() {
        guard !marked.isEmpty else { return }
        let text = NSAttributedString(string:marked,attributes:[
            .font:NSFont.systemFont(ofSize:15),.foregroundColor:NSColor.labelColor,
            .underlineStyle:NSUnderlineStyle.single.rawValue])
        let size = text.size()
        let width = min(size.width+18,bounds.width-10)
        let r = NSRect(x:max(4,min(compositionPoint.x,bounds.width-width-5)),
                       y:max(4,min(compositionPoint.y-30,bounds.height-32)),width:width,height:27)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect:r,xRadius:6,yRadius:6).fill()
        text.draw(in:r.insetBy(dx:8,dy:4))
    }
    func acceptFiles(_ pasteboard:NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
    }
    func pasteMac() {
        let board = NSPasteboard.general
        if board.types?.contains(.fileURL) == true {
            let urls = acceptFiles(board)
            if !urls.isEmpty { picked?(urls) } else { warning?("不能读取所选文件") }
        } else if let s = board.string(forType:.string) { sendText(s) }
        else { warning?("请复制文字或访达中的文件") }
    }
}

enum Upload {
    struct Receipt: Decodable {
        let uris: [String]
        func command(count:Int) -> String? {
            guard count > 0, uris.count == count,
                  uris.allSatisfy({ $0.hasPrefix("file:///home/wechat/Downloads/WeChatLive/") &&
                      !$0.contains("\n") && !$0.contains("\r") }) else { return nil }
            return Input.line(uris.joined(separator:"\r\n")+"\r\n",files:true)
        }
    }
    static func stage(_ urls:[URL]) throws -> String {
        guard (1...9).contains(urls.count), urls.allSatisfy({ $0.isFileURL }) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let process = Process(), write = Pipe(), read = Pipe()
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        process.executableURL = resources.appendingPathComponent("wxlive")
        process.arguments = ["stage"]
        process.standardInput = write
        process.standardOutput = read
        process.standardError = FileHandle.nullDevice
        let data = try JSONEncoder().encode(urls.map { $0.path })
        try process.run()
        do {
            try write.fileHandleForWriting.write(contentsOf:data)
            try write.fileHandleForWriting.close()
        } catch {
            try? write.fileHandleForWriting.close()
            throw error
        }
        let bytes = try read.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let command = try JSONDecoder().decode(Receipt.self,from:bytes).command(count:urls.count) else {
            throw CocoaError(.fileReadUnknown)
        }
        return command
    }
}
