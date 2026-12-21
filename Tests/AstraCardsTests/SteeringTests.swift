import Foundation
import Testing
@testable import AstraCards

@MainActor struct SteeringTests {
  @Test func roundTrip() async throws {
    let lib = try Temp(), journal = try Temp(), state = try Temp()
    let j = try journal.open()
    try j.writeCapabilities()
    let caps = try StrictJSON.parse(Data(contentsOf: journal.dir.appendingPathComponent("capabilities.json")))
    #expect(caps["components"]?.strings?.contains("decisionCard") == true)
    let client = try Steering(journal.dir, state.dir, j.publicKey, "sample")
    try FileManager.default.createDirectory(at: lib.dir.appendingPathComponent("Projects"), withIntermediateDirectories: true)
    try Data("example".utf8).write(to: lib.dir.appendingPathComponent("Projects/demo.md"))
    let card = try client.publish(fixture(0), lib.lib)
    #expect(throws: CardError.self) { try client.publish(fixture(0), lib.lib) }
    let s = CardStore(journal: j)
    try await CardIngest(lib.lib,s).ingest(url: lib.lib.cards.appendingPathComponent(fixture(0).lastPathComponent))
    let b = Bridge(s, AutoConfirm())
    let wait = Task.detached { try client.wait(card, seconds: 3) }
    try await Task.sleep(for: .milliseconds(150))
    let start = Date()
    _ = await b.submit(cardID: base+"0", action:"decide", items:[(nil,"cap-40",nil)], note:nil)
    let received = try await wait.value
    let first = try #require(received.first)
    #expect(-start.timeIntervalSinceNow < 1)
    let file = try journal.event(), old = try Data(contentsOf: file)
    _ = await b.submit(cardID: base+"0", action:"decide", items:[(nil,"cap-60",nil)], note:nil)
    #expect(throws: CardError.self) { try client.claim(first.id) }
    let line = try #require(try client.pending().first)
    #expect(line.data["value"] == "cap-60")
    // Neither an unrelated publication nor an unsigned agent receipt can dismiss our answer.
    try j.append(kind:"card.publish", actor:"host", subject:"card:" + uuidString(),
                 data:["supersedes":card], evidence:CardFile.evidence(base+"1", "foreign"))
    var ack: JSONObject = [
      "v":.int(2),"ts":.int(1),"seq":.int(1),"writer":.string(uuidString()),
      "actor":.string("builder"),"prev":.string(""),"subject":.string(card),
      "kind":.string("card.ack"),"evidence":.array([]),"data":.object(["answer":.string(line.id)])]
    ack["id"] = .string(try Data(JSONValue.object(ack).jcs().utf8).sha)
    try JournalDirectory(journal.dir).append(Data(JSONValue.object(ack).jcs().utf8),
      name:"events-2026-12-18.other.jsonl")
    #expect(try client.pending().first?.id == line.id)
    let token = try client.claim(line.id)
    #expect(throws: CardError.self) { try client.claim(line.id) }
    #expect(throws: CardError.self) { try client.ack(line.id, "wrong") }
    try client.ack(line.id, token)
    try FileManager.default.removeItem(at:journal.dir.appendingPathComponent("claims/"+line.id))
    #expect(try client.pending().isEmpty)
    #expect(throws: CardError.self) { try client.ack(line.id, token) }
    #expect(try JournalChecker.check(journal.location).errors.isEmpty)
    try old.write(to: file)
    #expect(throws: CardError.self) { try client.pending() }
  }

  @Test func interruptedReplay() throws {
    let t = try Temp()
    do {
      let j = try t.open()
      try j.append(kind:"card.answer",actor:"user",subject:"card:"+base+"1",
        data:["action":"review","batch":uuidString(),"of":"2","part":"docs","value":"yes"])
    }
    let s = CardStore(journal:try t.open())
    #expect(s.answers.isEmpty)
    #expect(s.message.contains("incomplete"))
  }

  @Test func selfReplacement() throws {
    let raw = try String(contentsOf:fixture(0), encoding:.utf8)
    let bad = raw.replacingOccurrences(of:"\"supersedes\": null",
      with:"\"supersedes\": \"card:"+base+"0\"")
    #expect(throws: ValidationError.self) { try CardValidator.decode(Data(bad.utf8)) }
  }
}
