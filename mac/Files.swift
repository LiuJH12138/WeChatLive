import AppKit

// Keep the viewer and CLI on the same container and file-validation path.
private struct Attachment: Decodable {
    let id, name, modified: String
    let size: Int64
    let path: String?
}

private struct FileReply: Decodable {
    struct Issue: Decodable { let error: String }
    let files: [Attachment]
    let total: Int?
    let errors: [Issue]?

    static func run(_ args: [String]) throws -> FileReply {
        let process = Process(), pipe = Pipe()
        process.executableURL = Bundle.main.resourceURL!.appendingPathComponent("wxlive")
        process.arguments = args + ["--json"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        let reply = try JSONDecoder().decode(FileReply.self, from:data)
        guard process.terminationStatus == 0 || reply.errors?.isEmpty == false else {
            throw CocoaError(.fileReadUnknown)
        }
        return reply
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
        checked = checked.count == count ? IndexSet() : IndexSet(integersIn:0..<count)
    }
    mutating func remove(_ index: Int) { checked.remove(index) }
}

final class FilePanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:680,height:462),
                                styleMask:[.titled], backing:.buffered, defer:false)
    private let table = NSTableView()
    private let query = NSSearchField()
    private let refresh = NSButton(title:"查找",target:nil,action:nil)
    private let previous = NSButton(title:"上一页",target:nil,action:nil)
    private let next = NSButton(title:"下一页",target:nil,action:nil)
    private let done = NSButton(title:"完成",target:nil,action:nil)
    private let save = NSButton(title:"导出所选",target:nil,action:nil)
    private let reveal = NSButton(title:"在访达中显示",target:nil,action:nil)
    private let info = NSTextField(labelWithString:"")
    private let indicator = NSProgressIndicator()
    private let pageSize = 50
    private var offset = 0, total = 0
    private var rows: [Attachment] = []
    private var selection = PageSelection()
    private var checked: IndexSet { selection.checked }
    private let selectPage = NSButton(title:"全选本页",target:nil,action:nil)
    private var exported: [URL] = []
    private var busy = false
    private var keyword = ""
    private var message = ""

    override init() {
        super.init()
        panel.title = "文件导出"
        panel.isReleasedWhenClosed = false
        query.placeholderString = "搜索文件名或扩展名"
        query.setAccessibilityLabel("搜索已下载附件")
        query.sendsWholeSearchString = true
        query.delegate = self
        selectPage.target = self; selectPage.action = #selector(togglePage)
        query.target = self; query.action = #selector(search)
        refresh.target = self; refresh.action = #selector(search)
        previous.target = self; previous.action = #selector(back)
        next.target = self; next.action = #selector(forward)
        save.target = self; save.action = #selector(exportFiles)
        done.target = self; done.action = #selector(close)
        done.keyEquivalent = "\u{1b}"
        reveal.target = self; reveal.action = #selector(showExport)
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isDisplayedWhenStopped = false
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)

        let top = NSStackView(views:[query,refresh,selectPage,previous,next])
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 29
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.setAccessibilityLabel("已下载的微信附件")
        table.target = self; table.action = #selector(rowClick)
        for (name,width) in [("选择",45),("文件名",316),("大小",88),("修改时间",150)] {
            let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier(name))
            column.title = name
            column.width = CGFloat(width)
            column.resizingMask = name == "文件名" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        let list = NSScrollView()
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        list.documentView = table
        let bottom = NSStackView(views:[indicator,info,NSView(),reveal,done,save])
        let view = panel.contentView!
        for item in [top,list,bottom] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
            item.leadingAnchor.constraint(equalTo:view.leadingAnchor, constant:16).isActive = true
            item.trailingAnchor.constraint(equalTo:view.trailingAnchor, constant:-16).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo:view.topAnchor,constant:14),
            list.topAnchor.constraint(equalTo:top.bottomAnchor,constant:10),
            bottom.topAnchor.constraint(equalTo:list.bottomAnchor,constant:12),
            bottom.bottomAnchor.constraint(equalTo:view.bottomAnchor,constant:-14)
        ])
    }

    func present(in parent: NSWindow) {
        guard parent.attachedSheet == nil else { return }
        parent.beginSheet(panel)
        panel.makeFirstResponder(query)
        load(offset:0)
    }
    func dismiss() { panel.sheetParent?.endSheet(panel) }
    @objc private func close() { if !busy { dismiss() } }
    @objc private func search() { load(offset:0) }
    @objc private func back() { load(offset:max(0,offset-pageSize)) }
    @objc private func forward() { load(offset:offset+pageSize) }
    @objc private func showExport() {
        NSWorkspace.shared.activateFileViewerSelecting(exported)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !busy else { return }
        selection.searchEdited(query.stringValue)
        table.reloadData()
        update()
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
        refresh.isEnabled = !busy
        selectPage.title = checked.count == rows.count && !rows.isEmpty ? "清空选择" : "全选本页"
        selectPage.isEnabled = !busy && !selection.needsSearch && !rows.isEmpty
        previous.isEnabled = !busy && !selection.needsSearch && offset > 0
        next.isEnabled = !busy && !selection.needsSearch && offset+pageSize < total
        save.isEnabled = !busy && !checked.isEmpty
        save.title = checked.isEmpty ? "导出所选" : "导出 \(checked.count) 个文件"
        done.isEnabled = !busy
        reveal.isHidden = exported.isEmpty
        if busy { indicator.startAnimation(nil) } else { indicator.stopAnimation(nil) }
        info.stringValue = message.isEmpty ? "\(offset+1)–\(offset+rows.count) / \(total)　下载 / WeChatLive" : message
        if selection.needsSearch { info.stringValue = "请点「查找」更新列表" }
        info.toolTip = info.stringValue
    }
    private func load(offset start: Int) {
        guard !busy else { return }
        let text = query.stringValue
        offset = keyword == text ? start : 0
        keyword = text
        rows = []; selection.reset(query:keyword,count:0); total = 0
        table.reloadData()
        run(["files","--query="+keyword,"--limit",String(pageSize),"--offset",String(offset)], exporting:false)
    }
    @objc private func exportFiles() {
        guard !busy else { return }
        selection.searchEdited(query.stringValue)
        guard !checked.isEmpty else { table.reloadData(); update(); return }
        run(["export"] + checked.map { rows[$0].id }, exporting:true)
    }
    private func run(_ args:[String], exporting:Bool) {
        busy = true
        exported = []
        message = exporting ? "正在导出并校验…" : "正在查找已下载的附件…"
        update()
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let reply = try? FileReply.run(args)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.busy = false
                self.received(reply, exporting:exporting)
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
            exported = reply.files.compactMap { $0.path.map { URL(fileURLWithPath:$0) } }
            let ids = Set(reply.files.map { $0.id })
            for i in rows.indices where ids.contains(rows[i].id) { selection.remove(i) }
            message = "已导出 \(exported.count) 个文件"
        } else {
            rows = reply.files
            selection.reset(query:keyword,count:rows.count)
            total = reply.total ?? 0
            message = rows.isEmpty ? "未找到匹配的附件，请先在微信里下载" : ""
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
    @objc private func check(_ sender:NSButton) { toggle(sender.tag) }
    private func toggle(_ row:Int) {
        guard !busy, rows.indices.contains(row) else { table.reloadData(); return }
        selection.searchEdited(query.stringValue)
        selection.toggle(row)
        table.reloadData(forRowIndexes:IndexSet(integer:row), columnIndexes:IndexSet(integer:0))
        table.deselectAll(nil)
        update()
    }
    func tableView(_ tableView:NSTableView, viewFor column:NSTableColumn?, row:Int) -> NSView? {
        let file = rows[row]
        switch column?.identifier.rawValue {
        case "选择":
            let box = NSButton(checkboxWithTitle:"",target:self,action:#selector(check(_:)))
            box.tag = row
            box.isEnabled = !selection.needsSearch
            box.state = checked.contains(row) ? .on : .off
            box.setAccessibilityLabel("选择 " + file.name)
            return box
        case "大小":
            return NSTextField(labelWithString:ByteCountFormatter.string(fromByteCount:file.size,countStyle:.file))
        case "修改时间":
            return NSTextField(labelWithString:String(file.modified.prefix(16)).replacingOccurrences(of:"T",with:" "))
        default:
            let label = NSTextField(labelWithString:file.name)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = file.name
            return label
        }
    }
}
