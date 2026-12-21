import SwiftUI
import Testing

@testable import AstraCards
@testable import AstraCardsUI

@MainActor struct RenderTests {
  @Test func tree() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString.lowercased())
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = CardStore(journal: try Journal(JournalLocation(url: dir), InMemoryKeyStore()))
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent(
        "AstraCardsTests/Fixtures/good/6b0f6c1e-2d0f-4c5c-9a51-6f0f3b1e8a10.card.json")
    var v = try StrictJSON.parse(Data(contentsOf: url))
    try v.set(
      "/nodes",
      .array([
        .object([
          "id": .string("root"), "type": .string("stack"),
          "children": .array([.string("label"), .string("missing")]),
        ]),
        .object([
          "id": .string("label"), "type": .string("text"),
          "markdown": .string("[Read](https://example.org)"),
          "enabledWhen": .object(["$bind": .string("/ceiling"), "lt": .int(30)]),
        ]),
      ]))
    let d = try CardValidator.decode(Data(v.jcs().utf8))
    s.accept(d, url, "x", false)
    let tree = RenderTree.resolve(d, s)
    #expect(!tree.children[0].enabled && tree.children[1].placeholder)
    #expect(
      tree.children[0].markdown?.runs.allSatisfy { $0.link == nil && $0.imageURL == nil } == true)
    let start = Date()
    let renderer = ImageRenderer(
      content: NodeView(node: tree, doc: d, store: s, bridge: Bridge(s, SheetPresenter())).frame(
        width: 400, height: 200))
    #expect(renderer.cgImage != nil)
    print("MEASURE image", -start.timeIntervalSinceNow * 1000)
    s.set(d.header.id, "/ceiling", .int(25))
    #expect(RenderTree.resolve(d, s).children[0].enabled)
  }
}
