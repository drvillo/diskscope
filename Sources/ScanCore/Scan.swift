import DarwinWalk
import Foundation

public struct Stats: Sendable {
  public fileprivate(set) var entries = 0, pending = 0, errors = 0, denied = 0, skipped = 0
  public fileprivate(set) var fallback = 0, approximate = 0, uniqueFiles = 0
  public fileprivate(set) var samples: [String] = []
  public fileprivate(set) var done = false, cancelled = false
  public fileprivate(set) var seconds = 0.0
  public var partial: Bool { cancelled || errors > 0 }
}

public struct Row: Sendable {
  public let id: Int, parent: Int, name: String, path: String
  public let directory: Bool, shared: Bool, restricted: Bool, partial: Bool
  public let allocated: UInt64, logical: UInt64, count: Int, modified: Int64
  public func size(_ logical: Bool) -> UInt64 { shared ? 0 : (logical ? self.logical : allocated) }
  fileprivate let raw: [UInt8], inode: UInt64, device: Int32
  public func canTrash(_ stats: Stats) -> Bool {
    stats.done && !stats.cancelled && parent != 0 && !partial && !restricted
      && inode != 0 && device != 0 && TrashPolicy.allows(path)
      && raw == Array(path.utf8) + [0]
  }
  public func validatedURL() -> URL? {
    guard id != 0, !restricted, inode != 0, dw_policy() == 0,
      dw_validate(raw, inode, device, directory ? 1 : 0) != 0
    else { return nil }
    return raw.withUnsafeBytes {
      URL(
        fileURLWithFileSystemRepresentation: $0.baseAddress!.assumingMemoryBound(to: CChar.self),
        isDirectory: directory, relativeTo: nil)
    }
  }
}

public struct Page: Sendable {
  public let markers: [Int: Marker], tab: Marker
  public let stats: Stats, folder: Row, rows: [Row], matches: Int
}

private struct Identity: Hashable {
  var inode: UInt64
  var device: Int32
}

private struct Node {
  var inode: UInt64 = 0, logical: UInt64 = 0, allocated: UInt64 = 0
  var modified: Int64 = 0
  var offset = 0, length: Int32 = 0, device: Int32 = 0
  var parent: Int32 = 0, first: Int32 = 0, next: Int32 = 0, count: Int32 = 0
  var directory = true, regular = false, shared = false, restricted = false, partial = false
}

// Slabs avoid copying a multi-million-entry array when it grows.
private final class Store {
  private var slabs: [[Node]] = []
  private var names: [UInt8] = []
  private(set) var count = 0
  subscript(_ id: Int) -> Node {
    get { slabs[id >> 15][id & 32767] }
    _modify { yield &slabs[id >> 15][id & 32767] }
  }
  func add(_ node: Node, name: ArraySlice<UInt8>) -> Int {
    var node = node
    node.offset = names.count
    node.length = Int32(name.count)
    names.append(contentsOf: name)
    let id = count
    if id & 32767 == 0 {
      slabs.append([])
      slabs[id >> 15].reserveCapacity(32768)
    }
    slabs[id >> 15].append(node)
    count += 1
    return id
  }
  func name(_ id: Int) -> ArraySlice<UInt8> {
    let n = self[id]
    return names[n.offset..<(n.offset + Int(n.length))]
  }
  func path(_ id: Int) -> [UInt8] {
    var parts = [Int]()
    var i = id
    while i != 0 {
      parts.append(i)
      i = Int(self[i].parent)
    }
    var result = [UInt8]()
    for part in parts.reversed() {
      if !result.isEmpty && result.last != 47 { result.append(47) }
      result += name(part)
    }
    return result
  }
  func row(_ id: Int) -> Row {
    let n = self[id]
    let bytes = path(id)
    return Row(
      id: id, parent: Int(n.parent), name: String(decoding: name(id), as: UTF8.self),
      path: String(decoding: bytes, as: UTF8.self), directory: n.directory,
      shared: n.shared, restricted: n.restricted, partial: n.partial,
      allocated: n.allocated, logical: n.logical, count: Int(n.count), modified: n.modified,
      raw: bytes + [0], inode: n.inode, device: n.device)
  }
}

private struct Job {
  let id: Int, path: [UInt8], inode: UInt64, device: Int32
}

// Condition guards the index, frontier and completion together. Workers own
// one bounded batch each and commit synchronously; no producer queue can grow.
public final class Scan: @unchecked Sendable {
  private let lock = NSCondition()
  private var markers = [Int: Marker]()
  private var removed = Set<Int>()
  private let trashLock = NSLock()
  private let store = Store()
  private var stats = Stats()
  private var pending = [Int32]()
  private var seen = Set<Identity>(), owners = [Identity: Int]()
  private let start = DispatchTime.now()
  private let fallback: Bool
  private var active = 0
  public let root: Int

