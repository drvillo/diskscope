import DarwinWalk
import Foundation
import Testing

@testable import ScanCore

private func fixture(
  in base: URL = FileManager.default.temporaryDirectory, _ test: (String) throws -> Void
) throws {
  let dir = base.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let path = try #require(realpath(dir.path, nil))
  defer { free(path) }
  try test(String(cString: path))
}

@Test func accounting() throws {
  try fixture { root in
    let fm = FileManager.default
    for dir in ["a", "z"] {
      try fm.createDirectory(atPath: root + "/" + dir, withIntermediateDirectories: false)
    }
    let source = root + "/z/file"
    try Data(repeating: 1, count: 6000).write(to: URL(fileURLWithPath: source))
    try fm.linkItem(atPath: source, toPath: root + "/a/.alias")
    try fm.linkItem(atPath: source, toPath: root + "/a/other")
    try fm.createSymbolicLink(atPath: root + "/loop", withDestinationPath: root)
    let sparse = root + "/sparse"
    try Data().write(to: URL(fileURLWithPath: sparse))
    #expect(truncate(sparse, 1 << 30) == 0)
    var a = stat()
    var b = stat()
    #expect(lstat(source, &a) == 0)
    #expect(lstat(sparse, &b) == 0)
    for workers in [1, 2, 4, 8] {
      for fallback in [false, true] {
        let scan = Scan(folder: root, workers: workers, fallback: fallback)
        let s = scan.wait()
        #expect(!s.partial)
        #expect(s.uniqueFiles == 2)
        #expect(s.entries == 7)
        #expect(s.skipped == 1)
        #expect(s.fallback == (fallback ? 3 : 0))
        let page = scan.page(scan.root)
        #expect(page.folder.count == 7)
        #expect(page.folder.logical == 6000 + (1 << 30))
        #expect(page.folder.allocated == UInt64(a.st_blocks + b.st_blocks) * 512)
        #expect(page.rows.first?.name == "a")
        #expect(page.rows.first?.logical == 6000)
        let files = scan.page(scan.root, logical: true, files: true)
        #expect(files.rows.map(\.name) == ["sparse", ".alias", "other", "file"])
        #expect(files.rows.map(\.shared) == [false, false, true, true])
        #expect(files.rows.last?.logical == 6000)
        #expect(scan.page(scan.root, filter: "loop").rows.first?.restricted == true)
      }
    }
  }
}

@Test func identityAndSymlinks() throws {
  try fixture { root in
    let path = root + "/file"
    try Data([42]).write(to: URL(fileURLWithPath: path))
    let scan = Scan(folder: root)
    #expect(scan.wait().done)
    let row = try #require(scan.page(scan.root).rows.first)
    #expect(row.validatedURL()?.path == path)
    try FileManager.default.moveItem(atPath: path, toPath: path + "2")
    try Data().write(to: URL(fileURLWithPath: path))
    #expect(row.validatedURL() == nil)
    try FileManager.default.createSymbolicLink(atPath: root + "/alias", withDestinationPath: root)
    for path in [root + "/alias", root + "/absent", root + "/alias/alias"] {
      let failed = Scan(folder: path)
      #expect(failed.wait().errors == 1)
      #expect(failed.page(failed.root).folder.partial)
      #expect(failed.wait().entries == 0)
    }
  }
}

@Test func denied() throws {
  try fixture { root in
    let child = root + "/blocked"
    #expect(mkdir(child, 0) == 0)
    defer { chmod(child, 0o700) }
    let scan = Scan(folder: root)
    #expect(scan.wait().denied == 1)
    #expect(scan.page(scan.root).folder.partial)
    #expect(scan.wait().samples.first?.contains("blocked") == true)
  }
}

