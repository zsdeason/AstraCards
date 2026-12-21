import AppKit
import AstraCards
import SwiftUI

// Use the property wrapper on toolchains that ship SwiftUI without its macro plug-in.
private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor @Observable final class Session {
  var store: CardStore?
  var bridge: Bridge?
  var watcher: CardWatcher?
  var ingest: CardIngest?
  var error = ""
  final class Access {
    var urls = [URL]()
    deinit { for url in urls { url.stopAccessingSecurityScopedResource() } }
  }
  let scopes = Access()
  let presenter = SheetPresenter()
  let smoke = ProcessInfo.processInfo.environment["ASTRA_CARDS_SMOKE"] == "1"
  func folder(_ key: String, _ fallback: URL? = nil, present: @MainActor (NSOpenPanel) -> URL? = { $0.runModal() == .OK ? $0.url : nil }) throws -> URL {
    if let path = ProcessInfo.processInfo.environment[key], !path.isEmpty {
      return URL(fileURLWithPath: path)
    }
    var stale = false
    if let data = UserDefaults.standard.data(forKey: key),
      let url = try? URL(
        resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil,
        bookmarkDataIsStale: &stale), !stale, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    {
      if url.startAccessingSecurityScopedResource() { scopes.urls.append(url) }
      return url
    }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = fallback
    panel.message =
      fallback == nil
      ? "Choose the AstraCards library (read only)"
      : "Choose a separate private journal directory"
    guard let url = present(panel) else {
      throw CardError("Folder selection cancelled")
    }
    // Flight and the demo run outside App Sandbox. Ordinary bookmarks survive relaunch.
    let options: URL.BookmarkCreationOptions = []
    let data = try url.bookmarkData(
      options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    UserDefaults.standard.set(data, forKey: key)
    if url.startAccessingSecurityScopedResource() { scopes.urls.append(url) }
    return url
  }
  var featured: String?
  func start(_ feature: String?) async {
    guard store == nil else { return }
    do {
      let home = FileManager.default.homeDirectoryForCurrentUser
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString.lowercased())
      let lib = try LibraryRoot(
        url: smoke ? temp.appendingPathComponent("library") : folder("ASTRA_CARDS_LIBRARY"))
      func inside(_ url: URL) -> Bool {
        let a = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        let b = lib.url.path.lowercased()
        return a == b || a.hasPrefix(b + "/") || b == "/"
      }
      var fallback = home.appendingPathComponent("AstraCards/Journal")
      if inside(fallback) {
        fallback = home.appendingPathComponent("AstraCards-Journal")
        print("Using separate journal", fallback.path)
      }
      let url =
        try smoke ? temp.appendingPathComponent("journal") : folder("ASTRA_CARDS_JOURNAL", fallback)
      guard !inside(url) else { throw CardError("Choose a journal outside the library") }
      let keys: SigningKeyStore = smoke ? InMemoryKeyStore() : KeychainKeyStore()
      let journal = try await Task.detached { try Journal(JournalLocation(url: url), keys) }.value
      try journal.writeCapabilities()
      let s = CardStore(journal: journal)
      store = s
      bridge = Bridge(s, presenter)
      if let feature, let root = Bundle.main.resourceURL {
        let bundled = LibraryRoot(url: root)
        let source = bundled.cards.appendingPathComponent(feature + ".card.json")
        try await CardIngest(bundled, s).ingest(url: source)
        if s.documents[feature] != nil && !s.replaced.contains(feature) { featured = feature }
      }
      if smoke {
        print("SMOKE ready")
        return
      }
      let engine = CardIngest(lib, s)
      ingest = engine
      watcher = try CardWatcher(lib, engine)
      await engine.scanOnce(lib.cards)
    } catch {
      self.error = String(describing: error)
      print("Startup failed", error)
    }
  }
}

