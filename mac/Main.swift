import AppKit

@main
final class Viewer: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let personal = CommandLine.arguments.contains("--personal")
    private var interactive: Bool { personal || CommandLine.arguments.contains("--interactive") }
    private var armedUntil: TimeInterval = 0
    private let allow = NSButton(title:"允许发送一次",target:nil,action:nil)
    private let attach = NSButton(title:"上传文件",target:nil,action:nil)
    private let draftButton = NSButton(title:"草稿栏",target:nil,action:nil)
    private var draftRow: NSStackView!
    private var draftSpace: NSLayoutConstraint!
    private var copying = false
    private var uploadID: UInt32?
    private var uploadAt: TimeInterval = 0
    private var uploadCount = 0
    private var noticeUntil: TimeInterval = 0
    private var lastInput: UInt32 = 0
    private var editAt: TimeInterval = 0
    private let surface = Surface()
    private let title = NSTextField(labelWithString:"独立桌面")
    private let live = NSTextField(labelWithString:"正在连接…")
    private let metrics = NSTextField(labelWithString:"")
    private let home = NSButton(title:"回到微信",target:nil,action:nil)
    private var returning: (id:UInt32, start:TimeInterval)?
    private let pause = NSButton(title:"暂停",target:nil,action:nil)
    private let test = NSButton(title:"测试流畅度",target:nil,action:nil)
    private var filePanel: FilePanel?
    private let draft = NSTextField()
    private var window: NSWindow!
    private var stream: LocalStream?
    private var timer: Timer?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var lastRead: TimeInterval = 0, lastTick: TimeInterval = 0
    private var seq: UInt32 = 0, id: UInt32 = 0
    private var ping: (id:UInt32, start:TimeInterval)?
    private var rtt: [Double] = []
    private var changes = 0
    private var trial: (start:TimeInterval, frames:Int)?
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
        signal(SIGPIPE,SIG_IGN)
        let app = NSApplication.shared
        if let id = Bundle.main.bundleIdentifier, id == "local.wxwindowkit.live",
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where: {
               !$0.isTerminated && $0.processIdentifier != NSRunningApplication.current.processIdentifier &&
               sameUser($0.processIdentifier)
           }) {
            if #available(macOS 14.0, *) { app.yieldActivation(to:existing) }
            existing.activate(options:[.activateAllWindows])
            return
        }
        let delegate = Viewer()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let size = NSScreen.main?.visibleFrame.size ?? NSSize(width:1200,height:840)
        let bar:CGFloat = 52
        let scale = min(1,(size.width-48)/1120,(size.height-78-bar)/736)
        let rect = NSRect(x:0,y:0,width:1120*scale,height:736*scale+bar)
        window = NSWindow(contentRect:rect, styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        window.title = "微信实时视窗"
        window.delegate = self
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width:720,height:475+bar)
        window.acceptsMouseMovedEvents = true
        let view = window.contentView!
        title.stringValue = personal ? "●  个人模式" : interactive ? "●  交互模式" : "●  只读"
        title.font = .systemFont(ofSize:13,weight:.semibold)
        title.textColor = interactive ? .systemOrange : .systemGreen
        metrics.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        metrics.textColor = .secondaryLabelColor
        live.font = .systemFont(ofSize:13,weight:.medium)
        test.target = self; test.action = #selector(runTest)
        test.toolTip = "水平移动登录窗口约 6 秒，测量实际绘制的变化帧。不会点击或输入。"
        pause.target = self; pause.action = #selector(toggle)
        let spacer = NSView()
        home.target = self; home.action = #selector(showMain)
        home.toolTip = "将微信主窗口置前，保留导入页和其他窗口。"
        let header = NSStackView(views:[title,live,spacer,metrics])
        if interactive {
            let files = NSButton(title:"文件导出",target:self,action:#selector(showFiles))
            files.toolTip = "将选中的微信附件复制到下载文件夹中的 WeChatLive 目录"
            attach.target = self; attach.action = #selector(chooseUpload)
            attach.toolTip = "点微信编辑区后，选择文件或填写本机绝对路径。也可从访达拖入或按 ⌘V"
            draftButton.target = self; draftButton.action = #selector(toggleDraft)
            draftButton.toolTip = "显示或收起本地草稿。平时可直接点击微信编辑区打字"
            allow.target = self; allow.action = #selector(toggleSend)
            allow.toolTip = "只为下一次单击或回车开启，15 秒后失效。不会自动发送"
            if !personal { header.addArrangedSubview(allow) }
            header.addArrangedSubview(draftButton)
            header.addArrangedSubview(attach)
            header.addArrangedSubview(files)
            header.addArrangedSubview(home)
        }
        metrics.lineBreakMode = .byTruncatingTail
        metrics.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        if !interactive { header.addArrangedSubview(test) }
        header.addArrangedSubview(pause)
        header.spacing = 8
        header.alignment = .centerY
        for v in [header,surface] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.image)
        surface.setAccessibilityLabel("Linux 微信独立桌面")
        surface.drawn = { [weak self] packet in self?.rendered(packet) }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:18),
            header.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-14),
            header.topAnchor.constraint(equalTo:view.topAnchor),
            header.heightAnchor.constraint(equalToConstant:52),
            surface.leadingAnchor.constraint(equalTo:view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo:view.trailingAnchor),
            surface.topAnchor.constraint(equalTo:header.bottomAnchor),
            surface.heightAnchor.constraint(greaterThanOrEqualToConstant:300)
        ])
        if interactive {
            surface.event = { [weak self] in self?.sendInput($0) }
            surface.picked = { [weak self] urls in
                if urls.isEmpty { self?.chooseUpload() } else { self?.upload(urls) }
            }
            surface.warning = { [weak self] in self?.notify($0) }
            surface.registerForDraggedTypes([.fileURL])
            draft.placeholderString = "先点击微信输入框，再在这里输入单行草稿"
            draft.setAccessibilityLabel("仅写入草稿")
            draft.isAutomaticTextCompletionEnabled = false
            let insert = NSButton(title:"写入草稿",target:self,action:#selector(insertDraft))
            let row = NSStackView(views:[draft,insert])
            draftRow = row
            row.isHidden = true
            row.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:14),
                row.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-14),
                row.bottomAnchor.constraint(equalTo:view.bottomAnchor),
                row.heightAnchor.constraint(equalToConstant:44)
            ])
        }
        draftSpace = surface.bottomAnchor.constraint(equalTo:view.bottomAnchor)
        draftSpace.isActive = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.screensDidSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.sessionDidResignActiveNotification,object:nil)
        timer = Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in self?.tick() }
        connect()
    }
    private func connect() {
        if stream != nil { disconnect("正在连接…") }
        let session = LocalStream()
        stream = session
        live.stringValue = "正在连接…"
        lastRead = now; lastTick = now
        changes = 0; seq = 0
        pause.title = "暂停"
        test.isEnabled = false
        home.isEnabled = false
        session.onFrame = { [weak self, weak session] frame in
            guard let self = self, let session = session, session === self.stream else { return }
            self.lastRead = self.now
            self.surface.frameData = frame
            if self.uploadID == frame.ack {
                self.uploadID = nil
                self.notify(frame.flags & 32 != 0 ? "已交给微信 \(self.uploadCount) 项，请核对" : "微信未确认接收，请先核对画面")
            } else if frame.ack == self.lastInput && (frame.flags & 96 != 0) {
                self.lastInput = 0
                if frame.flags & 64 != 0 { self.notify("请重新点击微信编辑区") }
            }
            if let request = self.returning, request.id == frame.ack,
               frame.mainActivated || frame.mainUnavailable {
                self.returning = nil
                self.metrics.stringValue = frame.mainActivated ? "已回到微信" : "未能置前，请检查弹窗"
            }
            self.home.isEnabled = self.interactive && self.returning == nil &&
                                  self.trial == nil && self.pendingTrial == nil && !self.copying && self.uploadID == nil
        }
        session.onClose = { [weak self, weak session] in
            guard let self = self, let session = session, session === self.stream else { return }
            self.disconnect(session.dockerOffline ? "请先启动 Docker Desktop" : "连接断开，请运行 ./wxlive doctor")
        }
        do { try session.start(interactive:interactive,personal:personal) }
        catch { disconnect("未能启动 Docker 客户端") }
    }
    private func disconnect(_ reason:String) {
        stream?.end()
        stream = nil
        disarm()
        uploadID = nil
        noticeUntil = 0
        lastInput = 0
        attach.isEnabled = false
        surface.resetEditing()
        returning = nil
        home.isEnabled = false
        surface.frameData = nil
        trial = nil; pendingTrial = nil; ping = nil
        rtt.removeAll()
        live.stringValue = reason
        pause.title = "继续"
        test.isEnabled = false
        metrics.stringValue = ""
    }
    @discardableResult
    private func command(_ body:String) -> UInt32 {
        id &+= 1
        if id == 0 { id = 1 }
        stream?.write("\(id) \(body)")
        return id
    }
    private var ready: Bool {
        interactive && returning == nil && surface.frameData != nil && now-lastRead < 1.6 &&
            pendingTrial == nil && trial == nil && window.attachedSheet == nil
    }
    private func notify(_ text:String) {
        metrics.stringValue = text
        metrics.toolTip = text
        noticeUntil = now+7
    }
    private func disarm() {
        armedUntil = 0
        allow.title = "允许发送一次"
        allow.contentTintColor = nil
    }
    func windowDidResignKey(_ notification:Notification) { disarm() }
    @objc private func toggleSend() {
        if armedUntil > now { disarm(); return }
        guard ready, !copying, uploadID == nil, surface.focusedByClick else {
            notify("请先点击编辑区并核对收件人"); return
        }
        window.makeFirstResponder(surface)
        armedUntil = now+15
        allow.title = "已允许 · 取消"
        allow.contentTintColor = .systemRed
    }
    @objc private func toggleDraft() {
        disarm()
        draftRow.isHidden.toggle()
        draftSpace.constant = draftRow.isHidden ? 0 : -44
        draftButton.title = draftRow.isHidden ? (draft.stringValue.isEmpty ? "草稿栏" : "草稿栏 •") : "收起草稿"
        if draftRow.isHidden { window.makeFirstResponder(surface) }
        else { window.makeFirstResponder(draft) }
    }
    private func sendInput(_ body:String) {
        guard ready, !copying, uploadID == nil else { return }
        if body.hasPrefix("M ") {
            if now-editAt > 0.18 { command(body) }
            return
        }
        let permitted = armedUntil > now
        disarm()
        var line = body
        if body == "R enter" && !personal {
            guard permitted else { notify("发送保护已开启"); return }
            line = "R once"
        } else if body.hasPrefix("L ") && permitted { line = "J " + body.dropFirst(2) }
        editAt = now
        lastInput = command(line)
    }

    @objc private func chooseUpload() {
        guard ready, !copying, uploadID == nil else { return }
        disarm()
        guard surface.focusedByClick else { notify("先点击微信编辑区"); return }
        let sheet = NSAlert()
        sheet.messageText = "添加到当前微信会话"
        sheet.informativeText = "填写本机文件的绝对路径，或浏览选择最多 9 个文件。请先核对当前会话。"
        let path = NSTextField(frame:NSRect(x:0,y:0,width:410,height:26))
        path.placeholderString = "/Users/…/文件名"
        path.setAccessibilityLabel("本机文件路径")
        path.isAutomaticTextCompletionEnabled = false
        sheet.accessoryView = path
        sheet.addButton(withTitle:"添加文件")
        sheet.addButton(withTitle:"浏览…")
        sheet.addButton(withTitle:"取消").keyEquivalent = "\u{1b}"
        sheet.window.initialFirstResponder = path
        sheet.beginSheetModal(for:window) { [weak self] result in
            guard let self = self else { return }
            let value = path.stringValue
            DispatchQueue.main.async {
                if result == .alertFirstButtonReturn {
                    guard value.hasPrefix("/") else { self.notify("请填绝对路径或使用浏览"); return }
                    self.upload([URL(fileURLWithPath:value)])
                } else if result == .alertSecondButtonReturn {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = false
                    panel.resolvesAliases = false
                    panel.prompt = "添加到微信"
                    panel.beginSheetModal(for:self.window) { [weak self] result in
                        if result == .OK { DispatchQueue.main.async { self?.upload(panel.urls) } }
                    }
                }
            }
        }
    }
    private func upload(_ urls:[URL]) {
        disarm()
        guard ready, !copying, uploadID == nil, let session = stream, surface.focusedByClick else {
            notify("请先点击当前会话的微信编辑区"); return
        }
        guard (1...9).contains(urls.count) else { notify("每次可选 1–9 个文件"); return }
        copying = true
        attach.isEnabled = false
        home.isEnabled = false
        allow.isEnabled = false
        window.makeFirstResponder(surface)
        attach.title = "正在上传…"
        notify("正在校验 \(urls.count) 个文件")
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let line = try? Upload.stage(urls)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.copying = false
                self.attach.title = "上传文件"
                self.attach.isEnabled = true
                guard let line = line else {
                    self.notify("上传失败，请检查路径、大小或权限"); return
                }
                guard self.stream === session, self.ready, self.window.isKeyWindow,
                      self.surface.focusedByClick, self.window.firstResponder === self.surface else {
                    self.notify("焦点或连接已变，未粘贴"); return
                }
                self.uploadAt = self.now
                self.uploadCount = urls.count
                self.uploadID = self.command(line)
                self.notify("等待微信接收文件…")
            }
        }
    }

    @objc private func showFiles() {
        guard interactive, window.attachedSheet == nil else { return }
        disarm()
        let panel = FilePanel()
        filePanel = panel
        panel.present(in:window)
    }
    @objc private func showMain() {
        guard interactive, let frame = surface.frameData, now-lastRead < 1.6,
              returning == nil, pendingTrial == nil, trial == nil else { return }
        guard frame.supportsHome else {
            metrics.stringValue = "请运行 ./upgrade-bridge.sh"
            return
        }
        home.isEnabled = false
        test.isEnabled = false
        metrics.stringValue = "正在切换…"
        disarm()
        surface.resetEditing()
        returning = (command("H"),now)
    }
    @objc private func insertDraft() {
        guard let line = Mapping.draft(draft.stringValue) else { NSSound.beep(); return }
        sendInput(line)
    }
    @objc private func toggle() {
        if stream == nil { connect() } else { disconnect("画面已暂停") }
    }
    @objc private func sleeping() {
        filePanel?.dismiss()
        filePanel = nil
        disconnect("画面已暂停")
    }
    @objc private func runTest() {
        guard stream != nil, returning == nil, trial == nil, pendingTrial == nil else { return }
        home.isEnabled = false
        test.isEnabled = false
        rtt.removeAll()
        metrics.stringValue = "正在测量…"
        pendingTrial = now
        ping = (command("B"),now)
    }
    private func rendered(_ p:Packet) {
        guard p.seq != seq else { return }
        seq = p.seq
        let t = now
        if let sent = ping, p.ack == sent.id {
            rtt.append(1000*(t-sent.start))
            ping = nil
        }
        if p.changed { changes += 1 }
        if p.moved && pendingTrial != nil {
            pendingTrial = nil
            trial = (t,0)
        }
        if var active = trial {
            if p.moved {
                if p.changed { active.frames += 1 }
                trial = active
                if ping == nil && (rtt.isEmpty || t-active.start > Double(rtt.count)*0.25) {
                    ping = (command("P"),t)
                }
            } else {
                let elapsed = max(0.001,t-active.start)
                let latency = rtt.isEmpty ? "—" : String(format:"%.0f",rtt.sorted()[rtt.count/2])
                metrics.stringValue = String(format:"实绘 %.1f 帧/秒 · %d 帧 · 往返 %@ ms",Double(active.frames)/elapsed,active.frames,latency)
                trial = nil; ping = nil
                test.isEnabled = true
            }
        }
        if seq == 1 {
            live.stringValue = "已连接"
            test.isEnabled = true
        }
    }
    private func tick() {
        guard stream != nil else { return }
        let t = now
        if armedUntil > 0 && t > armedUntil { disarm() }
        if uploadID != nil && t-uploadAt > 6 {
            uploadID = nil
            notify("请先核对微信，勿重复添加")
        }
        if noticeUntil != 0 && t > noticeUntil {
            noticeUntil = 0
            metrics.stringValue = ""
        }
        if t-lastRead > (surface.frameData == nil ? 30 : 5) { disconnect("未收到画面"); return }
        if let request = returning, t-request.start > 2.5 {
            returning = nil
            metrics.stringValue = "切换超时，请核对画面"
        }
        if let start = pendingTrial, t-start>2 {
            pendingTrial = nil; ping = nil
            metrics.stringValue = "仅可在居中的登录小窗测试"
            test.isEnabled = true
        }
        if surface.frameData != nil {
            let fps = Int((Double(changes)/max(0.01,t-lastTick)).rounded())
            live.stringValue = changes==0 ? "已连接 · 静止" : "已连接 · \(fps) 帧/秒"
            let ready = trial == nil && pendingTrial == nil && returning == nil && !copying && uploadID == nil
            attach.isEnabled = ready && interactive
            allow.isEnabled = ready && interactive
            test.isEnabled = ready
            home.isEnabled = interactive && ready && t-lastRead < 1.6
        }
        changes = 0; lastTick = t
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        filePanel?.dismiss()
        filePanel = nil
        stream?.end()
    }
}
