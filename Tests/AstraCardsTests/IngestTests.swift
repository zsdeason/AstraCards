import Foundation
import Testing

@testable import AstraCards

extension Temp {
  var lib: LibraryRoot { LibraryRoot(url: dir) }
  func drop(_ i: Int = 0) throws -> URL {
    try FileManager.default.createDirectory(at: lib.cards, withIntermediateDirectories: true)
    let url = lib.cards.appendingPathComponent(fixture(i).lastPathComponent)
    let tmp = lib.cards.appendingPathComponent(".tmp-\(uuidString())")
    try Data(contentsOf: fixture(i)).write(to: tmp)
    try FileManager.default.moveItem(at: tmp, to: url)
    return url
  }
}
@MainActor struct IngestTests {
  @Test func seed() async throws {
    let lib = try Temp()
    let t = try Temp()
    let url = try lib.drop()
    do {
      let store = CardStore(journal: try t.open())
      let ingest = CardIngest(lib.lib, store)
      try await ingest.ingest(url: url)
      store.set(base + "0", "/ceiling", .int(55))
      try await ingest.ingest(url: url)
      #expect(store.value(base + "0", "/ceiling") == .int(55))
    }
    let store = CardStore(journal: try t.open())
    let ingest = CardIngest(lib.lib, store)
    try await ingest.ingest(url: url)
    #expect(store.documents.count == 1)
    try (Data(contentsOf: url) + Data([32])).write(to: url)
    try await ingest.ingest(url: url)
    #expect(store.replaced.contains(base + "0"))
    #expect(try JournalChecker.check(t.location).lines.count == 1)
  }
  @Test func watcher() async throws {
    let lib = try Temp()
    let t = try Temp()
    let store = CardStore(journal: try t.open())
    try FileManager.default.createDirectory(at: lib.lib.cards, withIntermediateDirectories: true)
    let ingest = CardIngest(lib.lib, store)
    let watch = try CardWatcher(lib.lib, ingest)
    defer { watch.stop() }
    _ = try lib.drop()
    for _ in 0..<50 {
      if !store.documents.isEmpty { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(store.documents.count == 1)
  }
}
