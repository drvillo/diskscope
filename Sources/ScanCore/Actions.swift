import Foundation

public enum Marker: Int, CaseIterable, Sendable {
  case none, reviewLater, keep, delete
}

public protocol TrashService {
  func moveToTrash(_ url: URL) throws
}

public struct NativeTrash: TrashService {
  public init() {}
  public func moveToTrash(_ url: URL) throws {
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
  }
}

enum TrashError: LocalizedError {
  case unavailable
  var errorDescription: String? {
    "This item is protected, incomplete, inaccessible or changed. Check the path and rescan."
  }
}

enum TrashPolicy {
  static func allows(_ path: String) -> Bool {
    guard path.hasPrefix("/"),
      !path.unicodeScalars.contains(where: {
        CharacterSet.controlCharacters.contains($0)
      })
    else { return false }
    var parts = path.lowercased().dropFirst().split(
      separator: "/", omittingEmptySubsequences: false)
    guard !parts.contains(where: { ["", ".", "..", ".trash", ".trashes"].contains($0) })
    else { return false }
    if parts.starts(with: ["system", "volumes", "data"]) { parts.removeFirst(3) }
    // Never target a home, a volume, a system tree or a volume's housekeeping files.
    switch parts.first {
    case "users":
      return parts.count >= 3 && !(parts.count == 3 && parts.last == "library")
    case "volumes":
      guard parts.count >= 3 else { return false }
      let top = parts.dropFirst(2).first!
      return !top.hasPrefix(".")
        && ![
          "system", "library", "private", "usr", "users",
          "applications", "bin", "sbin", "dev", "volumes", "backups.backupdb",
        ].contains(top)
    default: return false
    }
  }
}