  public convenience init(folder: String? = nil, workers: Int = 4, fallback: Bool = false) {
    self.init(folder: folder, expected: nil, workers: workers, fallback: fallback)
  }

  package convenience init(authorized: Scope) {
    switch authorized {
    case .startup: self.init()
    case .folder(let path, let id):
      self.init(folder: path, expected: id, workers: 4, fallback: false)
    }
  }

  private init(folder: String?, expected: DirectoryID?, workers: Int, fallback: Bool) {
    self.fallback = fallback
    root = folder == nil ? 0 : 1
    _ = store.add(Node(), name: Array("Startup disk".utf8)[...])
    for path in folder.map({ [$0] }) ?? ["/", "/System/Volumes/Data"] {
      let id = store.add(Node(next: store[0].first), name: Array(path.utf8)[...])
      store[0].first = Int32(id)
      if let expected {
        store[id].inode = expected.inode
        store[id].device = expected.device
      }
      pending.append(Int32(id))
    }
    stats.pending = pending.count
    for _ in 0..<min(8, max(1, workers)) {
      let thread = Thread { self.work() }
      thread.qualityOfService = .utility
      thread.start()
    }
  }

  public func cancel() {
    lock.lock()
    defer { lock.unlock() }
    if !stats.done {
      stats.cancelled = true
      lock.broadcast()
    }
  }

  public func wait() -> Stats {
    lock.lock()
    defer { lock.unlock() }
    while !stats.done { lock.wait() }
    return stats
  }

  private func take() -> Job? {
    lock.lock()
    defer { lock.unlock() }
    while !stats.cancelled && pending.isEmpty && active > 0 { lock.wait() }
    guard !stats.cancelled, let job = pending.popLast() else {
      if active == 0 && !stats.done {
        stats.done = true
        stats.seconds = elapsed
        lock.broadcast()
      }
      return nil
    }
    active += 1
    let id = Int(job)
    let node = store[id]
    return Job(id: id, path: store.path(id) + [0], inode: node.inode, device: node.device)
  }