@Test func cancel() throws {
  try fixture { root in
    for i in 0..<500 { #expect(mkdir(root + "/\(i)", 0o700) == 0) }
    for workers in [1, 4, 8] {
      let scan = Scan(folder: root, workers: workers)
      scan.cancel()
      let status = scan.wait()
      #expect(status.cancelled && status.done)
      #expect(scan.page(scan.root).stats.partial)
    }
  }
}

@Test func packedRecords() {
  // ATTR_CMN_ERROR followed by NAME; offset relative to the reference.
  let words: [UInt32] = [40, 0x2000_0001, 0, 0, 0, 0, 13, 8, 2, 120]
  let valid = words.withUnsafeBytes { Array($0) }
  func decode(_ bytes: [UInt8]) -> Int32 {
    var entry = DWEntry()
    return ([0] + bytes).withUnsafeBufferPointer {
      dw_decode($0.baseAddress! + 1, bytes.count, &entry)
    }
  }
  #expect(decode(valid) == 40)
  for n in 0..<valid.count { #expect(decode(Array(valid.prefix(n))) < 0) }
  for (offset, value) in [(0, 39), (28, 0), (31, 255), (32, 30), (36, 47), (37, 1), (8, 1)] {
    var invalid = valid
    invalid[offset] = UInt8(value)
    #expect(decode(invalid) < 0)
  }
}

@Test func deepPath() throws {
  try fixture { root in
    let part = String(repeating: "d", count: 160)
    var fd = open(root, O_DIRECTORY | O_RDONLY)
    defer { close(fd) }
    for _ in 0..<8 {
      try #require(mkdirat(fd, part, 0o700) == 0)
      let next = openat(fd, part, O_DIRECTORY | O_RDONLY)
      try #require(next >= 0)
      close(fd)
      fd = next
    }
    let scan = Scan(folder: root)
    let s = scan.wait()
    #expect(!s.partial && s.entries == 8)
  }
}

private final class FakeTrash: TrashService {
  var paths = [String]()
  var fail = false
  func moveToTrash(_ url: URL) throws {
    paths.append(url.path)
    if fail { throw CocoaError(.fileWriteNoPermission) }
  }
}

@Test func globalTagsAndTrash() throws {
  try fixture(in: URL.cachesDirectory) { root in
    let fm = FileManager.default
    let folder = root + "/a"
    try fm.createDirectory(atPath: folder, withIntermediateDirectories: false)
    try Data([1, 2]).write(to: URL(fileURLWithPath: folder + "/file"))
    try Data([3]).write(to: URL(fileURLWithPath: folder + "/only"))
    try fm.linkItem(atPath: folder + "/file", toPath: root + "/file")
    let scan = Scan(folder: root)
    let stats = scan.wait()
    let page = scan.page(scan.root)
    let a = try #require(page.rows.first(where: { $0.directory }))
    let alias = try #require(page.rows.first(where: { !$0.directory }))
    let child = try #require(scan.page(a.id).rows.first(where: { $0.name == "file" }))
    scan.mark(a.id, as: .reviewLater)
    scan.mark(alias.id, as: .keep)
    scan.mark(child.id, as: .keep)
    #expect(
      scan.page(a.id, limit: 1, filter: "absent", tab: .keep).rows.map(\.path)
        == [child.path, alias.path])
    scan.mark(child.id, as: .none)
    #expect(scan.page(scan.root, tab: .keep).rows.map(\.id) == [alias.id])
    scan.mark(child.id, as: .reviewLater)
    scan.mark(a.id, as: .delete)
    #expect(scan.page(scan.root, tab: .reviewLater).rows.map(\.id) == [child.id])
    #expect(scan.page(a.id, tab: .delete).rows.map(\.id) == [a.id])
    #expect(scan.page(a.id).rows.count == 2)
    let trash = FakeTrash()
    #expect(!page.folder.canTrash(stats))
    #expect(!a.canTrash(Stats()))
    #expect(throws: TrashError.self) { try scan.moveToTrash(page.folder, using: trash) }
    try #require(a.canTrash(stats))
    trash.fail = true
    #expect(throws: CocoaError.self) { try scan.moveToTrash(a, using: trash) }
    #expect(scan.page(scan.root).folder.logical == 3)
    #expect(scan.page(scan.root).markers.count == 3)
    trash.fail = false
    try scan.moveToTrash(a, using: trash)
    let after = scan.page(a.id, files: true)
    #expect(after.folder.id == scan.root)
    #expect(after.markers == [alias.id: .keep])
    #expect(after.rows.map(\.id) == [alias.id])
    #expect(after.rows.first?.shared == false)
    #expect(after.folder.logical == 2 && after.folder.count == 1)
    #expect(after.stats.entries == 1 && after.stats.uniqueFiles == 1)
    #expect(scan.page(scan.root, tab: .delete).rows.isEmpty)
    #expect(throws: TrashError.self) { try scan.moveToTrash(child, using: trash) }
    #expect(trash.paths == [folder, folder])
    #expect(fm.fileExists(atPath: child.path))
    try scan.moveToTrash(alias, using: trash)
    let empty = scan.page(scan.root)
    #expect(empty.rows.isEmpty && empty.markers.isEmpty)
    #expect(empty.folder.logical == 0 && empty.folder.count == 0)
    #expect(fm.fileExists(atPath: alias.path))
  }
}

@Test func refusesStaleTrashTargets() throws {
  try fixture(in: URL.cachesDirectory) { root in
    let fm = FileManager.default
    let path = root + "/file"
    try Data([42]).write(to: URL(fileURLWithPath: path))
    try fm.createSymbolicLink(atPath: root + "/link", withDestinationPath: path)
    let scan = Scan(folder: root)
    let stats = scan.wait()
    let row = try #require(scan.page(scan.root).rows.first(where: { $0.name == "file" }))
    let link = try #require(scan.page(scan.root).rows.first(where: { $0.name == "link" }))
    try #require(row.canTrash(stats))
    #expect(!link.canTrash(stats))
    let trash = FakeTrash()
    scan.mark(row.id, as: .delete)
    try fm.moveItem(atPath: path, toPath: path + "2")
    #expect(throws: TrashError.self) { try scan.moveToTrash(row, using: trash) }
    try Data().write(to: URL(fileURLWithPath: path))
    #expect(throws: TrashError.self) { try scan.moveToTrash(row, using: trash) }
    try fm.moveItem(atPath: path, toPath: path + "3")
    try fm.createSymbolicLink(atPath: path, withDestinationPath: path + "2")
    #expect(throws: TrashError.self) { try scan.moveToTrash(row, using: trash) }
    #expect(trash.paths.isEmpty)
    #expect(scan.page(scan.root, tab: .delete).rows.first?.id == row.id)
  }
}

@Test func protectsSystemPaths() {
  for path in [
    "/", "/System", "/System/Volumes/Data", "/System/Volumes/Data/Users",
    "/SYSTEM/Volumes/DATA/Library/Logs", "/private", "/usr/bin", "/Applications",
    "/Users/test", "/Users/test/Library", "/Users/test/.Trash/file", "/Users/test/../Shared",
    "/Volumes/Backup", "/Volumes/Backup/.Spotlight-V100", "/Volumes/Backup/System/file",
  ] {
    #expect(!TrashPolicy.allows(path))
  }
  #expect(TrashPolicy.allows("/System/Volumes/Data/Users/test/Downloads/file"))
  #expect(TrashPolicy.allows("/Volumes/External/Photos"))
}

private let identity = DirectoryID(inode: 42, device: 10)

@MainActor @Test func startupRequiresFreshEvidence() async {
  var saved: String?
  var answers: [Reading] = [
    .blocked, .undetermined, .readable(identity), .readable(identity), .blocked,
  ]
  let flow = AccessFlow(
    saved: "invalid", save: { saved = $0 },
    open: {
      #expect(saved == "settings")
      return false
    },
    probe: { request in
      #expect(request == .protectedLocation)
      return answers.removeFirst()
    })
  #expect(flow.route == .unset)
  flow.startAnyway()
  #expect(await flow.authorizeScan() == nil)
  #expect(
    await flow.choose {
      Issue.record("unexpected picker")
      return nil
    } == false)
  flow.settings()
  #expect(flow.setup && !flow.message.isEmpty)
  for _ in 0..<2 {
    #expect(await flow.check() == false)
    #expect(await flow.authorizeScan() == nil)
  }
  #expect(await flow.check())
  #expect(!flow.canStartAnyway && flow.message.contains("appears available"))
  #expect(saved == "startup")
  #expect(await flow.authorizeScan() == .startup)
  #expect(await flow.authorizeScan() == nil)
  #expect(flow.scope == nil && flow.setup && answers.isEmpty)
  let next = AccessFlow(
    saved: saved, save: { _ in }, open: { false },
    probe: { _ in
      Issue.record("unexpected probe")
      return .blocked
    })
  #expect(next.setup && next.scope == nil)
  #expect(await next.authorizeScan() == nil)
}

