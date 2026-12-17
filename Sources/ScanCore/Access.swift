import DarwinWalk
import Foundation

package struct DirectoryID: Equatable, Sendable {
  let inode: UInt64
  let device: Int32
}

package enum Reading: Equatable, Sendable {
  case readable(DirectoryID)
  case blocked, undetermined

  static func failure(_ error: Int32) -> Self {
    error == EPERM || error == EACCES ? .blocked : .undetermined
  }

  // Call on a dedicated thread: materialization policy is thread-local.
  package static func directory(_ path: String) -> Self {
    guard dw_policy() == 0, !path.utf8.contains(0) else { return .undetermined }
    var stream: OpaquePointer?
    var inode: UInt64 = 0
    var device: Int32 = 0
    let error = dw_open(Array(path.utf8) + [0], 0, 0, 0, &stream, &inode, &device)
    guard error == 0 else { return failure(error) }
    defer { dw_close(stream) }
    guard inode != 0 else { return .undetermined }
    var entry = DWEntry()
    let result = dw_next(stream, &entry)
    guard result >= 0 else { return failure(-result) }
    guard entry.error == 0 else { return failure(entry.error) }
    return .readable(DirectoryID(inode: inode, device: device))
  }
}

package enum Route: String { case unset, settings, startup, startupAnyway, limited }
package enum Scope: Equatable, Sendable {
  case startup
  case folder(String, DirectoryID)
}

package enum Request: Equatable, Sendable {
  case protectedLocation
  case folder(String)
}

// All state transitions run on MainActor. A pending check can be invalidated
// by revisiting setup; only the current generation can issue a scan ticket.
@MainActor
package final class AccessFlow {
  package private(set) var route: Route
  package private(set) var scope: Scope?
  package private(set) var setup: Bool
  package private(set) var busy = false
  package private(set) var message = ""
  package private(set) var canStartAnyway = false
  private static let unverified =
    "DiskScope cannot verify Full Disk Access. macOS will enforce access during scanning. Results may be incomplete."
  private var generation = 0
  private let save: (String) -> Void
  private let open: () -> Bool
  private let probe: (Request) async -> Reading

  package init(
    saved: String?, save: @escaping (String) -> Void,
    open: @escaping () -> Bool, probe: @escaping (Request) async -> Reading
  ) {
    route = saved.flatMap(Route.init) ?? .unset
    setup = route != .limited && route != .startupAnyway
    if route == .startupAnyway {
      scope = .startup
      message = Self.unverified
    }
    self.save = save
    self.open = open
    self.probe = probe
  }

  private func change(_ next: Route) {
    route = next
    save(next.rawValue)
  }

  package func revisit() {
    generation += 1
    canStartAnyway = false
    busy = false
    setup = true
    scope = nil
    message = ""
  }

  package func settings() {
    revisit()
    change(.settings)
    message =
      open()
      ? "After changing access, quit and reopen DiskScope."
      : "Couldn’t open Settings. Follow the manual steps below."
  }

  package func limited() {
    revisit()
    change(.limited)
    setup = false
  }

  package func startAnyway() {
    guard setup, !busy, canStartAnyway else { return }
    canStartAnyway = false
    change(.startupAnyway)
    setup = false
    scope = .startup
    message = Self.unverified
  }

  private func read(_ request: Request) async -> Reading? {
    let token = generation
    busy = true
    let value = await probe(request)
    guard token == generation else { return nil }
    busy = false
    return value
  }

  @discardableResult
  package func check() async -> Bool {
    guard !busy, setup || scope == .startup,
      let result = await read(.protectedLocation)
    else { return false }
    canStartAnyway = false
    switch result {
    case .readable:
      message = "Protected location readable. Full Disk Access appears available."
      change(.startup)
      setup = false
      scope = .startup
      return true
    case .blocked, .undetermined:
      let reason = result == .blocked ? "Protected location inaccessible. " : ""
      message = reason + Self.unverified
      canStartAnyway = true
    }
    setup = true
    scope = nil
    return false
  }

  package func choose(_ picker: () async -> URL?) async -> Bool {
    guard route == .limited, !setup, !busy else { return false }
    let token = generation
    busy = true
    let url = await picker()
    guard token == generation else { return false }
    busy = false
    message = ""
    guard let url else { return false }
    let path = url.path
    let parts = path.lowercased().split(separator: "/").filter { $0 != "." }
    guard url.isFileURL, (url.host ?? "").isEmpty, !parts.isEmpty,
      !parts.contains(".."), parts.joined(separator: "/") != "system/volumes/data"
    else {
      message = "Unavailable — choose a local folder below the disk root."
      return false
    }
    guard let result = await read(.folder(path)) else { return false }
    guard case .readable(let id) = result else {
      message = result == .blocked ? "Access blocked: \(path)" : "Unavailable: \(path)"
      return false
    }
    scope = .folder(path, id)
    message = "Readable now: \(path)"
    return true
  }

  package func authorizeScan() async -> Scope? {
    guard !setup, !busy, let scope else { return nil }
    switch scope {
    case .startup:
      if route == .startupAnyway { return .startup }
      guard route == .startup, await check() else { return nil }
      return .startup
    case .folder(let path, let expected):
      guard let result = await read(.folder(path)) else { return nil }
      guard result == .readable(expected) else {
        message =
          result == .blocked ? "Access blocked: \(path)" : "Unavailable or replaced: \(path)"
        self.scope = nil
        return nil
      }
      return scope
    }
  }
}