  private var elapsed: Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
  }

  private func issue(_ id: Int, _ error: Int32) {
    stats.errors += 1
    if error == EACCES || error == EPERM { stats.denied += 1 }
    if stats.samples.count < 64 {
      stats.samples.append("\(store.row(id).path): \(String(cString: strerror(error)))")
    }
    var i = id
    while !store[i].partial {
      store[i].partial = true
      if i == 0 { break }
      i = Int(store[i].parent)
    }
  }

  private func work() {
    let policy = dw_policy()
    var batch = [Node]()
    var names = [UInt8]()
    var problems = [Int32]()
    while let job = take() {
      let err = policy != 0 ? policy : walk(job, &batch, &names, &problems)
      lock.lock()
      if err != 0 { issue(job.id, err) }
      active -= 1
      stats.pending = pending.count + active
      lock.broadcast()
      lock.unlock()
    }
  }

  private func walk(
    _ job: Job, _ batch: inout [Node], _ names: inout [UInt8],
    _ problems: inout [Int32]
  ) -> Int32 {
    var stream: OpaquePointer?
    var inode: UInt64 = 0
    var device: Int32 = 0
    let err = dw_open(job.path, job.inode, job.device, fallback ? 1 : 0, &stream, &inode, &device)
    guard err == 0 else { return err }
    defer { dw_close(stream) }
    lock.lock()
    store[job.id].inode = inode
    store[job.id].device = device
    let fresh = seen.insert(Identity(inode: inode, device: device)).inserted
    lock.unlock()
    guard fresh else { return ELOOP }
    var rc: Int32 = 1
    repeat {
      batch.removeAll(keepingCapacity: true)
      names.removeAll(keepingCapacity: true)
      problems.removeAll(keepingCapacity: true)
      var approximate = 0
      for _ in 0..<512 {
        var e = DWEntry()
        rc = dw_next(stream, &e)
        if rc == -EINTR { continue }
        if rc <= 0 { break }
        if e.approximate != 0 { approximate += 1 }
        let dir = e.type == 2
        let file = e.type == 1
        let restricted = e.mount != 0 || e.flags & UInt32(SF_FIRMLINK | SF_DATALESS) != 0
        let node = Node(
          inode: e.id, logical: file ? e.logical : 0,
          allocated: file ? e.allocated : 0, modified: e.modified,
          offset: names.count, length: Int32(e.length), device: device,
          parent: Int32(job.id), directory: dir, regular: file,
          shared: file && e.links > 1, restricted: restricted || (!file && !dir))
        if let name = e.name {
          names.append(contentsOf: UnsafeBufferPointer(start: name, count: Int(e.length)))
        }
        batch.append(node)
        problems.append(e.error)
      }
      lock.lock()
      if stats.cancelled {
        lock.unlock()
        return 0
      }
      stats.approximate += approximate
      if rc <= 0 && rc != -EINTR && dw_fallback(stream) != 0 { stats.fallback += 1 }
      commit(job.id, batch, names, problems)
      lock.broadcast()
      lock.unlock()
    } while rc > 0 || rc == -EINTR
    return -rc
  }

  private func commit(_ parent: Int, _ batch: [Node], _ names: [UInt8], _ problems: [Int32]) {
    var logical: UInt64 = 0
    var allocated: UInt64 = 0
    for (index, var n) in batch.enumerated() {
      guard store.count < Int32.max else {
        issue(parent, EOVERFLOW)
        stats.cancelled = true
        return
      }
      let multiple = n.shared
      n.shared = false
      n.next = store[parent].first
      if problems[index] != 0 {
        n.restricted = true
        n.regular = false
        n.logical = 0
        n.allocated = 0
      }
      let id = store.add(n, name: names[n.offset..<(n.offset + Int(n.length))])
      store[parent].first = Int32(id)
      stats.entries += 1
      if problems[index] != 0 {
        issue(id, problems[index])
        continue
      }
      if n.restricted { stats.skipped += 1 }
      if n.directory && !n.restricted { pending.append(Int32(id)) }
      guard n.regular else { continue }
      if multiple {
        let key = Identity(inode: n.inode, device: n.device)
        if let old = owners[key] {
          guard store.path(id).lexicographicallyPrecedes(store.path(old)) else {
            store[id].shared = true
            continue
          }
          store[old].shared = true
          // Same batch: remove from local delta, not the parent.
          if old >= id - index {
            logical -= store[old].logical
            allocated -= store[old].allocated
          } else {
            adjust(Int(store[old].parent), store[old].logical, store[old].allocated, 0, true)
          }
          stats.uniqueFiles -= 1
        }
        owners[key] = id
      }
      stats.uniqueFiles += 1
      guard logical <= .max - n.logical, allocated <= .max - n.allocated else {
        issue(parent, EOVERFLOW)
        stats.cancelled = true
        return
      }
      logical += n.logical
      allocated += n.allocated
    }
    adjust(parent, logical, allocated, Int32(batch.count), false)
    stats.pending = active + pending.count
  }

  private func adjust(
    _ parent: Int, _ logical: UInt64, _ allocated: UInt64, _ count: Int32, _ remove: Bool
  ) {
    var i = parent
    while true {
      let n = store[i]
      guard remove || (n.logical <= .max - logical && n.allocated <= .max - allocated) else {
        issue(i, EOVERFLOW)
        stats.cancelled = true
        return
      }
      store[i].logical = remove ? n.logical - logical : n.logical + logical
      store[i].allocated = remove ? n.allocated - allocated : n.allocated + allocated
      store[i].count += count
      if i == 0 { break }
      i = Int(n.parent)
    }
  }
}

