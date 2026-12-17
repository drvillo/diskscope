import AppKit
import ScanCore

extension Marker {
  var title: String {
    switch self {
    case .none: "All"
    case .reviewLater: "Review Later"
    case .keep: "Keep"
    case .delete: "Delete"
    }
  }
}

final class LocationsTable: NSTableView {
  var makeMenu: (() -> NSMenu?)?

  override func menu(for event: NSEvent) -> NSMenu? {
    contextMenu(at: row(at: convert(event.locationInWindow, from: nil)))
  }

  func contextMenu(at index: Int) -> NSMenu? {
    guard (0..<numberOfRows).contains(index) else { return nil }
    selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    guard selectedRow == index else { return nil }
    return makeMenu?()
  }
}

extension Controller {
  func updateTabs() {
    let markers = page?.markers.values
    for marker in Marker.allCases where marker != .none {
      let count = markers?.count(where: { $0 == marker }) ?? 0
      tabs.setLabel("\(marker.title) (\(count))", forSegment: marker.rawValue)
    }
  }

  func locationMenu() -> NSMenu? {
    guard let row = selected, let page else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    func item(_ title: String, _ action: Selector) -> NSMenuItem {
      let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      entry.target = self
      entry.representedObject = row.id
      return entry
    }
    for (marker, title) in [
      (Marker.reviewLater, "Tag as Review Later"), (.keep, "Tag as Keep"),
      (.delete, "Tag for Delete"), (.none, "Clear Tag"),
    ] {
      let entry = item(title, #selector(tagItem(_:)))
      entry.tag = marker.rawValue
      entry.isEnabled = (page.markers[row.id] ?? .none) != marker
    }
    menu.addItem(.separator())
    item("Reveal in Finder", #selector(revealItem(_:))).isEnabled = !row.restricted
    item("Move to Trash Now…", #selector(trashItem(_:))).isEnabled =
      row.canTrash(page.stats) && row.validatedURL() != nil
    return menu
  }

  @objc func revealItem(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? Int, selected?.id == id else { return }
    reveal()
  }

  @objc func tagItem(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? Int, selected?.id == id else { return }
    applyTag(sender.tag)
  }

  func applyTag(_ raw: Int) {
    guard let row = selected, let marker = Marker(rawValue: raw) else { return }
    scan?.mark(row.id, as: marker)
    version += 1
    refresh()
  }

  @objc func trashItem(_ sender: NSMenuItem) {
    guard available, !access.setup, let id = sender.representedObject as? Int, let row = selected,
      row.id == id,
      let scan, let page, row.canTrash(page.stats)
    else { return }
    let prompt = NSAlert()
    prompt.alertStyle = .warning
    prompt.messageText = "Move “\(row.name)” to Trash?"
    prompt.informativeText =
      "\(row.path)\n\(bytes(row.allocated)) allocated • \(bytes(row.logical)) logical (scan sizes)\n\n"
      + (row.directory
        ? "This folder and all its contents (including unscanned items and any marked Keep)"
        : "This file")
      + " will be moved to Trash."
    prompt.addButton(withTitle: "Cancel")
    prompt.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
    guard prompt.runModal() == .alertSecondButtonReturn else {
      status.stringValue = "Move to Trash cancelled"
      return
    }

    // Keep navigation and rescans out of the transaction without blocking AppKit.
    let progress = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 280, height: 64),
      styleMask: [.titled], backing: .buffered, defer: false)
    progress.title = "Moving to Trash…"
    let bar = NSProgressIndicator(frame: NSRect(x: 20, y: 20, width: 240, height: 24))
    bar.startAnimation(nil)
    progress.contentView?.addSubview(bar)
    window.beginSheet(progress)
    version += 1
    queries.async {
      let result = Result { try scan.moveToTrash(row, using: NativeTrash()) }
      DispatchQueue.main.async {
        self.window.endSheet(progress)
        switch result {
        case .success:
          self.notice = "Moved to Trash: \(row.name)"
          self.refresh()
        case .failure(let error):
          self.alert("Could not move to Trash", error.localizedDescription)
        }
      }
    }
  }
}
