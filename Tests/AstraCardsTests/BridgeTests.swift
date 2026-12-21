import Foundation
import Testing

@testable import AstraCards

@MainActor struct AutoConfirm: ConfirmationPresenter {
  func confirm(_ request: ConfirmRequest) async -> Bool { true }
}
@MainActor struct AutoCancel: ConfirmationPresenter {
  func confirm(_ request: ConfirmRequest) async -> Bool { false }
}
extension SubmitResult {
  var failed: Bool {
    if case .refused = self { return true }
    return false
  }
}
@MainActor struct BridgeTests {
  @Test func proof() async throws {
    let t = try Temp()
    let lib = try Temp()
    let id = base + "0"
    let url = try lib.drop()
    do {
      let s = CardStore(journal: try t.open())
      try await CardIngest(lib.lib, s).ingest(url: url)
      let b = Bridge(s, AutoConfirm())
      for (v, n) in [("other", nil), ("free text", nil), ("custom", 81.0), ("cap-40", 55)] {
        let result = await b.submit(cardID: id, action: "decide", items: [(nil, v, n)], note: nil)
        #expect(result.failed)
      }
      let items: [Item] = [(nil, "cap-40", nil)]
      let note = await b.submit(cardID: id, action: "decide", items: items, note: "a@example.org")
      #expect(note.failed)
      let forged = await b.call(cardID: id, token: Data(count: 16), args: Data("{}".utf8))
      #expect(forged == nil)
      let cancel = await Bridge(s, AutoCancel()).submit(
        cardID: id, action: "decide", items: items, note: nil)
      guard case .cancelled = cancel else {
        Issue.record("Expected Cancel")
        return
      }
      #expect(try JournalChecker.check(t.location).lines.count == 1)
      let result = await b.submit(cardID: id, action: "decide", items: items, note: nil)
      guard case .written(let ids) = result else {
        Issue.record("No answer")
        return
      }
      let report = try JournalChecker.check(t.location)
      #expect(report.errors.isEmpty && report.lines.count == 2 && ids == [report.lines.last!.id])
      #expect(
        try AnswerReader.read(report, card: "card:" + id).first?.contains(
          "decide value=cap-40 confirmed=sheet sig=unpinned batch=complete") == true)
      try Data().write(to: url)
      let changed = await b.submit(cardID: id, action: "decide", items: items, note: nil)
      #expect(changed.failed && s.replaced.contains(id))
    }
    let again = CardStore(journal: try t.open())
    #expect(again.answers[id]?["decide/"]?["value"] == "cap-40")
  }
  @Test func hold() async throws {
    let t = try Temp()
    let lib = try Temp()
    let s = CardStore(journal: try t.open())
    let ingest = CardIngest(lib.lib, s)
    try await ingest.ingest(url: lib.drop(2))
    #expect(s.staticCards.contains(base + "2") && s.documents[base + "2"]?.root == "root")
    try await ingest.ingest(url: lib.drop(1))
    let b = Bridge(s, AutoConfirm(), undoHoldMs: 100)
    for undo in [true, false] {
      let result = await b.submit(
        cardID: base + "1", action: "review", items: [("docs", "yes", nil)], note: nil)
      guard case .pending(let p) = result else {
        Issue.record("No hold")
        return
      }
      #expect(try JournalChecker.check(t.location).lines.count == 2)
      if undo { p.undo() }
      try await Task.sleep(for: .milliseconds(160))
      #expect(try JournalChecker.check(t.location).lines.count == (undo ? 2 : 3))
    }
  }
}

@MainActor private final class CountingPresenter: ConfirmationPresenter {
  var count = 0
  func confirm(_ request: ConfirmRequest) async -> Bool {
    count += 1
    await Task.yield()
    return true
  }
}

extension BridgeTests {
  @Test func decisionRetriesAndChanges() async throws {
    let t = try Temp()
    let lib = try Temp()
    let id = base + "0"
    let url = try lib.drop()
    let presenter = CountingPresenter()
    let choice: [Item] = [(nil, "cap-40", nil)]
    do {
      let store = CardStore(journal: try t.open())
      try await CardIngest(lib.lib, store).ingest(url: url)
      let bridge = Bridge(store, presenter)
      let first = Task {
        await bridge.submit(cardID: id, action: "decide", items: choice, note: nil)
      }
      let second = Task {
        await bridge.submit(cardID: id, action: "decide", items: choice, note: nil)
      }
      _ = await (first.value, second.value)
      #expect(presenter.count == 1)
      #expect(try JournalChecker.check(t.location).lines.count == 2)
    }
    let store = CardStore(journal: try t.open())
    try await CardIngest(lib.lib, store).ingest(url: url)
    let bridge = Bridge(store, presenter)
    let repeated = await bridge.submit(cardID: id, action: "decide", items: choice, note: nil)
    #expect(repeated.failed)
    #expect(presenter.count == 1)
    let changed = await bridge.submit(
      cardID: id, action: "decide", items: [(nil, "cap-60", nil)], note: nil)
    guard case .written = changed else {
      Issue.record("New choice must be confirmable")
      return
    }
    #expect(presenter.count == 2)
    #expect(store.answers[id]?["decide/"]?["value"] == "cap-60")
    #expect(try JournalChecker.check(t.location).lines.count == 3)
  }
}

extension BridgeTests {
  @Test func localReviewCanBeUndoneBeforePersistence() async throws {
    let lib = try Temp()
    let url = try lib.drop(4)
    let id = base + "4"
    let t = try Temp()
    let store = CardStore(journal: try t.open())
    try await CardIngest(lib.lib, store).ingest(url: url)
    let bridge = Bridge(store, AutoCancel(), undoHoldMs: 80)
    for cancel in [true, false] {
      let result = await bridge.submit(cardID: id, action: "decide", items: [(nil, "impact", nil)], note: nil)
      guard case .pending(let pending) = result else { Issue.record("Expected local hold"); return }
      #expect(store.answers[id] == nil)
      if cancel { pending.undo() }
      try await Task.sleep(for: .milliseconds(180))
      #expect((store.answers[id] == nil) == cancel)
    }
    let restored = CardStore(journal: try t.open())
    #expect(restored.answers[id]?["decide/"]?["value"] == "impact")
    #expect(try JournalChecker.check(t.location).lines.count == 2)
  }
}
