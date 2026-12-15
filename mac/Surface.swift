import AppKit

enum Mapping {
    static func area(_ box: NSRect) -> NSRect {
        let scale = min(box.width / 1120, box.height / 736)
        let width = 1120*scale, height = 736*scale
        return NSRect(x:box.midX-width/2,y:box.midY-height/2,width:width,height:height)
    }
    static func point(_ pos: NSPoint, _ box:NSRect) -> (Int,Int)? {
        let r = area(box)
        guard pos.x>=r.minX, pos.y>=r.minY, pos.x<r.maxX, pos.y<r.maxY else { return nil }
        return (Int((pos.x-r.minX)*1120/r.width), Int((pos.y-r.minY)*736/r.height))
    }
    static func draft(_ s:String) -> String? {
        guard !s.isEmpty, s.utf8.count<=480,
              s.rangeOfCharacter(from:.controlCharacters.union(.newlines)) == nil else { return nil }
        return "T " + s
    }
}

final class Surface: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var marked = ""
    var markedSelection = NSRange(location:0,length:0)
    var compositionPoint = NSPoint(x:30,y:40)
    var discarding = false
    var focusedByClick = false
    var picked: (([URL])->Void)?
    var warning: ((String)->Void)?
    var event: ((String)->Void)?
    var drawn: ((Packet)->Void)?
    private var hoverTime: TimeInterval = 0
    private var scrollRemainder: CGFloat = 0
    var frameData: Packet? { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = tracking { removeTrackingArea(area) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseMoved,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        tracking = area
        addTrackingArea(area)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed:0.113,green:0.157,blue:0.145,alpha:1).setFill()
        bounds.fill()
        guard let packet = frameData else { return }
        let image = NSImage(cgImage:packet.image,size:NSSize(width:1120,height:736))
        image.draw(in:Mapping.area(bounds),from:.zero,operation:.copy,fraction:1,respectFlipped:true,hints:nil)
        paintComposition()
        drawn?(packet)
    }
    private func forward(_ action:String,_ e:NSEvent,_ amount:Int=0) {
        guard let (x,y) = Mapping.point(convert(e.locationInWindow,from:nil),bounds) else { return }
        event?("\(action) \(x) \(y) \(amount)")
    }
    override func mouseDown(with e:NSEvent) {
        guard e.clickCount==1 else { return }
        guard event != nil, frameData != nil,
              Mapping.point(convert(e.locationInWindow,from:nil),bounds) != nil else { return }
        resetEditing()
        window?.makeFirstResponder(self)
        focusedByClick = true
        compositionPoint = convert(e.locationInWindow,from:nil)
        inputContext?.invalidateCharacterCoordinates()
        forward("L",e)
    }
    override func mouseMoved(with e:NSEvent) {
        if e.timestamp-hoverTime >= 1/30 {
            hoverTime=e.timestamp
            forward("M",e)
        }
    }
    override func scrollWheel(with e:NSEvent) {
        if e.phase == .began { scrollRemainder = 0 }
        scrollRemainder += e.scrollingDeltaY / (e.hasPreciseScrollingDeltas ? 40 : 1)
        let n = min(5,max(-5,Int(scrollRemainder)))
        if n != 0 {
            scrollRemainder -= CGFloat(Int(scrollRemainder))
            forward("W",e,n)
        }
    }
    override func keyDown(with e:NSEvent) {
        guard event != nil, frameData != nil, focusedByClick else { return }
        if hasMarkedText() { interpretKeyEvents([e]); return }
        let flags = e.modifierFlags
        guard !flags.contains(.command), !flags.contains(.control) else { return }
        let shift = flags.contains(.shift)
        if e.keyCode == 36 || e.keyCode == 76 {
            guard !e.isARepeat else { return }
            if shift { sendText("\n") } else { event?("R enter") }
        } else if let key = Input.editing(e.keyCode,shift:shift) {
            event?(key)
        } else if e.keyCode != 48 { interpretKeyEvents([e]) }
    }
    override func doCommand(by selector:Selector) {
        // AppKit commands from an input method (especially Return) do not
        // trigger a second action after committing a candidate.
    }
    override func performKeyEquivalent(with e:NSEvent) -> Bool {
        guard window?.firstResponder === self, event != nil, frameData != nil,
              e.modifierFlags.intersection([.command,.shift,.option,.control]) == .command else {
            return super.performKeyEquivalent(with:e)
        }
        if !focusedByClick || hasMarkedText() { return false }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "v": pasteMac()
        case "a": event?("K select")
        case "z": event?("K undo")
        case "u": picked?([])
        default: return super.performKeyEquivalent(with:e)
        }
        return true
    }
    override func draggingEntered(_ sender:NSDraggingInfo) -> NSDragOperation {
        guard event != nil, frameData != nil, sender.draggingSourceOperationMask.contains(.copy),
              !acceptFiles(sender.draggingPasteboard).isEmpty else { return [] }
        return .copy
    }
    override func performDragOperation(_ sender:NSDraggingInfo) -> Bool {
        let files = acceptFiles(sender.draggingPasteboard)
        guard event != nil, frameData != nil, !files.isEmpty else { return false }
        window?.makeFirstResponder(self)
        picked?(files)
        return true
    }
}
