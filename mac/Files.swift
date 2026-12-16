import AppKit

// Keep the viewer and CLI on the same container and file-validation path.
private struct Attachment: Decodable {
    let id, name, modified: String
    let size: Int64
    let path: String?
}

struct FileReply: Decodable {
    struct Issue: Decodable { let error: String }
    fileprivate let files: [Attachment]
    let total: Int?
    let errors: [Issue]?

    static func run(_ args: [String], process: LocalProcess, launcher: URL? = nil,
                    timeout: TimeInterval = 45) throws -> FileReply {
        guard let url = launcher ?? Bundle.main.resourceURL?.appendingPathComponent("wxlive") else {
            throw CocoaError(.fileNoSuchFile)
        }
        try process.start(url, arguments: args + ["--json"])
        let stateLock = NSLock()
        var timedOut = false
        let watchdog = DispatchWorkItem {
            stateLock.lock()
            timedOut = true
            stateLock.unlock()
            process.stop()
        }
        if timeout > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        }
        defer {
            watchdog.cancel()
            process.stop()
        }
        let data = (try? process.reader.readToEnd()) ?? Data()
        let status = process.waitForExit()
        watchdog.cancel()
        let expired = stateLock.withLock { timedOut }
        guard !expired else { throw CocoaError(.fileReadUnknown) }
        guard let status = status else { throw CocoaError(.fileReadUnknown) }
        let reply = try JSONDecoder().decode(FileReply.self, from: data)
        guard status == 0 || reply.errors?.isEmpty == false else {
            throw CocoaError(.fileReadUnknown)
        }
        return reply
    }

    func listMessage(offset: Int) -> String {
        guard files.isEmpty else { return "" }
        return offset > 0 ? "本页没有附件，请返回上一页或重新查找" : "未找到匹配的附件，请先在微信里下载"
    }
}

/// Never export an old selection under a new, unsubmitted search.
struct PageSelection {
    private var query = ""
    private var count = 0
    private(set) var checked = IndexSet()
    private(set) var needsSearch = false

    mutating func reset(query: String, count: Int) {
        self.query = query
        self.count = count
        checked.removeAll()
        needsSearch = false
    }
    mutating func searchEdited(_ text: String) {
        needsSearch = text != query
        if needsSearch { checked.removeAll() }
    }
    mutating func toggle(_ index: Int) {
        guard !needsSearch, (0..<count).contains(index) else { return }
        if checked.contains(index) { checked.remove(index) } else { checked.insert(index) }
    }
    mutating func toggleAll() {
        guard !needsSearch else { return }
        checked = checked.count == count ? IndexSet() : IndexSet(integersIn: 0..<count)
    }
    mutating func remove(_ index: Int) { checked.remove(index) }
    mutating func clear() { checked.removeAll() }
}

