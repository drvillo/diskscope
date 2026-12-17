import AppKit
import ScanCore

func bytes(_ n: UInt64) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
}

// Binary area treemap. Use the same rectangles for drawing and hit testing.
final class MapView: NSView {
  var rows = [Row]()
  var logical = false
  var selected: Int? { didSet { needsDisplay = true } }
  var choose: ((Int, Bool) -> Void)?
  private var tiles = [(Int, NSRect)]()
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    tiles.removeAll()
    let visible = rows.prefix(100).prefix { $0.size(logical) > 0 }
    func paint(_ group: ArraySlice<Row>, _ rect: NSRect) {
      guard !group.isEmpty, rect.width >= 2, rect.height >= 2 else { return }
      if group.count > 1 {
        let total = group.reduce(0.0) { $0 + Double($1.size(logical)) }
        var sum = 0.0
        var pivot = group.startIndex
        repeat {
          sum += Double(group[pivot].size(logical))
          pivot += 1
        } while sum < total / 2 && pivot < group.endIndex - 1
        let horizontal = rect.width >= rect.height
        let split = rect.divided(
          atDistance: (horizontal ? rect.width : rect.height) * sum / total,
          from: horizontal ? .minXEdge : .minYEdge)
        paint(group[..<pivot], split.slice)
        paint(group[pivot...], split.remainder)
        return
      }
      let item = group[group.startIndex]
      tiles.append((group.startIndex, rect))
      let color: NSColor = item.directory ? .systemIndigo : .systemTeal
      (selected == item.id ? NSColor.systemOrange : color).setFill()
      NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
      if rect.width > 40 && rect.height > 20 {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let label = rect.height > 39 ? item.name + "\n" + bytes(item.size(logical)) : item.name
        (label as NSString).draw(
          in: rect.insetBy(dx: 6, dy: 3),
          withAttributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .paragraphStyle: style,
          ])
      }
    }
    paint(visible, bounds)
  }
  override func mouseDown(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    if let tile = tiles.first(where: { $0.1.contains(p) }), rows.indices.contains(tile.0) {
      choose?(tile.0, event.clickCount == 2)
    }
  }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate
{
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
  let table = LocationsTable(), map = MapView(), search = NSSearchField()
  let scope = NSTextField(labelWithString: ""), status = NSTextField(labelWithString: "")
  let location = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
  let metric = NSSegmentedControl(
    labels: ["Allocated", "Logical"], trackingMode: .selectOne, target: nil, action: nil)
  let mode = NSSegmentedControl(
    labels: ["Children", "Top files"], trackingMode: .selectOne, target: nil, action: nil)
  lazy var startButton = button("Scan", #selector(start))
  lazy var cancelButton = button("Cancel", #selector(cancel))
  lazy var pick = button("Choose folder…", #selector(choose))
  lazy var startup = button("Startup disk", #selector(reset))
  lazy var up = button("↑ Up", #selector(ascend))
  lazy var more = button("More", #selector(showMore))
  lazy var errors = button("Errors", #selector(showErrors))
  lazy var revealButton = button("Reveal in Finder", #selector(reveal))
  let smoke = CommandLine.arguments.dropFirst().first == "--smoke-test"
  let explorer = NSStackView(), suggestions = NSStackView()
  lazy var access = makeAccess()
  let coverage = NSTextField(labelWithString: "")
  lazy var accessButton = button("Access…", #selector(revisit))
  var scan: Scan?, page: Page?, timer: Timer?
  var current = 0, version = 0, limit = 200
  var querying = false, stopping = false
  var notice: String?
  let tabs = NSSegmentedControl(
    labels: Marker.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
  let queries = DispatchQueue(label: "DiskScope.view", qos: .userInitiated)
  var selected: Row? {
    guard let rows = page?.rows, rows.indices.contains(table.selectedRow) else { return nil }
    return rows[table.selectedRow]
  }

  func button(_ title: String, _ action: Selector) -> NSButton {
    NSButton(title: title, target: self, action: action)
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    let app = NSMenu()
    let edit = NSMenu(title: "Edit")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app
    app.addItem(
      withTitle: "About DiskScope",
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(withTitle: "Access…", action: #selector(revisit), keyEquivalent: ",").target = self
    app.addItem(.separator())
    app.addItem(
      withTitle: "Quit DiskScope", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
    for (title, key, action) in [
      ("Copy", "c", "copy:"), ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:"),
    ] {
      edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
    }
    NSApp.mainMenu = menu
    window.title = "DiskScope"
    window.minSize = NSSize(width: 930, height: 670)
    window.isReleasedWhenClosed = false
    let stack = explorer
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

    func line(_ views: NSView...) { stack.addArrangedSubview(NSStackView(views: views)) }
    func full(_ view: NSView) {
      stack.addArrangedSubview(view)
      view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
    }
    for field in [coverage, scope, status, location, detail] {
      field.lineBreakMode = .byTruncatingMiddle
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.isSelectable = true
    }
    scope.font = .systemFont(ofSize: 15, weight: .semibold)
    status.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    for toggle in [metric, mode, tabs] {
      toggle.selectedSegment = 0
      toggle.target = self
      toggle.action = #selector(change)
    }
    search.placeholderString = "Filter by name"
    search.delegate = self
    search.widthAnchor.constraint(equalToConstant: 170).isActive = true
    line(accessButton, startup, pick, startButton, cancelButton, metric, errors)
    for (index, choice) in Self.choices.enumerated() {
      let item = button(choice.0 + "…", #selector(choose))
      item.tag = index
      suggestions.addArrangedSubview(item)
    }
    stack.addArrangedSubview(suggestions)
    full(coverage)
    full(scope)
    full(status)
    line(
      up, mode, search, more,
      NSTextField(labelWithString: "Map: largest 100 shown • indigo folders / teal files"))
    full(location)
    full(map)
    map.heightAnchor.constraint(equalToConstant: 144).isActive = true
    map.choose = { [weak self] index, drill in
      self?.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      self?.table.scrollRowToVisible(index)
      if drill { self?.openDirectory() }
    }
    for (name, width) in [
      ("Name", 400), ("Allocated", 120), ("Logical", 120), ("Items", 85), ("Status", 190),
    ] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
      column.title = name
      column.width = CGFloat(width)
      column.resizingMask =
        name == "Name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      table.addTableColumn(column)
    }
    line(tabs)
    table.makeMenu = { [weak self] in self?.locationMenu() }
    table.delegate = self
    table.dataSource = self
    table.target = self
    table.doubleAction = #selector(openDirectory)
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 24
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = table
    scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
    full(scroll)
    full(detail)
    func tagButton(_ marker: Marker) -> NSButton {
      let title = marker == .delete ? "Tag for Delete" : marker.title
      let control = button(marker == .none ? "Clear Tag" : title, #selector(mark(_:)))
      control.tag = marker.rawValue
      return control
    }
    line(
      revealButton, button("Copy path", #selector(copyPath)), tagButton(.keep),
      tagButton(.reviewLater), tagButton(.delete), tagButton(.none))
    let note = NSTextField(
      wrappingLabelWithString:
        "Scanning is read-only • Links, child mounts and cloud-only folders excluded. Allocations can share blocks and are not savings.\nmacOS enforces access as you scan. Changing scope or starting a scan clears results and tags."
    )
    note.font = .systemFont(ofSize: 12)
    note.textColor = .secondaryLabelColor
    full(note)
    if access.setup { welcome() } else { showExplorer() }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if smoke { runSmokeTest() }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  @objc func reset() {
    guard available, !access.setup, access.route == .startup else { return }
    access.reset()
    clear()
  }
  func clear() {
    version += 1
    scan = nil
    page = nil
    notice = nil
    tabs.selectedSegment = 0
    updateTabs()
    table.reloadData()
    map.rows = []
    map.needsDisplay = true
    switch access.scope {
    case .startup: scope.stringValue = "Startup disk — Data + System"
    case .folder(let path, _):
      scope.stringValue =
        (access.route == .limited ? "Limited — " : "") + "Selected folder only: " + path
    case nil: scope.stringValue = "Limited — selected folder only"
    }
    coverage.stringValue =
      access.scope == nil
      ? "Choose one folder to scan. Everything outside it is excluded."
      : "Ready • Press Scan to begin"
    status.stringValue = access.message
    location.stringValue = "Double-click a directory to explore its contents."
    controls(false)
    selection()
  }
  func controls(_ busy: Bool) {
    for b in [startButton, pick, startup] { b.isEnabled = !busy }
    startButton.isEnabled = !busy && access.scope != nil
    accessButton.isEnabled = !busy
    for case let item as NSButton in suggestions.arrangedSubviews { item.isEnabled = !busy }
    cancelButton.isEnabled = busy && !stopping
    let all = tabs.selectedSegment == 0
    mode.isEnabled = all
    search.isEnabled = all
    mode.setEnabled(!busy && page != nil, forSegment: 1)
    up.isEnabled = all && page != nil && current != scan?.root
    more.isEnabled = all && (page?.matches ?? 0) > limit
    errors.isEnabled = (page?.stats.errors ?? 0) > 0
  }
  @objc func start() {
    guard available, !access.setup, access.scope != nil else { return }
    Task {
      guard let target = await access.authorizeScan() else {
        if access.setup { welcome() } else if access.scope == nil { folderFailure() }
        return
      }
      beginScan(target)
    }
  }

  private func beginScan(_ target: Scope) {
    clear()
    stopping = false
    let job = Scan(authorized: target)
    scan = job
    current = job.root
    controls(true)
    coverage.stringValue = "Scanning…"
    timer = Timer.scheduledTimer(
      timeInterval: 0.3, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
    navigate(current)
  }
  @objc func cancel() {
    guard let scan else { return }
    stopping = true
    coverage.stringValue = "Stopping…"
    cancelButton.isEnabled = false
    DispatchQueue.global().async { scan.cancel() }
  }
  func navigate(_ id: Int) {
    tabs.selectedSegment = 0
    current = id
    mode.selectedSegment = 0
    search.stringValue = ""
    change()
  }
  @objc func ascend() { if let page { navigate(page.folder.parent) } }
  @objc func openDirectory() {
    if let row = selected, row.directory && !row.restricted { navigate(row.id) }
  }
  func controlTextDidChange(_ obj: Notification) { change() }
  @objc func change() {
    limit = 200
    version += 1
    refresh()
  }
  @objc func showMore() {
    limit += 200
    version += 1
    refresh()
  }
  @objc func refresh() {
    guard !querying, let scan else { return }
    querying = true
    let id = current
    let generation = version
    let size = metric.selectedSegment == 1
    let files = mode.selectedSegment == 1
    let count = limit
    let tab = Marker(rawValue: tabs.selectedSegment) ?? .none
    let text = search.stringValue
    queries.async {
      let view = scan.page(id, logical: size, limit: count, files: files, filter: text, tab: tab)
      DispatchQueue.main.async {
        self.querying = false
        guard generation == self.version else {
          self.refresh()
          return
        }
        self.display(view, size)
      }
    }
  }
  func display(_ view: Page, _ logical: Bool) {
    let old = selected?.id
    page = view
    current = view.folder.id
    updateTabs()
    let s = view.stats
    if s.done {
      timer?.invalidate()
      timer = nil
    }
    controls(!s.done)
    let state =
      s.done
      ? (s.cancelled ? "Cancelled • partial" : s.partial ? "Incomplete" : "Finished")
      : (stopping ? "Stopping…" : "Scanning • provisional")
    coverage.stringValue =
      "\(state)   \(s.entries.formatted()) entries • \(s.pending) pending • \(String(format:"%.1f",s.seconds)) s • \(s.errors) errors (\(s.denied) denied) • \(s.skipped) skipped • \(s.approximate) stat estimates"
    location.stringValue =
      "\(view.folder.path.isEmpty ? "Startup disk" : view.folder.path)   —   \(bytes(view.folder.size(logical)))   •   \(view.rows.count) of \(view.matches)"
    status.stringValue = access.message
    if let notice {
      status.stringValue = notice
      self.notice = nil
    }
    if view.tab != .none {
      location.stringValue = "\(view.tab.title) across this scan • \(view.matches) locations"
    }
    table.tableColumns.first?.title = view.tab == .none ? "Name" : "Path"
    table.reloadData()
    if let index = view.rows.firstIndex(where: { $0.id == old }) {
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    } else {
      table.deselectAll(nil)
    }
    map.rows = view.rows
    map.logical = logical
    selection()
  }
  func numberOfRows(in tableView: NSTableView) -> Int { page?.rows.count ?? 0 }
  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int)
    -> NSView?
  {
    guard let row = page?.rows[index], let key = column?.identifier else { return nil }
    let label =
      table.makeView(withIdentifier: key, owner: self) as? NSTextField
      ?? NSTextField(labelWithString: "")
    label.identifier = key
    label.lineBreakMode = .byTruncatingMiddle
    label.toolTip = row.path
    switch key.rawValue {
    case "Allocated": label.stringValue = bytes(row.allocated)
    case "Logical": label.stringValue = bytes(row.logical)
    case "Items": label.stringValue = row.directory ? row.count.formatted() : "—"
    case "Status":
      label.stringValue = [
        page?.markers[row.id]?.title, row.partial ? "Incomplete" : nil,
        row.shared ? "Shared • not charged" : nil,
        row.restricted ? "Excluded / limited" : nil,
      ].compactMap { $0 }.joined(separator: " • ")
    default:
      label.stringValue =
        (row.directory ? "▸  " : "    ") + (page?.tab == Marker.none ? row.name : row.path)
    }
    return label
  }
  func tableViewSelectionDidChange(_ notification: Notification) { selection() }
  func selection() {
    let row = selected
    map.selected = row?.id
    revealButton.isEnabled = row?.restricted == false
    detail.stringValue =
      row.map { item in
        let date = Date(timeIntervalSince1970: Double(item.modified)).formatted()
        return
          "\(item.path)   •   \(date)   •   \(bytes(item.allocated)) allocated / \(bytes(item.logical)) logical"
      }
      ?? "Select an item • Tags last until the next scan. Delete is a tag only; right-click to move to Trash."
  }
  @objc func mark(_ sender: NSButton) {
    applyTag(sender.tag)
  }
  @objc func copyPath() {
    guard let row = selected else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(row.path, forType: .string)
  }
  @objc func reveal() {
    guard let row = selected else { return }
    let generation = version
    Thread.detachNewThread {
      let url = row.validatedURL()
      DispatchQueue.main.async {
        guard self.version == generation, self.selected?.id == row.id else { return }
        if let url {
          NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
          self.alert(
            "Cannot verify item", "The path changed or is inaccessible. Rescan before revealing.")
        }
      }
    }
  }
  func alert(_ title: String, _ message: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.runModal()
  }
  @objc func showErrors() {
    guard let s = page?.stats else { return }
    alert("\(s.errors) errors • \(s.denied) denied", s.samples.prefix(10).joined(separator: "\n"))
  }
}
let app = NSApplication.shared
let controller = Controller()
app.setActivationPolicy(.regular)
app.delegate = controller
app.run()