public struct CardsRootView: View {
  @ViewState private var session = Session()
  private let feature: String?
  private let briefing: (String?) -> AnyView
  public init(feature: String? = nil, briefing: @escaping (String?) -> AnyView = { _ in AnyView(EmptyView()) }) {
    self.feature = feature
    self.briefing = briefing
  }
  public var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if feature == nil {
        HStack {
          Text("AstraCards").font(.title.bold())
          Text("INBOX").tracking(3).foregroundStyle(.cyan)
          Spacer()
          if let s = session.store { Text("\(s.documents.count) live").foregroundStyle(.secondary) }
        }
      }
      if !session.error.isEmpty {
        Text(verbatim: session.error).foregroundStyle(.red)
        Button("Choose folders again") {
          for key in ["ASTRA_CARDS_LIBRARY", "ASTRA_CARDS_JOURNAL"] {
            UserDefaults.standard.removeObject(forKey: key)
          }
          session = Session()
          Task { await session.start(feature) }
        }
      }
      if let s = session.store, let b = session.bridge {
        if let alert = s.journal.alert { Text(verbatim: alert).foregroundStyle(.orange) }
        if !s.message.isEmpty { Text(verbatim: s.message).foregroundStyle(.orange) }
        ForEach(b.pending) { p in
          HStack {
            Text("Answer pending")
            Button("Undo") { p.undo() }
          }
        }
        ScrollView {
          LazyVStack(spacing: 16) {
            if let id = session.featured, let doc = s.documents[id] {
              VStack(spacing: 8) {
                if !s.replaced.contains(id) { briefing(s.answers[id]?["decide/"]?["batch"]) }
                Panel(doc: doc, store: s, bridge: b)
              }
            }
            if s.documents.isEmpty {
              ContentUnavailableView(
                "Waiting for cards", systemImage: "rectangle.stack",
                description: Text("Orbit/cards · local library"))
            }
            ForEach(s.documents.keys.filter { $0 != session.featured }.sorted(), id: \.self) { id in
              if let doc = s.documents[id] { Panel(doc: doc, store: s, bridge: b) }
            }
          }
        }
        Text(verbatim: "Key \(s.journal.kid)   \(s.journal.publicKey)").font(.caption.monospaced())
          .textSelection(.enabled)
      }
    }.padding(24).frame(minWidth: 600, minHeight: 520, alignment: .topLeading)
      .background(
        LinearGradient(
          colors: [
            Color(red: 0.035, green: 0.065, blue: 0.14), Color(red: 0.10, green: 0.065, blue: 0.18),
          ], startPoint: .topLeading, endPoint: .bottomTrailing)
      )
      .preferredColorScheme(.dark).tint(.cyan)
      .task { await session.start(feature) }
      .sheet(
        isPresented: Binding(
          get: { session.presenter.request != nil },
          set: { if !$0 { session.presenter.finish(false) } })
      ) {
        if let q = session.presenter.request {
          ConfirmationSheet(q: q, presenter: session.presenter)
        }
      }
  }
}
private struct Panel: View {
  let doc: CardDocument, store: CardStore, bridge: Bridge
  @ViewState var shown = false
  var body: some View {
    let start = Date()
    let h = doc.header
    let id = h.id
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: h.title).font(.title2.bold())
      HStack {
        Text("unverified producer").font(.caption).bold().foregroundStyle(.red).padding(5).background(
          .red.opacity(0.12), in: Capsule())
        if store.staticCards.contains(id) { Text("static view").foregroundStyle(.orange) }
        let producer = h.envelope.producer
        Text(verbatim: [producer.agent, producer.model, producer.effort, producer.build]
          .filter { $0 != "unknown" }.joined(separator: " · ")).font(.caption.monospaced())
          .help(producer.raw)
      }
      DisclosureGroup("Inputs and evidence") {
        if let task = h.task { Text(verbatim: task).font(.caption.monospaced()).textSelection(.enabled) }
        ForEach(h.envelope.inputs.indices, id: \.self) { i in
          let input = h.envelope.inputs[i]
          Text(
            verbatim: [input.kind, input.path, input.ref, input.sha256].compactMap { $0 }.joined(
              separator: " · ")
          ).textSelection(.enabled)
        }
      }
      Text(
        store.replaced.contains(id)
          ? "Evidence changed · answers blocked" : "Card fingerprint recorded · inputs unverified"
      ).font(.caption).foregroundStyle(.secondary)
      let decisions = Set(
        doc.nodes.filter { $0.type == "decisionCard" }.compactMap { $0.props["answer"]?.string })
      let otherAnswers =
        store.answers[id]?.values.filter { !decisions.contains($0["action"] ?? "") } ?? []
      if !otherAnswers.isEmpty {
        Text(
          verbatim: "Answered · "
            + otherAnswers.compactMap { $0["value"] }.joined(separator: ", ")
        ).foregroundStyle(.cyan).bold()
      }
      Divider()
      NodeView(node: RenderTree.resolve(doc, store), doc: doc, store: store, bridge: bridge)
    }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(
      .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16)
    ).clipped()
      .onAppear {
        if !shown {
          shown = true
          print("render", id, -start.timeIntervalSinceNow * 1000)
        }
      }
  }
}