final class FilePanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private static let extFilters: [(title: String, ext: String)] = [
        ("全部类型", ""),
        ("表格 (xlsx/xls/csv)", "xlsx,xls,csv"),
        ("文档 (docx/doc/txt/md)", "docx,doc,txt,md"),
        ("PDF", "pdf"),
        ("演示 (pptx/ppt)", "pptx,ppt"),
        ("图片 (png/jpg/webp)", "png,jpg,jpeg,webp,gif"),
        ("压缩包 (zip/rar/7z)", "zip,rar,7z,tar,gz")
    ]

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 740, height: 500),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let table = NSTableView()
    private let query = NSSearchField()
    private let filter = NSPopUpButton()
    private let refresh = NSButton(title: "查找", target: nil, action: nil)
    private let previous = NSButton(title: "上一页", target: nil, action: nil)
    private let next = NSButton(title: "下一页", target: nil, action: nil)
    private let done = NSButton(title: "完成", target: nil, action: nil)
    private let save = NSButton(title: "导出所选", target: nil, action: nil)
    private let reveal = NSButton(title: "在访达中显示", target: nil, action: nil)
    private let openDir = NSButton(title: "下载目录", target: nil, action: nil)
    private let info = NSTextField(labelWithString: "")
    private let indicator = NSProgressIndicator()
    private let pageSize = 50
    private var offset = 0, total = 0
    private var rows: [Attachment] = []
    private var selection = PageSelection()
    private var checked: IndexSet { selection.checked }
    private let selectPage = NSButton(title: "全选本页", target: nil, action: nil)
    private var exported: [URL] = []
    private var task: LocalProcess?
    private var exportingTask = false
    private var busy: Bool { task != nil }
    private var keyword = ""
    private var activeExt = ""
    private var message = ""
    private var debounceTimer: Timer?

    override init() {
        super.init()
        panel.title = "导出微信附件"
        panel.minSize = NSSize(width: 600, height: 380)
        panel.isReleasedWhenClosed = false

        query.placeholderString = "搜索文件名（双击行可直接导出）"
        query.setAccessibilityLabel("搜索已下载附件")
        query.sendsWholeSearchString = true
        query.delegate = self

        for item in Self.extFilters { filter.addItem(withTitle: item.title) }
        filter.target = self; filter.action = #selector(filterChanged)
        filter.setAccessibilityLabel("按文件类型筛选")

        selectPage.target = self; selectPage.action = #selector(togglePage)
        query.target = self; query.action = #selector(search)
        refresh.target = self; refresh.action = #selector(search)
        previous.target = self; previous.action = #selector(back)
        next.target = self; next.action = #selector(forward)
        save.target = self; save.action = #selector(exportFiles)
        save.keyEquivalent = "\r"
        done.target = self; done.action = #selector(close)
        done.keyEquivalent = "\u{1b}"
        reveal.target = self; reveal.action = #selector(showExport)
        openDir.target = self; openDir.action = #selector(openDownloadsFolder)

        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isDisplayedWhenStopped = false
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let top = NSStackView(views: [query, filter, refresh, selectPage, previous, next])
        top.spacing = 6
        top.alignment = .centerY

        table.delegate = self
        table.dataSource = self
        table.rowHeight = 29
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.setAccessibilityLabel("已下载的微信附件")
        table.target = self
        table.action = #selector(rowClick)
        table.doubleAction = #selector(rowDoubleClick)

        for (name, width) in [("选择", 45), ("文件名", 360), ("大小", 92), ("修改时间", 155)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name
            column.width = CGFloat(width)
            column.resizingMask = name == "文件名" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        let list = NSScrollView()
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        list.documentView = table

        let bottom = NSStackView(views: [indicator, info, NSView(), openDir, reveal, done, save])
        bottom.spacing = 8
        bottom.alignment = .centerY

        let view = panel.contentView!
        for item in [top, list, bottom] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
            item.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16).isActive = true
            item.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            list.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            bottom.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 12),
            bottom.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14)
        ])
    }

    func present(in parent: NSWindow) {
        guard parent.attachedSheet == nil else { return }
        parent.beginSheet(panel)
        panel.makeFirstResponder(query)
        load(offset: 0)
    }

    func dismiss() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        let pending = task
        task = nil
        exportingTask = false
        pending?.stop()
        indicator.stopAnimation(nil)
        panel.sheetParent?.endSheet(panel)
    }

    deinit {
        debounceTimer?.invalidate()
        task?.stop()
    }

    @objc private func close() {
        guard let pending = task else { dismiss(); return }
        let wasExporting = exportingTask
        task = nil
        exportingTask = false
        pending.stop()
        if wasExporting {
            selection.clear()
            message = "已取消导出，部分文件可能已保存到下载 / WeChatLive，重试前请先核对下载目录"
            table.reloadData()
        } else {
            message = "已取消查找"
        }
        update()
    }

    @objc private func search() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        load(offset: 0)
    }

    @objc private func filterChanged() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        let idx = max(0, min(Self.extFilters.count - 1, filter.indexOfSelectedItem))
        activeExt = Self.extFilters[idx].ext
        load(offset: 0)
    }

    @objc private func back() { load(offset: max(0, offset - pageSize)) }
    @objc private func forward() { load(offset: offset + pageSize) }

    @objc private func showExport() {
        NSWorkspace.shared.activateFileViewerSelecting(exported)
    }

    @objc private func openDownloadsFolder() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/WeChatLive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !busy else { return }
        selection.searchEdited(query.stringValue)
        table.reloadData()
        update()
        debounceTimer?.invalidate()
        debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
            guard let self = self, !self.busy, self.selection.needsSearch else { return }
            self.load(offset: 0)
        }
    }

    @objc private func togglePage() {
        guard !busy else { return }
        selection.searchEdited(query.stringValue)
        selection.toggleAll()
        table.reloadData()
        update()
    }

    private func update() {
        query.isEnabled = !busy
        filter.isEnabled = !busy
        refresh.isEnabled = !busy
        selectPage.title = checked.count == rows.count && !rows.isEmpty ? "清空选择" : "全选本页"
        selectPage.isEnabled = !busy && !selection.needsSearch && !rows.isEmpty
        previous.isEnabled = !busy && !selection.needsSearch && offset > 0
        next.isEnabled = !busy && !selection.needsSearch && offset + pageSize < total
        save.isEnabled = !busy && !checked.isEmpty
        save.title = checked.isEmpty ? "导出所选" : "导出 \(checked.count) 个文件"
        done.title = busy ? "取消" : "完成"
        reveal.isHidden = exported.isEmpty
        if busy { indicator.startAnimation(nil) } else { indicator.stopAnimation(nil) }
        info.stringValue = message.isEmpty ? "\(offset + 1)–\(offset + rows.count) / \(total)　下载 / WeChatLive" : message
        if selection.needsSearch { info.stringValue = "输入停顿自动查找，或按回车立即刷新" }
        info.toolTip = info.stringValue
    }

    private func load(offset start: Int) {
        guard !busy else { return }
        let text = query.stringValue
        offset = keyword == text ? start : 0
        keyword = text
        rows = []
        selection.reset(query: keyword, count: 0)
        total = 0
        table.reloadData()
        var args = ["files", "--query=" + keyword, "--limit", String(pageSize), "--offset", String(offset)]
        if !activeExt.isEmpty { args += ["--ext", activeExt] }
        run(args, exporting: false)
    }

    @objc private func exportFiles() {
        guard !busy else { return }
        selection.searchEdited(query.stringValue)
        guard !checked.isEmpty else { table.reloadData(); update(); return }
        run(["export"] + checked.map { rows[$0].id }, exporting: true)
    }

    private func run(_ args: [String], exporting: Bool) {
        let process = LocalProcess()
        task = process
        exportingTask = exporting
        exported = []
        message = exporting ? "正在导出并校验…" : "正在查找已下载的附件…"
        update()
        let timeout: TimeInterval = exporting ? 1800 : 45
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reply = try? FileReply.run(args, process: process, timeout: timeout)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.task === process else { return }
                self.task = nil
                self.exportingTask = false
                self.received(reply, exporting: exporting)
                self.update()
            }
        }
    }

    private func received(_ reply: FileReply?, exporting: Bool) {
        guard let reply = reply else {
            message = exporting ? "导出回执异常，请先检查下载目录" : "无法查找，请检查独立微信和 Docker"
            return
        }
        if exporting {
            exported = reply.files.compactMap { $0.path.map { URL(fileURLWithPath: $0) } }
            let ids = Set(reply.files.map { $0.id })
            for i in rows.indices where ids.contains(rows[i].id) { selection.remove(i) }
            message = "已导出 \(exported.count) 个文件"
        } else {
            rows = reply.files
            selection.reset(query: keyword, count: rows.count)
            total = reply.total ?? 0
            message = reply.listMessage(offset: offset)
        }
        if let issue = reply.errors?.first {
            message = (exported.isEmpty ? "" : "已导出 \(exported.count) 个，部分失败。") + issue.error
        }
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    @objc private func rowClick() {
        guard table.clickedColumn > 0 else { return }
        toggle(table.clickedRow)
    }

    @objc private func rowDoubleClick() {
        let row = table.clickedRow
        guard !busy, !selection.needsSearch, rows.indices.contains(row), table.clickedColumn > 0 else { return }
        run(["export", rows[row].id], exporting: true)
    }

    @objc private func check(_ sender: NSButton) { toggle(sender.tag) }

    private func toggle(_ row: Int) {
        guard !busy, rows.indices.contains(row) else { table.reloadData(); return }
        selection.searchEdited(query.stringValue)
        selection.toggle(row)
        table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        table.deselectAll(nil)
        update()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let file = rows[row]
        switch column?.identifier.rawValue {
        case "选择":
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(check(_:)))
            box.tag = row
            box.isEnabled = !selection.needsSearch
            box.state = checked.contains(row) ? .on : .off
            box.setAccessibilityLabel("选择 " + file.name)
            return box
        case "大小":
            return NSTextField(labelWithString: ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
        case "修改时间":
            return NSTextField(labelWithString: String(file.modified.prefix(16)).replacingOccurrences(of: "T", with: " "))
        default:
            let label = NSTextField(labelWithString: file.name)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = file.name
            return label
        }
    }
}
