import Foundation
import Testing

@testable import AstraCards

final class Temp {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString.lowercased()
  ).resolvingSymlinksInPath()
  let keys = InMemoryKeyStore()
  var location: JournalLocation { JournalLocation(url: dir) }
  init() throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  func open() throws -> Journal { try Journal(location, keys) }
  func event() throws -> URL {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first {
      $0.pathExtension == "jsonl"
    }!
  }
  deinit { try? FileManager.default.removeItem(at: dir) }
}
func add(_ j: Journal) throws {
  _ = try j.append(
    kind: "card.publish", actor: "host", subject: "card:" + base + "0", data: ["title": "Example"])
}
struct JournalTests {
  @Test func tornLockAndReplay() throws {
    let t = try Temp()
    let j = try t.open()
    try add(j)
    #expect(try t.open().readOnly)
    let url = try t.event()
    #expect(url.lastPathComponent.hasSuffix(".\(j.writer).jsonl"))
    let line = try Data(contentsOf: url)
    try (line + Data(repeating: 65, count: 9000)).write(to: url)
    try add(j)
    let all = try Data(contentsOf: url)
    try (all + line).write(to: url)
    let r = try JournalChecker.check(t.location, pin: j.publicKey)
    #expect(r.torn == 1 && r.lines.map(\.seq) == [1, 2] && r.errors.isEmpty)
    let reversed = all.split(separator: 10).reversed().map { Data($0) + Data([10]) }.reduce(
      Data(), +)
    try reversed.write(to: url)
    #expect(try JournalChecker.check(t.location).lines.map(\.seq) == [1, 2])
  }
  @Test func links() throws {
    for hard in [true, false] {
      let t = try Temp()
      let j = try t.open()
      try add(j)
      let url = try t.event()
      let other = t.dir.appendingPathComponent("other")
      if hard {
        try FileManager.default.linkItem(at: url, to: other)
      } else {
        try FileManager.default.moveItem(at: url, to: other)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
      }
      #expect(throws: Error.self) { try add(j) }
    }
  }
  @Test func signatures() throws {
    let t = try Temp()
    var j: Journal? = try t.open()
    for _ in 1...3 { try add(j!) }
    let url = try t.event()
    let s = try String(contentsOf: url, encoding: .utf8)
    let a = s.split(separator: "\n").map(String.init)
    #expect(try JournalChecker.check(t.location).summary.hasPrefix("PASS: 3"))
    try s.replacingOccurrences(of: "Example", with: "Changed").write(
      to: url, atomically: false, encoding: .utf8)
    let bad = try JournalChecker.check(t.location)
    #expect(bad.lines.isEmpty && bad.errors.count == 3)
    try (a[0] + "\n" + a[2] + "\n").write(to: url, atomically: false, encoding: .utf8)
    #expect(try !JournalChecker.check(t.location).errors.isEmpty)
    try (a[0] + "\n" + a[1] + "\n").write(to: url, atomically: false, encoding: .utf8)
    j = nil
    #expect(throws: Error.self) { try Journal(t.location, InMemoryKeyStore()) }
    let resumed = try t.open()
    #expect(resumed.alert != nil)
    let gap = try JournalChecker.check(t.location).lines.last
    #expect(gap?.kind == "journal.gap" && gap?.seq == 4)
  }
}