extension Scan {
  public func page(
    _ id: Int, logical: Bool = false, limit: Int = 200,
    files: Bool = false, filter: String = "", tab: Marker = .none
  ) -> Page {
    lock.lock()
    defer { lock.unlock() }
    var snapshot = stats
    if !snapshot.done { snapshot.seconds = elapsed }
    let id = availableAncestor(id)
    let folder = store.row(id)
    if tab != .none {
      let tagged = markers.compactMap { key, value in value == tab ? store.row(key) : nil }
        .sorted { a, b in
          let x = a.size(logical)
          let y = b.size(logical)
          return x == y ? a.raw.lexicographicallyPrecedes(b.raw) : x > y
        }
      return Page(
        markers: markers, tab: tab, stats: snapshot, folder: folder,
        rows: tagged, matches: tagged.count)
    }
    // Recursive top files are queried on the frozen result only.
    let recursive = files && snapshot.done
    var matches = 0
    var best = [(id: Int, size: UInt64)]()
    func before(_ a: (id: Int, size: UInt64), _ b: (id: Int, size: UInt64)) -> Bool {
      if a.size != b.size { return a.size > b.size }
      if recursive { return store.path(a.id).lexicographicallyPrecedes(store.path(b.id)) }
      return store.name(a.id).lexicographicallyPrecedes(store.name(b.id))
    }
    var i = Int(store[id].first)
    while i != 0 {
      let n = store[i]
      if (!recursive || n.regular)
        && (filter.isEmpty
          || String(decoding: store.name(i), as: UTF8.self).localizedCaseInsensitiveContains(filter))
      {
        matches += 1
        let candidate = (i, n.shared ? 0 : (logical ? n.logical : n.allocated))
        if limit > 0 && (best.count < limit || before(candidate, best.last!)) {
          var lo = 0
          var hi = best.count
          while lo < hi {
            let mid = (lo + hi) / 2
            if before(candidate, best[mid]) { hi = mid } else { lo = mid + 1 }
          }
          best.insert(candidate, at: lo)
          if best.count > limit { best.removeLast() }
        }
      }
      if recursive && n.first != 0 {
        i = Int(n.first)
        continue
      }
      if recursive {
        while i != id && store[i].next == 0 { i = Int(store[i].parent) }
        if i == id { break }
      }
      i = Int(store[i].next)
    }
    let rows = best.map { store.row($0.id) }
    return Page(
      markers: markers, tab: tab, stats: snapshot, folder: folder, rows: rows, matches: matches)
  }
}

extension Scan {
  // Detached subtrees retain their IDs. If a global action removed the current
  // directory (or an ancestor), return to the closest surviving parent.
  private func availableAncestor(_ id: Int) -> Int {
    if removed.isEmpty { return id }
    var i = id
    var result = id
    while i != 0 {
      if removed.contains(i) { result = Int(store[i].parent) }
      i = Int(store[i].parent)
    }
    return result
  }

  public func mark(_ id: Int, as marker: Marker) {
    lock.lock()
    defer { lock.unlock() }
    guard (1..<store.count).contains(id), availableAncestor(id) == id else { return }
    markers[id] = marker == .none ? nil : marker
  }

  public func moveToTrash(_ row: Row, using service: TrashService) throws {
    trashLock.lock()
    defer { trashLock.unlock() }
    lock.lock()
    let id = row.id
    let snapshot = stats
    let eligible = row.canTrash(snapshot) && id < store.count && availableAncestor(id) == id
    let target = eligible ? store.row(id) : nil
    lock.unlock()
    guard let target, target.raw == row.raw, target.inode == row.inode,
      target.device == row.device, target.directory == row.directory,
      target.canTrash(snapshot), let url = target.validatedURL(),
      url.withUnsafeFileSystemRepresentation({ ptr in
        ptr.map { Array(String(cString: $0).utf8) == target.raw.dropLast() } ?? false
      })
    else { throw TrashError.unavailable }
    try service.moveToTrash(url)
    lock.lock()
    defer { lock.unlock() }
    detach(id)
  }

  private func detach(_ id: Int) {
    let n = store[id]
    let parent = Int(n.parent)
    removed.insert(id)
    markers = markers.filter { availableAncestor($0.key) == $0.key }
    if store[parent].first == id {
      store[parent].first = n.next
    } else {
      var previous = Int(store[parent].first)
      while store[previous].next != id { previous = Int(store[previous].next) }
      store[previous].next = n.next
    }
    adjust(parent, n.shared ? 0 : n.logical, n.shared ? 0 : n.allocated, -1 - n.count, true)
    stats.entries -= 1 + Int(n.count)

    // Transfer a removed hard-link owner's charge to its first surviving alias.
    var lost = Set<Identity>()
    var i = id
    while true {
      let item = store[i]
      if item.regular && !item.shared {
        stats.uniqueFiles -= 1
        let key = Identity(inode: item.inode, device: item.device)
        if owners.removeValue(forKey: key) != nil { lost.insert(key) }
      }
      if item.first != 0 {
        i = Int(item.first)
      } else {
        while i != id && store[i].next == 0 { i = Int(store[i].parent) }
        if i == id { break }
        i = Int(store[i].next)
      }
    }
    guard !lost.isEmpty else { return }
    for i in 1..<store.count where store[i].shared {
      let key = Identity(inode: store[i].inode, device: store[i].device)
      guard lost.contains(key), availableAncestor(i) == i else { continue }
      if let old = owners[key], !store.path(i).lexicographicallyPrecedes(store.path(old)) {
        continue
      }
      owners[key] = i
    }
    for key in lost {
      guard let i = owners[key] else { continue }
      store[i].shared = false
      stats.uniqueFiles += 1
      adjust(Int(store[i].parent), store[i].logical, store[i].allocated, 0, false)
    }
  }
}
