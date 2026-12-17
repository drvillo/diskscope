import DarwinWalk
import Foundation
import ScanCore
import Testing

private func fixture(_ test: (String) throws -> Void) throws {
  let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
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
