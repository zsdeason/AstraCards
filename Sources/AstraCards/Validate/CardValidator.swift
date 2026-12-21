import Foundation

public struct ValidationError: Error, CustomStringConvertible {
  public let rule, pointer, message: String
  init(_ rule: String, _ pointer: String = "", _ message: String = "Invalid field") {
    self.rule = rule
    self.pointer = pointer
    self.message = message
  }
  public var description: String { "\(rule) \(pointer) \(message)" }
}
extension String {
  func matches(_ pattern: String) -> Bool {
    range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
  }
  var sensitive: Bool {
    range(of: #"[^\s@]+@[^\s@]+|[A-Za-z0-9+=]{24,}"#, options: .regularExpression) != nil
  }
  var uuid: Bool { UUID(uuidString: self)?.uuidString.lowercased() == self }
}
extension JSONValue {
  var strings: [String]? {
    guard let a = array else { return nil }
    let s = a.compactMap(\.string)
    return s.count == a.count ? s : nil
  }
  var scopeSafe: Bool {
    switch self {
    case .int, .string: return true
    case .array(let a): return a.allSatisfy(\.scopeSafe)
    case .object(let o): return o.values.allSatisfy(\.scopeSafe)
    default: return false
    }
  }
  func field(_ key: String) throws -> String {
    guard let s = self[key]?.string else {
      throw ValidationError("R00", "/" + key, "Expected string")
    }
    return s
  }
  func optional(_ k: String) throws -> String? {
    if self[k] == nil || self[k] == .null { return nil }
    return try field(k)
  }
  func list(_ k: String) throws -> [JSONValue] {
    guard let a = self[k]?.array else { throw ValidationError("R00", "/" + k, "Expected array") }
    return a
  }
  func ids(_ k: String) throws -> [String]? {
    guard let v = self[k], v != .null else { return nil }
    guard let a = v.strings else { throw ValidationError("R00", "/" + k) }
    return a
  }
}
extension Producer {
  public var raw: String { [agent, model, effort, build].joined(separator: " ") }
}
public enum CardValidator {
  public static func validate(bytes: Data, fileName: String) -> [ValidationError] {
    do {
      _ = try decode(bytes, fileName)
      return []
    } catch let e as ValidationError { return [e] } catch {
      return [ValidationError("R00", "", String(describing: error))]
    }
  }
  public static func decode(_ bytes: Data, _ fileName: String? = nil) throws -> CardDocument {
    guard bytes.count <= 262144 else { throw ValidationError("R04", "", "Over 256 KiB") }
    let v = try StrictJSON.parse(bytes)
    let schema = try v.field("schema")
    let catalog = try v.field("catalog")
    let id = try v.field("id")
    let title = try v.field("title")
    let fallback = try v.field("fallback")
    let root = try v.field("root")
    guard let e = v["envelope"], let p = e["producer"], let data = v["data"] else {
      throw ValidationError("R00")
    }
    let producer = try Producer(
      agent: p.field("agent"), model: p.field("model"), effort: p.field("effort"),
      build: p.field("build"))
    let inputs = try e.list("inputs").map {
      try Input(
        kind: $0.field("kind"), path: $0.optional("path"), sha256: $0.optional("sha256"),
        ref: $0.optional("ref"))
    }
    var claims: Claims?
    if let c = e["claims"], c != .null {
      guard c.object != nil else { throw ValidationError("R00", "/envelope/claims") }
      if case .bool(let flag) = c["sawUntrusted"] {
        claims = Claims(sawUntrusted: flag)
      } else if c["sawUntrusted"] != nil && c["sawUntrusted"] != .null {
        throw ValidationError("R00", "/envelope/claims/sawUntrusted")
      }
    }
    let header = try CardHeader(
      schema: schema, catalog: catalog, id: id, title: title, task: v.optional("task"),
      supersedes: v.optional("supersedes"),
      envelope: Envelope(producer: producer, inputs: inputs, claims: claims), fallback: fallback)
    let nodes = try v.list("nodes").map { item -> Node in
      let id = try item.field("id")
      let type = try item.field("type")
      var children = try item.ids("children") ?? []
      if let child = try item.optional("child") {
        guard item["children"] == nil else { throw ValidationError("R10", "/nodes") }
        children = [child]
      }
      var props = item.object!
      for k in ["id", "type", "children", "child"] { props[k] = nil }
      return Node(id: id, type: type, children: children, props: props)
    }
    let answers = try v.list("answers").map { item -> AnswerSpec in
      var number: NumberSpec?
      var text: TextSpec?
      if let n = item["number"], n != .null {
        guard let lo = n["min"]?.number, let hi = n["max"]?.number else {
          throw ValidationError("R00", "/answers/number")
        }
        number = try NumberSpec(path: n.field("path"), min: lo, max: hi, with: n.ids("with"))
      }
      if let t = item["text"], t != .null {
        guard case .int(let length) = t["maxLength"], length >= 0 else {
          throw ValidationError("R00", "/answers/text")
        }
        text = try TextSpec(path: t.field("path"), maxLength: Int(length))
      }
      return try AnswerSpec(
        action: item.field("action"), ids: item.ids("ids"), parts: item.ids("parts"),
        number: number, text: text, authorizes: item.optional("authorizes"),
        scope: item["scope"] == .null ? nil : item["scope"])
    }
    guard schema.matches(#"astra\.card/1(?:\.[0-9]+)?"#) else {
      throw ValidationError("R01", "/schema", "major-unsupported")
    }
    guard catalog.matches(#"astra\.catalog/1(?:\.[0-9]+)?"#), catalog.count <= 64 else {
      throw ValidationError("R02", "/catalog", "major-unsupported")
    }
    guard id.uuid, fileName == nil || fileName == id + ".card.json" else {
      throw ValidationError("R03", "/id", "Expected matching lowercase UUID")
    }
    guard (1...120).contains(title.count) else { throw ValidationError("R05", "/title") }
    guard (1...500).contains(fallback.count) else { throw ValidationError("R06", "/fallback") }
    guard nodes.contains(where: { $0.id == root }) else { throw ValidationError("R07", "/root") }
    guard Set(nodes.map(\.id)).count == nodes.count else { throw ValidationError("R08", "/nodes") }
    func identifiers(_ values: [String], _ path: String) throws {
      guard values.allSatisfy({ $0.matches("[a-z0-9][a-z0-9-]{0,22}") }) else {
        throw ValidationError("R09", path)
      }
    }
    for (i, n) in nodes.enumerated() {
      try identifiers([n.id] + n.children, "/nodes/\(i)/id")
      for k in ["options", "items", "parts"] {
        if let list = n.props[k]?.array {
          try identifiers(list.map { $0.string ?? $0["id"]?.string ?? "" }, "/nodes/\(i)/\(k)")
        }
      }
    }
    for (i, a) in answers.enumerated() {
      try identifiers(
        [a.action] + (a.ids ?? []) + (a.parts ?? []) + (a.number?.with ?? []), "/answers/\(i)")
    }
    guard nodes.count <= 2000 else { throw ValidationError("R10", "/nodes") }
    var parents = [String: String]()
    for n in nodes {
      for c in n.children {
        guard parents.updateValue(n.id, forKey: c) == nil else {
          throw ValidationError("R10", "/nodes", "Repeated child")
        }
      }
    }
    for id in nodes.map(\.id) + Array(parents.keys) {
      var at = id
      var depth = 1
      while let parent = parents[at] {
        depth += 1
        guard depth <= 24 else { throw ValidationError("R10", "/nodes", "Cycle or depth over 24") }
        at = parent
      }
    }
    for k in ["nodes", "data", "title", "fallback", "envelope"] {
      if let x = v[k] { try walk(x, "/" + k, false) }
    }
    guard answers.count <= 20 else { throw ValidationError("R12", "/answers") }
    guard Set(answers.map(\.action)).count == answers.count else {
      throw ValidationError("R09", "/answers", "Ambiguous action")
    }
    for (i, n) in nodes.enumerated() {
      let path = "/nodes/\(i)"
      let o = n.props
      guard (o["options"]?.array?.count ?? 0) <= 64, (o["items"]?.array?.count ?? 0) <= 200,
        (o["parts"]?.array?.count ?? 0) <= 200
      else { throw ValidationError("R12", path) }
      if o["answer"] != nil || ["decisionCard", "checklist"].contains(n.type) {
        guard let a = answers.first(where: { $0.action == o["answer"]?.string }) else {
          throw ValidationError("R13", path + "/answer")
        }
        if n.type == "decisionCard" {
          guard let opts = o["options"]?.array,
            opts.allSatisfy({ a.ids?.contains($0["id"]?.string ?? "") == true })
          else { throw ValidationError("R14", path + "/options") }
        }
      }
    }
    var paths = inputs.compactMap(\.path)
    let fields = [producer.agent, producer.model, producer.effort, producer.build]
    var logged = fields + [title]
    for (i, a) in answers.enumerated() {
      let path = "/answers/\(i)"
      guard (a.ids?.count ?? 0) <= 64, (a.parts?.count ?? 0) <= 200 else {
        throw ValidationError("R12", path)
      }
      if let n = a.number {
        guard n.min <= n.max, (n.with ?? []).allSatisfy({ a.ids?.contains($0) == true }) else {
          throw ValidationError("R15", path + "/number")
        }
      }
      if let s = a.authorizes {
        guard s.count <= 280 else { throw ValidationError("R16", path + "/authorizes") }
        logged.append(s)
      }
      if let scope = a.scope {
        guard scope.scopeSafe, let j = try? scope.jcs(), j.utf8.count <= 1024 else {
          throw ValidationError("R16", path + "/scope")
        }
        if let p = scope["paths"] {
          guard let list = p.strings else { throw ValidationError("R16", path + "/scope/paths") }
          paths += list
        }
      }
    }
    guard fields.allSatisfy({ $0.count <= 32 }), producer.build.count <= 16 else {
      throw ValidationError("R17", "/envelope/producer")
    }
    for s in logged {
      guard !s.sensitive, !["Traceback", "[INFO]", "System:", "User:"].contains(where: s.contains)
      else { throw ValidationError("R18", "", "Sensitive journal field") }
    }
    for path in paths {
      guard
        path == "START.md"
          || ["Projects/", "Operations/", "Orbit/"].contains(where: path.hasPrefix)
            && !path.contains("..") && !path.contains("\0")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
              $0.isEmpty || $0.hasPrefix(".")
            })
      else { throw ValidationError("R18", "", "Unsafe library path") }
    }
    if let t = header.task, !task(t) && !t.matches("orbit:[a-z0-9][a-z0-9-]{0,62}") {
      throw ValidationError("R19", "/task")
    }
    if let s = header.supersedes, s == "card:" + id || !(s.hasPrefix("card:") && String(s.dropFirst(5)).uuid) {
      throw ValidationError("R19", "/supersedes")
    }
    try walk(v["nodes"]!, "/nodes", true)
    for a in answers {
      if let n = a.number, (try? JSONValue.tokens(n.path)) == nil {
        throw ValidationError("R20", "/answers/number/path")
      }
    }
    for (i, n) in nodes.enumerated() where n.type == "button" {
      let error = ValidationError("R21", "/nodes/\(i)/action")
      guard let action = n.props["action"]?.object else { throw error }
      let keys = Set(action.keys)
      if keys == ["answer", "value"],
        answers.contains(where: {
          $0.action == action["answer"]?.string
            && $0.ids?.contains(action["value"]?.string ?? "") == true
        })
      {
        continue
      }
      if keys == ["nav", "task"], action["nav"]?.string == "openTask",
        task(action["task"]?.string ?? "")
      {
        continue
      }
      if keys == ["local", "path", "value"], action["local"]?.string == "set",
        let p = action["path"]?.string, (try? JSONValue.tokens(p)) != nil
      {
        continue
      }
      throw error
    }
    return try CardDocument(
      header: header, data: data, root: root, nodes: nodes, answers: answers,
      program: v.optional("program"), programLang: v.optional("programLang"))
  }
  static func task(_ s: String) -> Bool { s.hasPrefix("task:") && String(s.dropFirst(5)).uuid }
  static func walk(_ v: JSONValue, _ path: String, _ bindings: Bool) throws {
    if !bindings, let s = v.string, s.utf8.count > 4096 { throw ValidationError("R11", path) }
    if let o = v.object {
      if bindings, let b = o["$bind"] {
        guard let p = b.string, (try? JSONValue.tokens(p)) != nil else {
          throw ValidationError("R20", path + "/$bind")
        }
      }
      for k in o.keys {
        try walk(
          o[k]!,
          path + "/"
            + k.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1"),
          bindings)
      }
    }
    if let a = v.array { for (i, x) in a.enumerated() { try walk(x, path + "/\(i)", bindings) } }
  }
}
