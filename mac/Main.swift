import AppKit

@main
final class Viewer: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var readOnly = CommandLine.arguments.contains("--readonly") || CommandLine.arguments.contains("--view")
    private var fitted = false
    private var autoFitDone = false
    private var autoPaused = false
    private var userPaused = false
    private var reconnectAttempts = 0
    private var reconnectWork: DispatchWorkItem?

    private var copying = false
    private var uploadID: UInt32?
    private var uploadAt: TimeInterval = 0
    private var uploadCount = 0
    private var imagePasteID: UInt32?
    private var imagePasteAt: TimeInterval = 0
    private var lastInput: UInt32 = 0
    private var returning: (id: UInt32, start: TimeInterval)?
    private var fitRequestID: UInt32?
    private var toastHideWork: DispatchWorkItem?

    private let surface = Surface()
    private let dot = NSView()
    private let statusLabel = NSTextField(labelWithString: "正在连接…")
    private let uploadBtn = NSButton()
    private let exportBtn = NSButton()
    private let fitBtn = NSButton()
    private let homeBtn = NSButton()
    private let lockBtn = NSButton()
    private let pauseBtn = NSButton()
    private let toastBox = NSView()
    private let toastLabel = NSTextField(labelWithString: "")

    private var filePanel: FilePanel?
    private var window: NSWindow!
    private var stream: LocalStream?
    private var timer: Timer?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var lastRead: TimeInterval = 0, lastTick: TimeInterval = 0
    private var seq: UInt32 = 0, id: UInt32 = 0
    private var ping: (id: UInt32, start: TimeInterval)?
    private var rtt: [Double] = []
    private var changes = 0
    private var trial: (start: TimeInterval, frames: Int)?
    private var pendingTrial: TimeInterval?

    private static func sameUser(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        return sysctl(&query, 4, &info, &size, nil, 0) == 0 && size == MemoryLayout<kinfo_proc>.size &&
               info.kp_eproc.e_ucred.cr_uid == geteuid()
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        if let id = Bundle.main.bundleIdentifier, id == "local.wxwindowkit.live",
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
               !$0.isTerminated && $0.processIdentifier != NSRunningApplication.current.processIdentifier &&
               sameUser($0.processIdentifier)
           }) {
            if #available(macOS 14.0, *) { app.yieldActivation(to: existing) }
            existing.activate(options: [.activateAllWindows])
            return
        }
        let delegate = Viewer()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()

        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 840)
        let bar: CGFloat = 38
        let scale = min(1, (screen.width - 48) / 1120, (screen.height - 64 - bar) / 736)
        let rect = NSRect(x: 0, y: 0, width: 1120 * scale, height: 736 * scale + bar)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "微信"
        window.delegate = self
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 640, height: 420 + bar)
        window.acceptsMouseMovedEvents = true
        window.setFrameAutosaveName("WeChatLiveMainWindow")

        let view = window.contentView!
        let header = buildHeaderBar()
        let hairline = NSBox()
        hairline.boxType = .separator

        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.image)
        surface.setAccessibilityLabel("Linux 微信独立桌面")
        surface.readOnly = readOnly
        surface.drawn = { [weak self] packet in self?.rendered(packet) }
        surface.event = { [weak self] in self?.sendInput($0) }
        surface.picked = { [weak self] urls in
            if urls.isEmpty { self?.chooseUploadPanel() } else { self?.upload(urls) }
        }
        surface.imagePaste = { [weak self] png in self?.sendImage(png) }
        surface.warning = { [weak self] in self?.showToast($0) }
        surface.registerForDraggedTypes([.fileURL])

        setupToast()

        for v in [header, hairline, surface, toastBox] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.heightAnchor.constraint(equalToConstant: bar),

            hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hairline.topAnchor.constraint(equalTo: header.bottomAnchor),

            surface.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            surface.topAnchor.constraint(equalTo: hairline.bottomAnchor),
            surface.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            toastBox.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            toastBox.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -18),
            toastBox.widthAnchor.constraint(lessThanOrEqualTo: surface.widthAnchor, constant: -48)
        ])

        if !window.setFrameUsingName("WeChatLiveMainWindow") {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(surface)
        NSApp.activate(ignoringOtherApps: true)

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(onSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(onSleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(onSleep), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(onWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(onWake), name: NSWorkspace.didWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(onWake), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        updateControls()
        connect()
    }

    private func styleBarButton(_ button: NSButton, title: String, symbol: String, tooltip: String, action: Selector) {
        button.title = title
        button.bezelStyle = .recessed
        button.controlSize = .small
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        button.toolTip = tooltip
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
    }

    private func buildHeaderBar() -> NSStackView {
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemGray.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8)
        ])

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        styleBarButton(uploadBtn, title: "上传", symbol: "arrow.up.doc",
                       tooltip: "选择文件添加到微信 (⌘U)，也可直接拖入或 ⌘V 粘贴文件/截图", action: #selector(chooseUploadPanel))
        styleBarButton(exportBtn, title: "导出", symbol: "arrow.down.doc",
                       tooltip: "搜索并导出微信已下载附件 (⌘E)", action: #selector(showFiles))
        styleBarButton(fitBtn, title: "铺满", symbol: "arrow.up.left.and.arrow.down.right",
                       tooltip: "让微信主窗口铺满视窗或还原大小 (⌘0)", action: #selector(toggleFit))
        styleBarButton(homeBtn, title: "回到微信", symbol: "macwindow",
                       tooltip: "将微信主窗口置前，保留其他子窗口 (⌘1)", action: #selector(showMain))
        styleBarButton(lockBtn, title: "只读", symbol: "lock.open",
                       tooltip: "切换只读锁定，防止误点或误输入 (⌘L)", action: #selector(toggleReadOnly))
        styleBarButton(pauseBtn, title: "暂停", symbol: "pause.fill",
                       tooltip: "暂停或恢复画面连接 (⌘.)", action: #selector(togglePause))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [dot, statusLabel, spacer, uploadBtn, exportBtn, fitBtn, homeBtn, lockBtn, pauseBtn])
        stack.spacing = 6
        stack.alignment = .centerY
        return stack
    }

    private func setupToast() {
        toastBox.wantsLayer = true
        toastBox.layer?.cornerRadius = 15
        toastBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
        toastBox.alphaValue = 0
        toastBox.isHidden = true

        toastLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.lineBreakMode = .byTruncatingTail
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastBox.addSubview(toastLabel)
        NSLayoutConstraint.activate([
            toastLabel.leadingAnchor.constraint(equalTo: toastBox.leadingAnchor, constant: 14),
            toastLabel.trailingAnchor.constraint(equalTo: toastBox.trailingAnchor, constant: -14),
            toastLabel.topAnchor.constraint(equalTo: toastBox.topAnchor, constant: 6),
            toastLabel.bottomAnchor.constraint(equalTo: toastBox.bottomAnchor, constant: -6)
        ])
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "切换只读模式", action: #selector(toggleReadOnly), keyEquivalent: "l")
        appMenu.addItem(withTitle: "暂停 / 继续画面", action: #selector(togglePause), keyEquivalent: ".")
        appMenu.addItem(withTitle: "重新连接", action: #selector(reconnectNow), keyEquivalent: "r")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏微信实时视窗", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出微信实时视窗", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // Edit Menu (firstResponder chain: works natively in FilePanel/alerts AND forwards in Surface)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "微信内搜索", action: #selector(Surface.triggerWeChatFind(_:)), keyEquivalent: "f")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // WeChat Actions Menu
        let wxItem = NSMenuItem()
        let wxMenu = NSMenu(title: "微信")
        wxMenu.addItem(withTitle: "上传文件…", action: #selector(chooseUploadPanel), keyEquivalent: "u")
        let byPath = wxMenu.addItem(withTitle: "按路径上传…", action: #selector(chooseUploadByPath), keyEquivalent: "U")
        byPath.keyEquivalentModifierMask = [.command, .shift]
        wxMenu.addItem(withTitle: "导出附件…", action: #selector(showFiles), keyEquivalent: "e")
        let openDl = wxMenu.addItem(withTitle: "打开下载目录", action: #selector(openDownloadsDir), keyEquivalent: "D")
        openDl.keyEquivalentModifierMask = [.command, .shift]
        wxMenu.addItem(.separator())
        wxMenu.addItem(withTitle: "回到微信主窗口", action: #selector(showMain), keyEquivalent: "1")
        wxMenu.addItem(withTitle: "铺满 / 还原微信窗口", action: #selector(toggleFit), keyEquivalent: "0")
        let actualSize = wxMenu.addItem(withTitle: "原始像素尺寸 (1:1)", action: #selector(resizeToActualPixels), keyEquivalent: "0")
        actualSize.keyEquivalentModifierMask = [.command, .option]
        wxMenu.addItem(.separator())
        wxMenu.addItem(withTitle: "流畅度测试（仅登录页）", action: #selector(runTest), keyEquivalent: "")
        wxItem.submenu = wxMenu
        mainMenu.addItem(wxItem)

        // Window Menu
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winMenu.addItem(withTitle: "关闭视窗", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        mainMenu.addItem(winItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = winMenu
    }

    private func showToast(_ text: String, duration: TimeInterval = 2.6) {
        toastHideWork?.cancel()
        toastLabel.stringValue = text
        toastBox.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            toastBox.animator().alphaValue = 1
        }
        let hide = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.toastBox.animator().alphaValue = 0
            }, completionHandler: {
                if self.toastBox.alphaValue < 0.05 { self.toastBox.isHidden = true }
            })
        }
        toastHideWork = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: hide)
    }

    private func connect() {
        reconnectWork?.cancel()
        reconnectWork = nil
        if stream != nil { disconnect("正在连接…", userInitiated: false) }
        userPaused = false
        autoPaused = false
        let session = LocalStream()
        stream = session
        statusLabel.stringValue = "正在连接…"
        dot.layer?.backgroundColor = NSColor.systemYellow.cgColor
        lastRead = now; lastTick = now
        changes = 0; seq = 0
        updateControls()

        session.onFrame = { [weak self, weak session] frame in
            guard let self = self, let session = session, session === self.stream else { return }
            self.lastRead = self.now
            self.reconnectAttempts = 0
            self.surface.frameData = frame
            if self.readOnly != frame.readOnly {
                self.readOnly = frame.readOnly
                self.surface.readOnly = frame.readOnly
            }
            if self.uploadID == frame.ack {
                self.uploadID = nil
                self.showToast(frame.inputOK ? "已交给微信 \(self.uploadCount) 个文件，请核对" : "微信未确认接收文件，请核对画面")
            } else if self.imagePasteID == frame.ack {
                self.imagePasteID = nil
                self.showToast(frame.inputOK ? "已粘贴图片到微信" : "未能粘贴图片，请先点击微信输入框")
            } else if frame.ack == self.lastInput && frame.inputFailed {
                self.lastInput = 0
                self.showToast("当前窗口未接收该输入")
            }
            if let request = self.returning, request.id == frame.ack,
               frame.mainActivated || frame.mainUnavailable {
                self.returning = nil
                if frame.mainUnavailable {
                    self.showToast("未能置前微信主窗口，请检查是否有弹窗")
                }
            }
            if let fitID = self.fitRequestID, fitID == frame.ack,
               frame.mainActivated || frame.mainUnavailable {
                self.fitRequestID = nil
                if frame.mainUnavailable { self.fitted = false }
            }
            self.updateControls()
        }

        session.onClipboard = { [weak self] payload in
            guard let self = self else { return }
            let board = NSPasteboard.general
            switch payload {
            case .text(let text):
                guard !text.isEmpty else { return }
                board.clearContents()
                board.setString(text, forType: .string)
                self.showToast("已复制到 Mac 剪贴板", duration: 1.6)
            case .png(let data):
                board.clearContents()
                board.setData(data, forType: .png)
                self.showToast("已复制图片到 Mac 剪贴板", duration: 1.8)
            }
        }

        session.onClose = { [weak self, weak session] in
            guard let self = self, let session = session, session === self.stream else { return }
            if session.dockerOffline {
                self.disconnect("请先启动 Docker Desktop", userInitiated: false)
                return
            }
            if !self.userPaused && !self.autoPaused && self.reconnectAttempts < 3 {
                self.reconnectAttempts += 1
                let delay = Double(self.reconnectAttempts) * 1.2
                self.disconnect("连接中断，\(self.reconnectAttempts)/3 重连中…", userInitiated: false)
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.stream == nil, !self.userPaused, !self.autoPaused else { return }
                    self.connect()
                }
                self.reconnectWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            } else {
                self.disconnect("连接断开，请点「继续」或运行 ./wxlive doctor", userInitiated: false)
            }
        }

        do {
            try session.start(readOnly: readOnly)
        } catch {
            disconnect("未能启动连接组件，请重新运行 ./build.sh", userInitiated: false)
        }
    }

    private func disconnect(_ reason: String, userInitiated: Bool) {
        stream?.end()
        stream = nil
        uploadID = nil
        imagePasteID = nil
        lastInput = 0
        returning = nil
        surface.releaseHeldButtons()
        surface.resetEditing()
        surface.frameData = nil
        trial = nil; pendingTrial = nil; ping = nil
        rtt.removeAll()
        statusLabel.stringValue = reason
        dot.layer?.backgroundColor = userInitiated ? NSColor.systemGray.cgColor : NSColor.systemRed.cgColor
        updateControls()
    }

    @discardableResult
    private func command(_ body: String) -> UInt32 {
        id &+= 1
        if id == 0 { id = 1 }
        stream?.write("\(id) \(body)")
        return id
    }

    private var connected: Bool {
        stream != nil && surface.frameData != nil && now - lastRead < 2.2
    }

    private var ready: Bool {
        connected && !readOnly && returning == nil && pendingTrial == nil && trial == nil && window.attachedSheet == nil
    }

    private func updateControls() {
        let isConn = connected
        let busy = copying || uploadID != nil || imagePasteID != nil || trial != nil || pendingTrial != nil || returning != nil
        uploadBtn.isEnabled = isConn && !readOnly && !busy
        exportBtn.isEnabled = window.attachedSheet == nil
        fitBtn.isEnabled = isConn && !readOnly && !busy
        homeBtn.isEnabled = isConn && !readOnly && !busy
        lockBtn.isEnabled = isConn && !busy
        pauseBtn.title = stream == nil ? "继续" : "暂停"
        pauseBtn.image = NSImage(systemSymbolName: stream == nil ? "play.fill" : "pause.fill",
                                 accessibilityDescription: pauseBtn.title)

        lockBtn.title = readOnly ? "只读中" : "只读"
        lockBtn.image = NSImage(systemSymbolName: readOnly ? "lock.fill" : "lock.open",
                                accessibilityDescription: lockBtn.title)
        lockBtn.contentTintColor = readOnly ? .systemOrange : nil

        fitBtn.title = fitted ? "还原" : "铺满"

        if isConn {
            dot.layer?.backgroundColor = readOnly ? NSColor.systemOrange.cgColor : NSColor.systemGreen.cgColor
            if trial == nil && pendingTrial == nil {
                statusLabel.stringValue = readOnly ? "只读模式" : "已连接"
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        surface.releaseHeldButtons()
    }

    private func sendInput(_ body: String) {
        guard ready, !copying, uploadID == nil, imagePasteID == nil else { return }
        lastInput = command(body)
    }

    private func sendImage(_ png: Data) {
        guard ready, !copying, uploadID == nil, imagePasteID == nil else { return }
        guard (8...Input.maxImageBytes).contains(png.count) else {
            showToast("图片超过 8 MB，建议以文件方式上传")
            return
        }
        id &+= 1
        if id == 0 { id = 1 }
        imagePasteID = id
        imagePasteAt = now
        stream?.writeBinary(header: "\(id) I \(png.count)", body: png)
        showToast("正在粘贴图片…", duration: 2.0)
        updateControls()
    }

    @objc private func toggleReadOnly() {
        guard connected else {
            readOnly.toggle()
            surface.readOnly = readOnly
            updateControls()
            return
        }
        readOnly.toggle()
        surface.readOnly = readOnly
        command(readOnly ? "RO 1" : "RO 0")
        showToast(readOnly ? "已锁定为只读模式" : "已恢复正常交互", duration: 1.8)
        updateControls()
    }

    @objc private func toggleFit() {
        guard ready else { return }
        fitted.toggle()
        command(fitted ? "FIT 1" : "FIT 0")
        showToast(fitted ? "已铺满视窗" : "已还原窗口大小", duration: 1.6)
        updateControls()
    }

    @objc private func resizeToActualPixels() {
        let sz = surface.sourceSize
        let bar: CGFloat = 38
        var frame = window.frame
        let target = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: sz.width, height: sz.height + bar))
        frame.origin.y += frame.height - target.height
        frame.size = target.size
        window.setFrame(frame, display: true, animate: true)
    }

    @objc private func chooseUploadPanel() {
        guard ready, !copying, uploadID == nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        panel.prompt = "添加到微信"
        panel.message = "选择最多 9 个文件（总计不超过 2 GiB），将粘贴到当前微信会话"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK {
                DispatchQueue.main.async { self?.upload(panel.urls) }
            }
        }
    }

    @objc private func chooseUploadByPath() {
        guard ready, !copying, uploadID == nil else { return }
        let sheet = NSAlert()
        sheet.messageText = "按路径添加文件到微信"
        sheet.informativeText = "输入本机文件的绝对路径（每行一个，最多 9 个）。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 26))
        field.placeholderString = "/Users/…/文件名"
        field.setAccessibilityLabel("本机文件路径")
        field.isAutomaticTextCompletionEnabled = false
        sheet.accessoryView = field
        sheet.addButton(withTitle: "添加文件")
        sheet.addButton(withTitle: "浏览…")
        sheet.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        sheet.window.initialFirstResponder = field
        sheet.beginSheetModal(for: window) { [weak self] result in
            guard let self = self else { return }
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                if result == .alertFirstButtonReturn {
                    guard value.hasPrefix("/") else {
                        self.showToast("请填写以 / 开头的本机绝对路径")
                        return
                    }
                    self.upload([URL(fileURLWithPath: value)])
                } else if result == .alertSecondButtonReturn {
                    self.chooseUploadPanel()
                }
            }
        }
    }

    private func upload(_ urls: [URL]) {
        guard ready, !copying, uploadID == nil, let session = stream else {
            showToast("当前无法上传，请检查连接与只读状态")
            return
        }
        guard (1...9).contains(urls.count) else {
            showToast("每次可选 1–9 个文件")
            return
        }
        copying = true
        window.makeFirstResponder(surface)
        uploadBtn.title = "上传中…"
        updateControls()
        showToast("正在传输并校验 \(urls.count) 个文件…", duration: 60)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome: Result<String, Error> = Result { try Upload.stage(urls) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.copying = false
                self.uploadBtn.title = "上传"
                switch outcome {
                case .failure(let error):
                    self.showToast(error.localizedDescription, duration: 4.0)
                    self.updateControls()
                case .success(let line):
                    guard self.stream === session, self.ready else {
                        self.showToast("连接状态已变化，未粘贴文件")
                        self.updateControls()
                        return
                    }
                    self.uploadAt = self.now
                    self.uploadCount = urls.count
                    self.uploadID = self.command(line)
                    self.showToast("正在等待微信接收文件…", duration: 5.0)
                    self.updateControls()
                }
            }
        }
    }

    @objc private func showFiles() {
        guard window.attachedSheet == nil else { return }
        let panel = FilePanel()
        filePanel = panel
        panel.present(in: window)
    }

    @objc private func openDownloadsDir() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/WeChatLive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func showMain() {
        guard ready else { return }
        surface.resetEditing()
        returning = (command("H"), now)
        updateControls()
    }

    @objc private func togglePause() {
        if stream == nil {
            reconnectAttempts = 0
            connect()
        } else {
            userPaused = true
            autoPaused = false
            reconnectWork?.cancel()
            reconnectWork = nil
            disconnect("画面已暂停", userInitiated: true)
        }
    }

    @objc private func reconnectNow() {
        reconnectAttempts = 0
        connect()
    }

    @objc private func onSleep() {
        filePanel?.dismiss()
        filePanel = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        if stream != nil {
            autoPaused = true
            disconnect("休眠已暂停", userInitiated: true)
        }
    }

    @objc private func onWake() {
        guard autoPaused, !userPaused, stream == nil else { return }
        autoPaused = false
        reconnectAttempts = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self, self.stream == nil, !self.userPaused else { return }
            self.connect()
        }
    }

    @objc private func runTest() {
        guard stream != nil, returning == nil, trial == nil, pendingTrial == nil else { return }
        rtt.removeAll()
        statusLabel.stringValue = "正在测量流畅度…"
        pendingTrial = now
        ping = (command("B"), now)
        updateControls()
    }

    private func rendered(_ p: Packet) {
        guard p.seq != seq else { return }
        seq = p.seq
        let t = now
        if let sent = ping, p.ack == sent.id {
            rtt.append(1000 * (t - sent.start))
            ping = nil
        }
        if p.changed { changes += 1 }
        if p.moved && pendingTrial != nil {
            pendingTrial = nil
            trial = (t, 0)
        }
        if var active = trial {
            if p.moved {
                if p.changed { active.frames += 1 }
                trial = active
                if ping == nil && (rtt.isEmpty || t - active.start > Double(rtt.count) * 0.25) {
                    ping = (command("P"), t)
                }
            } else {
                let elapsed = max(0.001, t - active.start)
                let latency = rtt.isEmpty ? "—" : String(format: "%.0f", rtt.sorted()[rtt.count / 2])
                let result = String(format: "实绘 %.1f 帧/秒 · %d 帧 · 往返 %@ ms", Double(active.frames) / elapsed, active.frames, latency)
                showToast(result, duration: 5.0)
                trial = nil; ping = nil
                updateControls()
            }
        }
        if seq == 1 {
            updateControls()
            if !autoFitDone && !readOnly {
                autoFitDone = true
                fitted = true
                fitRequestID = command("FIT 1")
                updateControls()
            }
        }
    }

    private func tick() {
        guard stream != nil else { return }
        let t = now
        if uploadID != nil && t - uploadAt > 6 {
            uploadID = nil
            showToast("请先核对微信画面，勿重复添加")
            updateControls()
        }
        if imagePasteID != nil && t - imagePasteAt > 5 {
            imagePasteID = nil
            showToast("请核对微信是否已显示图片预览")
            updateControls()
        }
        if t - lastRead > (surface.frameData == nil ? 30 : 5) {
            disconnect("未收到画面", userInitiated: false)
            return
        }
        if let request = returning, t - request.start > 2.5 {
            returning = nil
            showToast("切换超时，请核对画面")
            updateControls()
        }
        if let start = pendingTrial, t - start > 2 {
            pendingTrial = nil; ping = nil
            showToast("仅可在居中的登录小窗测试流畅度")
            updateControls()
        }
        if surface.frameData != nil {
            let fps = Int((Double(changes) / max(0.01, t - lastTick)).rounded())
            statusLabel.toolTip = changes == 0 ? "已连接 · 静止" : "已连接 · \(fps) 帧/秒"
            updateControls()
        }
        changes = 0; lastTick = t
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        reconnectWork?.cancel()
        filePanel?.dismiss()
        filePanel = nil
        stream?.end()
    }
}
