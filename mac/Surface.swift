import AppKit
import QuartzCore

enum Mapping {
    static func area(_ box: NSRect, source: NSSize = NSSize(width: 1120, height: 736)) -> NSRect {
        guard source.width > 0, source.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let scale = min(box.width / source.width, box.height / source.height)
        let width = source.width * scale, height = source.height * scale
        return NSRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }

    static func point(_ pos: NSPoint, _ box: NSRect, source: NSSize = NSSize(width: 1120, height: 736)) -> (Int, Int)? {
        let r = area(box, source: source)
        guard r.width > 0, r.height > 0,
              pos.x >= r.minX, pos.y >= r.minY, pos.x < r.maxX, pos.y < r.maxY else { return nil }
        let x = min(Int(source.width) - 1, max(0, Int((pos.x - r.minX) * source.width / r.width)))
        let y = min(Int(source.height) - 1, max(0, Int((pos.y - r.minY) * source.height / r.height)))
        return (x, y)
    }

    static func clampedPoint(_ pos: NSPoint, _ box: NSRect, source: NSSize = NSSize(width: 1120, height: 736)) -> (Int, Int)? {
        let r = area(box, source: source)
        guard r.width > 0, r.height > 0 else { return nil }
        let cx = min(r.maxX - 0.001, max(r.minX, pos.x))
        let cy = min(r.maxY - 0.001, max(r.minY, pos.y))
        let x = min(Int(source.width) - 1, max(0, Int((cx - r.minX) * source.width / r.width)))
        let y = min(Int(source.height) - 1, max(0, Int((cy - r.minY) * source.height / r.height)))
        return (x, y)
    }
}

private final class SurfaceOverlay: NSView {
    override var isFlipped: Bool { true }
    weak var owner: Surface?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        owner?.drawOverlay()
    }
}

