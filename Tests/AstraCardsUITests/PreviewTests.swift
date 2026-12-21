import AppKit
import SwiftUI
import Testing

@testable import AstraCards
@testable import AstraCardsUI

/// Exercise the real renderer with a fixture and no persistent signing key.
@MainActor struct PreviewTests {
  @Test func decisionPreview() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CardStore(journal: try Journal(JournalLocation(url: dir), InMemoryKeyStore()))
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent(
        "AstraCardsTests/Fixtures/good/6b0f6c1e-2d0f-4c5c-9a51-6f0f3b1e8a10.card.json")
    // ImageRenderer cannot draw AppKit text fields. Preview the optional note disabled.
    var fixture = try StrictJSON.parse(Data(contentsOf: url))
    try fixture.set("/nodes/0/allowNote", .bool(false))
    try fixture.set("/data/choice", .string("cap-40"))
    let doc = try CardValidator.decode(Data(fixture.jcs().utf8))
    store.accept(doc, url, "preview", false)
    let root = RenderTree.resolve(doc, store)
    let view = VStack(alignment: .leading, spacing: 18) {
      Text("ASTRACARDS    /    DECISION").font(.caption.bold()).tracking(2).foregroundStyle(.cyan)
      NodeView(node: root, doc: doc, store: store, bridge: Bridge(store, SheetPresenter()))
    }
    .padding(32).frame(width: 580, alignment: .leading)
    .background(Color(red: 0.04, green: 0.07, blue: 0.16))
    .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 1160)
    #expect(image.height > 200)
    if let output = ProcessInfo.processInfo.environment["ASTRA_PREVIEW_PNG"] {
      let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: output), options: .atomic)
    }
  }
}
