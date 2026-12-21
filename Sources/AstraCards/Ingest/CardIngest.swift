import Darwin
import Foundation

public struct LibraryRoot {
  public let url: URL
  public init(url: URL) { self.url = url.resolvingSymlinksInPath().standardizedFileURL }
  public var cards: URL { url.appendingPathComponent("Orbit/cards", isDirectory: true) }
}
protocol ProducerAdapter {
  func canIngest(_ url: URL, header: Data) -> Bool
  func ingest(_ data: Data) throws -> CardDocument
}
struct NativeAdapter: ProducerAdapter {
  func canIngest(_ url: URL, header: Data) -> Bool {
    url.lastPathComponent.hasSuffix(".card.json") && !url.lastPathComponent.hasPrefix(".")
  }
  func ingest(_ data: Data) throws -> CardDocument { try CardValidator.decode(data) }
}
struct CardFile {
  let handle: FileHandle, stamp: String, mtime: Double
  init(_ url: URL) throws {
    let f = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    var s = stat()
    guard f >= 0, fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
      s.st_flags & UInt32(UF_HIDDEN) == 0, s.st_size <= 262144
    else {
      if f >= 0 { close(f) }
      throw CardError("Missing, unsafe or oversized card")
    }
    handle = FileHandle(fileDescriptor: f, closeOnDealloc: true)
    stamp = "\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)"
    mtime = Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9
  }
  func read() throws -> Data {
    let d = try handle.read(upToCount: 262145) ?? Data()
    guard d.count <= 262144 else { throw CardError("Oversized card") }
    return d
  }
  static func evidence(_ id: String, _ hash: String) -> [JSONValue] {
    [.object(["path": .string("Orbit/cards/\(id).card.json"), "sha256": .string(hash)])]
  }
}
public actor CardIngest {
  let lib: LibraryRoot, store: CardStore
  let adapter = NativeAdapter()
  private var stamps = [String: String](), known = [String: String]()
  public init(_ root: LibraryRoot, _ store: CardStore) {
    lib = root
    self.store = store
  }
  public func ingest(url: URL) async throws {
    guard url.deletingLastPathComponent().standardizedFileURL.path == lib.cards.path,
      adapter.canIngest(url, header: Data())
    else { return }
    let file = try CardFile(url)
    if stamps[url.path] == file.stamp { return }
    let bytes = try file.read()
    let hash = bytes.sha
    let id = String(url.lastPathComponent.dropLast(10))
    let journal = await store.journal
    let prior = await store.hashes[id]
    if let old = known[id] ?? prior, old != hash {
      await MainActor.run { _ = store.replaced.insert(id) }
      if await store.documents[id] != nil { return }
    }
    let doc = try adapter.ingest(bytes)
    let h = doc.header
    guard h.id == id else { throw ValidationError("R03", "/id") }
    let count = await store.documents.count
    guard count < 500, stamps[url.path] != file.stamp else { return }
    if known[id] == nil && prior == nil && !journal.readOnly {
      var fields = [
        "title": h.title, "producer": h.envelope.producer.raw, "catalog": h.catalog,
        "trust": "tainted", "tier": "1",
      ]
      fields["task"] = h.task
      fields["supersedes"] = h.supersedes
      try journal.append(
        kind: "card.publish", actor: "host", subject: "card:" + id, data: fields,
        evidence: CardFile.evidence(id, hash))
    }
    known[id] = known[id] ?? prior ?? hash
    stamps[url.path] = file.stamp
    if await store.documents[id] != nil { return }
    var fallback = false
    if let source = doc.program {
      fallback =
        try await StubCardRuntime().load(
          cardID: id, source: Data(source.utf8), data: Data("{}".utf8), grants: Data(), seed: 0)
        == nil
    }
    await store.accept(doc, url, prior ?? hash, fallback)
    print("ingest", id, (Date().timeIntervalSince1970 - file.mtime) * 1000)
  }
  public func receive(_ url: URL) async {
    do { try await ingest(url: url) } catch {
      await MainActor.run { store.message = String(describing: error) }
    }
  }
  public func scanOnce(_ dir: URL) async {
    do {
      for url in try FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
      { await receive(url) }
    } catch { await MainActor.run { store.message = String(describing: error) } }
  }
}
