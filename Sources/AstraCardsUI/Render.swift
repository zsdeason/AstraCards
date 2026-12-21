import AstraCards
import SwiftUI

// Use the property wrapper on toolchains that ship SwiftUI without its macro plug-in.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct ResolvedNode {
  let id, type: String
  let props: JSONObject
  let children: [ResolvedNode]
  let visible, enabled, placeholder: Bool
  let markdown: AttributedString?
}
@MainActor enum RenderTree {
  static func resolve(_ doc: CardDocument, _ store: CardStore) -> ResolvedNode {
    let nodes = Dictionary(uniqueKeysWithValues: doc.nodes.map { ($0.id, $0) })
    func value(_ v: JSONValue?) -> JSONValue? {
      if let path = v?["$bind"]?.string { return store.value(doc.header.id, path) }
      return v
    }
    func predicate(_ condition: JSONValue?) -> Bool {
      guard let c = condition else { return true }
      let v = value(c) ?? .null
      if let x = c["eq"] { return v == x }
      if let x = c["ne"] { return v != x }
      if let a = c["in"]?.array { return a.contains(v) }
      if let x = c["empty"] {
        return x
          == .bool(
            v == .null || v.string == "" || v.array?.isEmpty == true
              || v.object?.keys.isEmpty == true)
      }
      guard let n = v.number else { return false }
      if let x = c["lt"]?.number { return n < x }
      if let x = c["gt"]?.number { return n > x }
      return false
    }
    func visit(_ id: String) -> ResolvedNode {
      let n = nodes[id]
      var props: JSONObject = n?.props ?? [:]
      let visible = predicate(props["visibleWhen"])
      let enabled = predicate(props["enabledWhen"])
      for key in props.keys {
        if let path = props[key]?["$bind"]?.string {
          props[key] = store.value(doc.header.id, path)
        }
      }
      var markdown: AttributedString?
      if let source = props["markdown"]?.string
        ?? (props["markdown"] == .bool(true) ? props["text"]?.string : nil),
        var a = try? AttributedString(
          markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
      {
        a.link = nil
        a.imageURL = nil
        markdown = a
      }
      return ResolvedNode(
        id: id, type: n?.type ?? "", props: props, children: (n?.children ?? []).map(visit),
        visible: visible, enabled: enabled, placeholder: n == nil, markdown: markdown)
    }
    return visit(doc.root)
  }
}

@MainActor struct NodeView: View {
  let node: ResolvedNode, doc: CardDocument, store: CardStore, bridge: Bridge
  @ViewState private var editingBatch: String?
  @ViewState private var selection = ""
  @ViewState private var note = ""
  @ViewState private var checked = Set<String>()
  @ViewState private var error = ""
  @ViewState private var local: JSONValue?
  var id: String { doc.header.id }
  var p: JSONObject { node.props }
  var action: String { p["answer"]?.string ?? "" }
  var spec: AnswerSpec? { doc.answers.first { $0.action == action } }
  func path(_ key: String) -> String? {
    doc.nodes.first { $0.id == node.id }?.props[key]?["$bind"]?.string
  }
  func update(_ key: String, _ v: JSONValue) {
    if let path = path(key) { store.set(id, path, v) } else { local = v }
  }
  func submit(_ a: String, _ items: [Item]) {
    Task {
      error = ""
      let result = await bridge.submit(
        cardID: id, action: a, items: items, note: note.isEmpty ? nil : note)
      if case .refused(let reason) = result { error = reason }
    }
  }
  var children: some View {
    ForEach(node.children, id: \.id) { child in
      NodeView(node: child, doc: doc, store: store, bridge: bridge).id(child.id)
    }
  }
  var label: String { p["label"]?.string ?? "" }
  var body: some View {
    if node.visible {
      VStack(alignment: .leading, spacing: 10) {
        switch node.type {
        case "stack":
          if p["direction"]?.string == "horizontal" { HStack { children } } else { children }
        case "text":
          if let a = node.markdown { Text(a) } else { Text(verbatim: p["text"]?.string ?? "") }
        case "divider": Divider()
        case "badge":
          Text(verbatim: p["text"]?.string ?? label).font(.caption.bold()).padding(6).background(
            .purple.opacity(0.35), in: Capsule())
        case "taskChip":
          Text(verbatim: p["task"]?.string ?? doc.header.task ?? "").font(.caption.monospaced())
        case "toggle":
          Toggle(
            isOn: Binding(
              get: { (local ?? p["value"]) == .bool(true) }, set: { update("value", .bool($0)) })
          ) { Text(verbatim: label) }
        case "slider", "meter": rangeControl
        case "decisionCard": decision
        case "checklist": checklist
        case "button":
          Button {
            button()
          } label: {
            Text(verbatim: label)
          }
        default:
          Text(
            verbatim: node.placeholder
              ? "Waiting for \(node.id)" : "Unsupported component · \(node.type)"
          ).foregroundStyle(.secondary)
          Text(
            verbatim: p["text"]?.string ?? p["label"]?.string ?? p["fallback"]?.string
              ?? doc.header.fallback)
        }
        if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
      }.disabled(!node.enabled)
    }
  }
  @ViewBuilder var rangeControl: some View {
    let lo = p["min"]?.number ?? 0
    let hi = p["max"]?.number ?? 100
    let step = p["step"]?.number ?? 1
    let x = min(hi, max(lo, (local ?? p["value"])?.number ?? lo))
    Text(verbatim: "\(label)  \(x.formatted())")
    if hi > lo, (hi - lo).isFinite, step > 0, (hi - lo) / step < 1e7 {
      if node.type == "meter" {
        ProgressView(value: x - lo, total: hi - lo)
      } else {
        Slider(
          value: Binding(get: { x }, set: { update("value", .double($0)) }), in: lo...hi,
          step: min(step, hi - lo))
      }
    }
  }
  @ViewBuilder var decision: some View {
    if let saved = store.answers[id]?[action + "/"], let batch = saved["batch"],
      editingBatch != batch
    {
      let value = saved["value"] ?? ""
      let option = p["options"]?.array?.first { $0["id"]?.string == value }
      let title = store.replaced.contains(id) ? value : option?["label"]?.string ?? value
      VStack(alignment: .leading, spacing: 10) {
        Label("Answer saved", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(
          .cyan)
        Text(verbatim: p["question"]?.string ?? "").foregroundStyle(.secondary)
        Text(verbatim: [title, saved["number"]].compactMap { $0 }.joined(separator: " · "))
          .font(.title2.bold())
        Text("Recorded in the local journal. No project files were changed.").font(.callout)
        if !store.replaced.contains(id) && !store.journal.readOnly {
          Button("Change answer") {
            error = ""
            selection = value
            if let binding = path("selection") { store.set(id, binding, .string(value)) }
            if let number = saved["number"].flatMap(Double.init), let n = spec?.number {
              store.set(id, n.path, .double(number))
            }
            note = saved["note"] ?? ""
            editingBatch = batch
          }
        }
      }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    } else {
      decisionForm.disabled(bridge.isSubmitting(id, action))
      if editingBatch != nil {
        Button("Keep saved answer") {
          editingBatch = nil
          error = ""
        }
      }
    }
  }
  var decisionForm: some View {
    let chosen = p["selection"]?.string ?? selection
    let options = p["options"]?.array ?? []
    return VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: p["question"]?.string ?? "").font(.title3.weight(.medium))
      ForEach(options.indices, id: \.self) { i in
        let o = options[i]
        let key = o["id"]?.string ?? ""
        Button {
          selection = key
          if let path = path("selection") { store.set(id, path, .string(key)) }
        } label: {
          HStack {
            Image(systemName: chosen == key ? "checkmark.circle.fill" : "circle").foregroundStyle(
              .cyan)
            VStack(alignment: .leading) {
              Text(verbatim: o["label"]?.string ?? key).bold()
              Text(
                verbatim: [o["pros"]?.string, o["cons"]?.string].compactMap { $0 }.joined(
                  separator: " · ")
              ).foregroundStyle(.secondary)
            }
            Spacer()
            if o["recommended"] == .bool(true) {
              Text("Recommended").font(.caption).foregroundStyle(.cyan)
            }
          }.padding(12).background(
            .cyan.opacity(chosen == key ? 0.18 : 0.05), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
      }
      children
      if p["allowNote"] == .bool(true) { TextField("Optional note", text: $note) }
      Button(editingBatch == nil ? "Submit" : "Review change") {
        var number: Double?
        if let n = spec?.number, n.with?.contains(chosen) ?? true {
          number = store.value(id, n.path)?.number
        }
        submit(action, [(nil, chosen, number)])
      }.buttonStyle(.borderedProminent).disabled(
        chosen.isEmpty || store.replaced.contains(id) || store.journal.readOnly)
    }
  }
  var checklist: some View {
    let items = p["items"]?.array ?? []
    return VStack(alignment: .leading) {
      ForEach(items.indices, id: \.self) { i in
        let k = items[i]["id"]?.string ?? ""
        Toggle(
          isOn: Binding(
            get: { checked.contains(k) },
            set: { if $0 { checked.insert(k) } else { checked.remove(k) } })
        ) { Text(verbatim: items[i]["label"]?.string ?? k) }
      }
      Button("Submit") {
        submit(
          action,
          items.compactMap { v -> Item? in
            guard let k = v["id"]?.string else { return nil }
            return (k, checked.contains(k) ? spec?.ids?.first : spec?.ids?.last, nil)
          })
      }.disabled(store.replaced.contains(id) || store.journal.readOnly)
    }
  }
  func button() {
    guard let a = p["action"] else { return }
    if let path = a["path"]?.string, let value = a["value"] {
      store.set(id, path, value)
    } else if let task = a["task"]?.string {
      print("openTask", task)
    } else if let name = a["answer"]?.string,
      !doc.nodes.contains(where: {
        ["decisionCard", "checklist"].contains($0.type) && $0.props["answer"]?.string == name
      })
    {
      submit(name, [(nil, a["value"]?.string, nil)])
    }
  }
}