final class Surface: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var marked = ""
    var markedSelection = NSRange(location: 0, length: 0)
    var compositionPoint = NSPoint(x: 80, y: 80)
    var discarding = false
    var readOnly = false {
        didSet {
            if readOnly {
                releaseHeldButtons()
                resetEditing()
            }
        }
    }
    var dragHighlight = false { didSet { overlay.needsDisplay = true } }

    var picked: (([URL]) -> Void)?
    var imagePaste: ((Data) -> Void)?
    var warning: ((String) -> Void)?
    var event: ((String) -> Void)?
    var drawn: ((Packet) -> Void)?

    private(set) var sourceSize = NSSize(width: 1120, height: 736)
    private(set) var currentImage: CGImage?
    private var hoverTime: TimeInterval = 0
    private var dragTime: TimeInterval = 0
    private var scrollRemY: CGFloat = 0
    private var scrollRemX: CGFloat = 0
    private var heldButtons = Set<Int>()
    private var tracking: NSTrackingArea?

    private let imageLayer = CALayer()
    private let overlay = SurfaceOverlay()

    var frameData: Packet? {
        didSet {
            guard let packet = frameData else {
                currentImage = nil
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                imageLayer.contents = nil
                CATransaction.commit()
                return
            }
            let newSize = NSSize(width: packet.width, height: packet.height)
            let resized = newSize != sourceSize
            sourceSize = newSize
            if let img = packet.image {
                currentImage = img
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                imageLayer.contents = img
                if resized { layoutImageLayer() }
                CATransaction.commit()
            } else if resized {
                layoutImageLayer()
            }
            drawn?(packet)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        layer?.addSublayer(imageLayer)

        overlay.owner = self
        overlay.autoresizingMask = [.width, .height]
        overlay.frame = bounds
        addSubview(overlay)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        overlay.frame = bounds
        layoutImageLayer()
    }

    private func layoutImageLayer() {
        let r = Mapping.area(bounds, source: sourceSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = r
        CATransaction.commit()
    }

    func invalidateOverlay() {
        overlay.needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = tracking { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    private var canInteract: Bool {
        event != nil && frameData != nil && !readOnly
    }

    private func notifyReadOnlyIfNeeded() {
        if readOnly && frameData != nil {
            warning?("当前为只读模式，点击顶部「只读」可随时恢复操作")
        }
    }

    func releaseHeldButtons() {
        guard !heldButtons.isEmpty else { return }
        let buttons = heldButtons.sorted()
        heldButtons.removeAll()
        for btn in buttons {
            event?("MU -1 -1 \(btn)")
        }
    }

    private func handleButtonDown(_ e: NSEvent, button: Int) {
        guard frameData != nil else { return }
        if readOnly { notifyReadOnlyIfNeeded(); return }
        guard event != nil else { return }
        let pt = convert(e.locationInWindow, from: nil)
        guard let (x, y) = Mapping.point(pt, bounds, source: sourceSize) else { return }
        resetEditing()
        window?.makeFirstResponder(self)
        compositionPoint = pt
        inputContext?.invalidateCharacterCoordinates()
        heldButtons.insert(button)
        event?("MD \(x) \(y) \(button)")
    }

    private func handleButtonDragged(_ e: NSEvent, button: Int) {
        guard canInteract, heldButtons.contains(button) else { return }
        if e.timestamp - dragTime < 1.0 / 60.0 { return }
        dragTime = e.timestamp
        let pt = convert(e.locationInWindow, from: nil)
        guard let (x, y) = Mapping.clampedPoint(pt, bounds, source: sourceSize) else { return }
        event?("M \(x) \(y) 0")
    }

    private func handleButtonUp(_ e: NSEvent, button: Int) {
        guard heldButtons.remove(button) != nil else { return }
        let pt = convert(e.locationInWindow, from: nil)
        if let (x, y) = Mapping.clampedPoint(pt, bounds, source: sourceSize) {
            event?("MU \(x) \(y) \(button)")
        } else {
            event?("MU -1 -1 \(button)")
        }
    }

    override func mouseDown(with e: NSEvent) { handleButtonDown(e, button: 1) }
    override func mouseDragged(with e: NSEvent) { handleButtonDragged(e, button: 1) }
    override func mouseUp(with e: NSEvent) { handleButtonUp(e, button: 1) }

    override func rightMouseDown(with e: NSEvent) { handleButtonDown(e, button: 3) }
    override func rightMouseDragged(with e: NSEvent) { handleButtonDragged(e, button: 3) }
    override func rightMouseUp(with e: NSEvent) { handleButtonUp(e, button: 3) }

    override func otherMouseDown(with e: NSEvent) {
        if e.buttonNumber == 2 { handleButtonDown(e, button: 2) }
    }
    override func otherMouseDragged(with e: NSEvent) {
        if e.buttonNumber == 2 { handleButtonDragged(e, button: 2) }
    }
    override func otherMouseUp(with e: NSEvent) {
        if e.buttonNumber == 2 { handleButtonUp(e, button: 2) }
    }

    override func mouseMoved(with e: NSEvent) {
        guard canInteract else { return }
        if e.timestamp - hoverTime < 1.0 / 60.0 { return }
        hoverTime = e.timestamp
        let pt = convert(e.locationInWindow, from: nil)
        guard let (x, y) = Mapping.point(pt, bounds, source: sourceSize) else { return }
        event?("M \(x) \(y) 0")
    }

    override func scrollWheel(with e: NSEvent) {
        guard canInteract else { return }
        let pt = convert(e.locationInWindow, from: nil)
        guard let (x, y) = Mapping.point(pt, bounds, source: sourceSize) else { return }
        if e.phase == .began {
            scrollRemY = 0
            scrollRemX = 0
        }
        let divisor: CGFloat = e.hasPreciseScrollingDeltas ? 24 : 1
        scrollRemY += e.scrollingDeltaY / divisor
        scrollRemX += e.scrollingDeltaX / divisor
        let dy = min(12, max(-12, Int(scrollRemY)))
        let dx = min(12, max(-12, Int(scrollRemX)))
        if dy != 0 { scrollRemY -= CGFloat(Int(scrollRemY)) }
        if dx != 0 { scrollRemX -= CGFloat(Int(scrollRemX)) }
        if dx != 0 || dy != 0 {
            event?("W \(x) \(y) \(dx) \(dy)")
        }
    }

    override func keyDown(with e: NSEvent) {
        guard frameData != nil else { return }
        if readOnly { notifyReadOnlyIfNeeded(); return }
        guard event != nil else { return }
        if hasMarkedText() {
            interpretKeyEvents([e])
            return
        }
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if e.keyCode == 36 || e.keyCode == 76 {
            if !flags.isDisjoint(with: [.shift, .option, .control]) {
                sendText("\n")
            } else if !e.isARepeat && !flags.contains(.command) {
                event?("K return")
            }
            return
        }
        if let key = Input.editing(e.keyCode, flags: flags) {
            event?(key)
            return
        }
        if flags.contains(.command) || flags.contains(.control) { return }
        interpretKeyEvents([e])
    }

    override func doCommand(by selector: Selector) {
        // Prevent AppKit IME commit callbacks from firing a duplicate Return.
    }

    // Standard responder actions wired to the native macOS Edit menu.
    @objc func copy(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        event?("C copy")
    }
    @objc func cut(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        event?("C cut")
    }
    @objc func paste(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        pasteMac()
    }
    @objc override func selectAll(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        event?("K select")
    }
    @objc func undo(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        event?("K undo")
    }
    @objc func redo(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        event?("K redo")
    }
    @objc func triggerWeChatFind(_ sender: Any?) {
        guard canInteract, !hasMarkedText() else { return }
        event?("K find")
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, canInteract, !hasMarkedText() else {
            return super.performKeyEquivalent(with: e)
        }
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if let key = Input.editing(e.keyCode, flags: mods) {
            event?(key)
            return true
        }
        if mods == .command {
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "c": event?("C copy"); return true
            case "x": event?("C cut"); return true
            case "v": pasteMac(); return true
            case "a": event?("K select"); return true
            case "z": event?("K undo"); return true
            case "f": event?("K find"); return true
            default: break
            }
        } else if mods == [.command, .shift] {
            if e.charactersIgnoringModifiers?.lowercased() == "z" {
                event?("K redo")
                return true
            }
        }
        return super.performKeyEquivalent(with: e)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canInteract, sender.draggingSourceOperationMask.contains(.copy),
              !acceptFiles(sender.draggingPasteboard).isEmpty else { return [] }
        dragHighlight = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dragHighlight = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dragHighlight = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragHighlight = false
        let files = acceptFiles(sender.draggingPasteboard)
        guard canInteract, !files.isEmpty else { return false }
        window?.makeFirstResponder(self)
        picked?(files)
        return true
    }

    func drawOverlay() {
        paintComposition()
        if dragHighlight {
            let r = Mapping.area(bounds, source: sourceSize).insetBy(dx: 6, dy: 6)
            if r.width > 40 && r.height > 40 {
                NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
                let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
                path.fill()
                NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 2.5
                path.stroke()

                let tip = NSAttributedString(
                    string: "松开即可添加到当前微信会话",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                        .foregroundColor: NSColor.white
                    ]
                )
                let sz = tip.size()
                let pill = NSRect(x: r.midX - (sz.width + 32) / 2, y: r.midY - (sz.height + 16) / 2,
                                  width: sz.width + 32, height: sz.height + 16)
                NSColor.black.withAlphaComponent(0.72).setFill()
                NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
                tip.draw(at: NSPoint(x: pill.minX + 16, y: pill.minY + 8))
            }
        }
    }
}