@MainActor @Test(arguments: [Reading.blocked, .undetermined])
func startupAnywayRequiresChoice(_ reading: Reading) async {
  var saved: String?
  let initial = AccessFlow(
    saved: nil, save: { saved = $0 }, open: { true }, probe: { _ in reading })
  initial.settings()
  let flow = AccessFlow(saved: saved, save: { saved = $0 }, open: { true }, probe: { _ in reading })
  flow.startAnyway()
  #expect(flow.setup && flow.route == .settings)
  #expect(await flow.authorizeScan() == nil)
  #expect(await flow.check() == false)
  #expect(flow.canStartAnyway && flow.message.contains("cannot verify Full Disk Access"))
  #expect(saved == "settings")
  #expect(await flow.authorizeScan() == nil)
  flow.startAnyway()
  #expect(!flow.setup && !flow.canStartAnyway && saved == "startupAnyway")
  #expect(await flow.authorizeScan() == .startup)
  let next = AccessFlow(
    saved: saved, save: { saved = $0 }, open: { true },
    probe: { _ in
      Issue.record("unexpected probe")
      return .blocked
    })
  #expect(next.message.contains("macOS will enforce access"))
  #expect(await next.authorizeScan() == .startup)
  #expect(
    await next.choose {
      Issue.record("unexpected picker")
      return nil
    } == false)
  next.revisit()
  next.startAnyway()
  #expect(await next.authorizeScan() == nil)
  next.limited()
  next.startAnyway()
  #expect(saved == "limited" && next.scope == nil)
  #expect(await next.authorizeScan() == nil)
}

