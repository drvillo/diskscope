import AppKit

// Opt-in local integration check; run from the repository after packaging.
extension Controller {
  func runSmokeTest() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(2) }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.beginSheetModal(for: window) { response in
      guard response == .cancel, self.window.isVisible, self.table.visibleRect.height > 50 else {
        exit(3)
      }
      self.folder = FileManager.default.currentDirectoryPath + "/Sources"
      self.start()
      self.checkScan(drilled: false)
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
        print("PASS window, panel, scan, table, map bounds, drill-down; active=\(NSApp.isActive)")
        NSApp.terminate(nil)
      } else {
        self.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        guard self.selected?.directory == true else { exit(6) }
        self.openDirectory()
        self.checkScan(drilled: true)
      }
    }
  }
}
