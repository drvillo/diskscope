import AppKit

// Opt-in local integration check; run from the repository after packaging.
extension Controller {
  func runSmokeTest() {
    startAnyway()
    start()
    guard access.setup, scan == nil, window.contentView !== explorer else { exit(10) }
    Task {
      guard await !access.check(), access.canStartAnyway else { exit(13) }
      welcome()
      startAnyway()
      guard access.scope == .startup, startButton.isEnabled, pick.isHidden,
        suggestions.isHidden, scan == nil, window.contentView === explorer
      else { exit(14) }
      revisit()
      limited()
      smokeLimited()
    }
  }

  private func smokeLimited() {
    start()
    guard !startButton.isEnabled, scan == nil, access.scope == nil else { exit(12) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(2) }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.beginSheetModal(for: window) { response in
      guard response == .cancel, self.window.isVisible, self.table.visibleRect.height > 50 else {
        exit(3)
      }
      Task { @MainActor in
        let path = FileManager.default.currentDirectoryPath + "/Sources"
        guard await self.access.choose({ URL(fileURLWithPath: path, isDirectory: true) }) else {
          exit(11)
        }
        self.clear()
        self.start()
        self.checkScan(drilled: false)
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      guard panel.isVisible else { exit(4) }
      panel.cancel(nil)
    }
  }

  private func checkScan(drilled: Bool) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
      guard let page = self.page, page.stats.done, page.folder.id == self.current else {
        self.checkScan(drilled: drilled)
        return
      }
      guard !page.stats.partial, self.table.numberOfRows > 0, self.map.bounds.width > 100 else {
        exit(5)
      }
      if drilled {
        self.tabs.selectedSegment = 3
        self.change()
        self.checkTags()
      } else {
        self.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        guard self.table.contextMenu(at: -1) == nil,
          let menu = self.table.contextMenu(at: 0), self.table.selectedRow == 0,
          let tag = menu.item(withTitle: "Tag for Delete"),
          menu.item(withTitle: "Move to Trash Now…") != nil
        else { exit(7) }
        self.tagItem(tag)
        guard self.scan?.page(self.current, tab: .delete).rows.first?.id == self.selected?.id
        else { exit(8) }
        guard self.selected?.directory == true else { exit(6) }
        self.openDirectory()
        self.checkScan(drilled: true)
      }
    }
  }

  private func checkTags() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
      guard self.page?.tab == .delete else {
        self.checkTags()
        return
      }
      guard self.table.numberOfRows == 1, self.map.rows.count == 1,
        self.table.tableColumns.first?.title == "Path",
        self.map.rows.first?.id == self.current
      else { exit(9) }
      print(
        "PASS startup choice (idle), limited mode, window, panel, scan, table, map bounds, drill-down, context targeting, global tags; active=\(NSApp.isActive)"
      )
      NSApp.terminate(nil)
    }
  }
}