@MainActor @Test func limitedSelection() async {
  var saved: String?
  var calls = [Request]()
  var answers: [Reading] = [
    .blocked, .readable(identity), .readable(identity),
    .readable(DirectoryID(inode: 43, device: 10)),
  ]
  let flow = AccessFlow(
    saved: nil, save: { saved = $0 }, open: { false },
    probe: {
      calls.append($0)
      return answers.removeFirst()
    })
  flow.limited()
  flow.startAnyway()
  #expect(await flow.authorizeScan() == nil)
  for path in ["/", "/system/Volumes/Data/", "/a/..", "/System/Volumes/./Data"] {
    #expect(await flow.choose { URL(fileURLWithPath: path, isDirectory: true) } == false)
  }
  #expect(await flow.choose { URL(string: "https://example.com") } == false)
  #expect(calls.isEmpty)
  let url = URL(fileURLWithPath: "/sample", isDirectory: true)
  #expect(await flow.choose { url } == false)
  #expect(await flow.choose { url })
  #expect(await flow.choose { nil } == false)
  #expect(await flow.authorizeScan() == .folder("/sample", identity))
  #expect(await flow.authorizeScan() == nil)
  #expect(flow.scope == nil)
  #expect(calls == Array(repeating: .folder("/sample"), count: 4))
  #expect(saved == "limited")
  let next = AccessFlow(saved: saved, save: { _ in }, open: { false }, probe: { _ in .blocked })
  #expect(!next.setup && next.scope == nil)
}

@MainActor @Test(arguments: [Reading.readable(identity), .blocked, .undetermined])
func staleCheckCannotSwitchMode(_ reading: Reading) async {
  var invalidate: (() -> Void)?
  let flow = AccessFlow(
    saved: "settings", save: { _ in }, open: { false },
    probe: { _ in
      invalidate?()
      return reading
    })
  invalidate = { [weak flow] in flow?.limited() }
  #expect(await flow.check() == false)
  flow.startAnyway()
  #expect(flow.route == .limited && !flow.busy && !flow.canStartAnyway)
  #expect(await flow.authorizeScan() == nil)
}

@Test func boundedDirectoryReadAndRootIdentity() throws {
  for code in [ENOENT, ELOOP, ENODATA, EXDEV, EIO, ENOTSUP] {
    #expect(Reading.failure(code) == .undetermined)
  }
  #expect(Reading.failure(EPERM) == .blocked)
  #expect(Reading.failure(EACCES) == .blocked)
  try fixture { root in
    let fm = FileManager.default
    let path = root + "/scope"
    try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
    guard case .readable(let id) = Reading.directory(path) else {
      Issue.record("empty directory rejected")
      return
    }
    try fm.createSymbolicLink(atPath: root + "/alias", withDestinationPath: path)
    #expect(Reading.directory(root + "/alias") == .undetermined)
    #expect(Reading.directory(root + "/missing") == .undetermined)
    try fm.moveItem(atPath: path, toPath: path + "-old")
    try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
    let scan = Scan(authorized: .folder(path, id))
    let stats = scan.wait()
    #expect(stats.partial && stats.errors == 1 && stats.entries == 0)
  }
}

@Test func deleteMarkerNeverAuthorizesTrash() throws {
  try fixture(in: URL.cachesDirectory) { root in
    let scan = Scan(folder: root)
    _ = scan.wait()
    let trash = FakeTrash()
    scan.mark(scan.root, as: .delete)
    let row = scan.page(scan.root).folder
    #expect(throws: TrashError.self) { try scan.moveToTrash(row, using: trash) }
    #expect(trash.paths.isEmpty)
  }
}
