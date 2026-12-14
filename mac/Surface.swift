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
        drawn?(packet)
    }
    private func forward(_ action:String,_ e:NSEvent,_ amount:Int=0) {
        guard let (x,y) = Mapping.point(convert(e.locationInWindow,from:nil),bounds) else { return }
        event?("\(action) \(x) \(y) \(amount)")
    }
    override func mouseDown(with e:NSEvent) {
        guard e.clickCount==1 else { return }
        window?.makeFirstResponder(self)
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
    // No key events (including Return) are ever relayed.
    override func keyDown(with e:NSEvent) {}
}
