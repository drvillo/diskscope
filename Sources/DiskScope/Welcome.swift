import AppKit
import ScanCore

private let routeKey = "accessRoute.v1"

// Only add versions after a silent, discriminating Finder test (see release plan).
// For disposable-account qualification build with -DQUALIFY_MAIL, never for distribution.
private var canCheck: Bool {
  #if !QUALIFY_MAIL
    let qualified: Set<String> = []
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return qualified.contains("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
  #else
    return true
  #endif
}

private func protectedCheck() -> Reading {
  guard canCheck else { return .undetermined }
  return .directory(NSHomeDirectory() + "/Library/Mail")
}

extension Controller {
  func makeAccess() -> AccessFlow {
    let prefs: UserDefaults? = smoke ? nil : .standard
    return AccessFlow(
      saved: prefs?.string(forKey: routeKey),
      save: { prefs?.set($0, forKey: routeKey) },
      open: { [smoke] in
        !smoke
          && NSWorkspace.shared.open(
            URL(
              string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
      },
      probe: { [smoke] request in
        await withCheckedContinuation { result in
          Thread.detachNewThread {
            switch request {
            case .protectedLocation:
              result.resume(returning: smoke ? .undetermined : protectedCheck())
            case .folder(let path): result.resume(returning: .directory(path))
            }
          }
        }
      })
  }

  var available: Bool {
    !access.busy && timer == nil && window.attachedSheet == nil && NSApp.modalWindow == nil
  }

  @objc func revisit() {
    guard available else { return }
    access.revisit()
    welcome()
  }

  func welcome() {
    let intro = access.route == .unset
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.spacing = 14
    stack.edgeInsets = NSEdgeInsets(top: 18, left: 24, bottom: 18, right: 24)
    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.heightAnchor.constraint(equalToConstant: 80).isActive = true
    icon.widthAnchor.constraint(equalToConstant: 80).isActive = true
    icon.setAccessibilityLabel("DiskScope")
    stack.addArrangedSubview(icon)
    func label(_ text: String, size: CGFloat = 14, bold: Bool = false) {
      let line = NSTextField(wrappingLabelWithString: text)
      line.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
      line.alignment = .center
      line.preferredMaxLayoutWidth = 540
      line.widthAnchor.constraint(equalToConstant: 540).isActive = true
      line.isSelectable = true
      stack.addArrangedSubview(line)
    }
    label(intro ? "Find what’s using your disk" : "DiskScope access", size: 23, bold: true)
    if intro {
      label(
        "DiskScope shows large files and folders by size. Scans read names, paths, dates and sizes — not file contents. Scanning changes nothing. Moving an item to Trash requires your confirmation."
      )
    }
    label(
      "Full Disk Access helps DiskScope see more of your startup disk. Check Access tests protected directory metadata where supported, not a grant. Some locations may still be inaccessible."
    )
    if !access.message.isEmpty { label(access.message, bold: true) }
    let primary = button("Open Full Disk Access Settings", #selector(settings))
    primary.keyEquivalent = "\r"
    stack.addArrangedSubview(primary)
    stack.addArrangedSubview(
      NSStackView(views: [
        button("Check Access", #selector(check)),
        button("Use Limited Mode", #selector(limited)),
      ]))
    if access.canStartAnyway {
      stack.addArrangedSubview(button("Start Startup Scan Anyway", #selector(startAnyway)))
      label(
        "DiskScope will remember this choice. Press Scan in the next window to begin.", size: 13)
    }
    label("System Settings → Privacy & Security → Full Disk Access", bold: true)
    label(
      "Enable DiskScope or click + and select this copy. Authenticate if asked.\n"
        + Bundle.main.bundleURL.path, size: 13)
    label(
      "Choose Quit & Reopen if offered, or quit and reopen this copy. Then click Check Access. Quitting or changing scope clears results and tags.",
      size: 13)
    present(stack, size: NSSize(width: 600, height: max(540, stack.fittingSize.height + 16)))
  }

  private func present(_ view: NSView, size: NSSize) {
    window.minSize = .zero
    window.contentView = view
    window.setContentSize(size)
    window.minSize = window.frame.size
    window.center()
  }

  @objc func settings() {
    guard available, access.setup else { return }
    access.settings()
    welcome()
  }

  @objc func check() {
    guard available, access.setup else { return }
    Task {
      if await access.check() { showExplorer() } else { welcome() }
    }
  }

  @objc func startAnyway() {
    guard available, access.canStartAnyway else { return }
    access.startAnyway()
    showExplorer()
  }

  @objc func limited() {
    guard available, access.setup else { return }
    access.limited()
    showExplorer()
  }

  func showExplorer() {
    let limited = access.route == .limited
    suggestions.isHidden = !limited
    pick.isHidden = !limited
    clear()
    present(explorer, size: NSSize(width: 1040, height: 760))
    window.minSize = NSSize(width: 930, height: 670)
  }

  static let choices: [(String, FileManager.SearchPathDirectory)] = [
    ("Documents", .documentDirectory), ("Music", .musicDirectory),
    ("Desktop", .desktopDirectory), ("Downloads", .downloadsDirectory),
    ("Pictures", .picturesDirectory), ("Movies", .moviesDirectory),
  ]

  @objc func choose(_ sender: NSButton) {
    guard available, !access.setup else { return }
    guard access.route == .limited else { return }
    Task {
      let accepted = await access.choose {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose one folder. A new selection clears previous results and tags."
        if sender !== self.pick {
          panel.directoryURL =
            FileManager.default.urls(
              for: Self.choices[sender.tag].1, in: .userDomainMask
            ).first
        }
        let response = await panel.beginSheetModal(for: self.window)
        return response == .OK ? panel.url : nil
      }
      if accepted {
        clear()
      } else if !access.message.isEmpty {
        folderFailure()
      }
    }
  }

  func folderFailure() {
    controls(false)
    status.stringValue = access.message
    alert(
      access.message,
      "Choose again, check Privacy & Security → Files & Folders if listed, or revisit Access…")
  }
}
