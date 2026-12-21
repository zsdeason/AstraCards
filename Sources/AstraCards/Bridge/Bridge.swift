import Foundation
import Observation

public typealias Item = (part: String?, value: String?, number: Double?)
public struct ConfirmRequest {
  public let trustBanner, producer, title, capability, literalPayload: String
  public let authorizes, scope: String?
}
@MainActor public protocol ConfirmationPresenter {
  func confirm(_ request: ConfirmRequest) async -> Bool
}
public enum SubmitResult {
  case written([String])
  case pending(PendingBatch)
  case cancelled
  case refused(String)
}
@MainActor public final class PendingBatch: Identifiable {
  public let id = UUID()
  var task: Task<Void, Never>?
  public func undo() { task?.cancel() }
}
enum Effect { case ui, navigate, record, authorize }
struct CapabilityToken {
  let cardID, capability: String
  var maxUses: Int
}
@MainActor @Observable public final class Bridge {
  let store: CardStore, presenter: ConfirmationPresenter, hold: Int
  public private(set) var pending = [PendingBatch]()
  private var active = Set<String>()
  public func isSubmitting(_ card: String, _ action: String) -> Bool {
    active.contains(card + "/" + action)
  }
  private var tokens = [Data: CapabilityToken]()
  private var calls = [ContinuousClock.Instant]()
  public init(_ store: CardStore, _ presenter: ConfirmationPresenter, undoHoldMs: Int = 10000) {
    self.store = store
    self.presenter = presenter
    hold = undoHoldMs
  }
  func issue(_ id: String, _ capability: String, _ uses: Int) -> Data {
    let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    tokens[key] = CapabilityToken(cardID: id, capability: capability, maxUses: uses)
    return key
  }
  func request(_ d: CardDocument, _ capability: String, _ payload: String, _ a: AnswerSpec? = nil)
    throws -> ConfirmRequest
  {
    try ConfirmRequest(
      trustBanner: "unverified producer", producer: d.header.envelope.producer.raw,
      title: d.header.title, capability: capability, literalPayload: payload,
      authorizes: a?.authorizes, scope: a?.scope?.jcs())
  }
  func rows(_ doc: CardDocument, _ a: AnswerSpec, _ items: [Item], _ note: String?) throws
    -> [[String: String]]
  {
    guard !items.isEmpty, items.count <= max(1, a.parts?.count ?? 0),
      Set(items.map(\.part)).count == items.count, a.text == nil
    else { throw CardError("Invalid or unsupported items") }
    if let note, note.count > 280 || note.sensitive {
      throw CardError("Use at most 280 characters and remove email addresses or long identifiers.")
    }
    let batch = uuidString()
    return try items.map { item in
      var row = ["action": a.action, "batch": batch, "of": String(items.count)]
      guard a.parts == nil && item.part == nil || a.parts?.contains(item.part ?? "") == true,
        a.ids == nil && item.value == nil || a.ids?.contains(item.value ?? "") == true
      else { throw CardError("Undeclared answer") }
      row["part"] = item.part
      row["value"] = item.value
      row["task"] = doc.header.task
      row["note"] = note
      if let n = a.number, n.with?.contains(item.value ?? "") ?? true {
        guard let x = item.number, x >= n.min, x <= n.max, x.isFinite else {
          throw CardError("Number out of range")
        }
        let s = Int64(exactly: x).map { String($0) } ?? String(x)
        guard s.count <= 16, !s.contains("e") else { throw CardError("Unsupported number") }
        row["number"] = s
      } else if item.number != nil {
        throw CardError("Unexpected number")
      }
      row["authorizes"] = a.authorizes
      row["scope"] = try a.scope?.jcs()
      return row
    }
  }
  private func verifiedHash(_ id: String) throws -> String {
    guard let url = store.files[id], let hash = store.hashes[id], !store.replaced.contains(id),
      (try? CardFile(url).read().sha) == hash
    else {
      store.replaced.insert(id)
      throw CardError("Card replaced or missing")
    }
    return hash
  }
  func write(_ id: String, _ rows: [[String: String]]) throws -> [String] {
    let hash = try verifiedHash(id)
    let lines = try rows.map { row in
      try store.journal.append(
        kind: "card.answer", actor: "user", subject: "card:" + id, data: row,
        evidence: CardFile.evidence(id, hash))
    }
    for row in rows { store.record(id, row) }
    return lines
  }
  public func submit(cardID id: String, action: String, items: [Item], note: String?) async
    -> SubmitResult
  {
    guard let doc = store.documents[id], let a = doc.answers.first(where: { $0.action == action }),
      !store.replaced.contains(id), !store.journal.readOnly
    else { return .refused("Card unavailable or action undeclared") }
    do {
      var batch = try rows(doc, a, items, note)
      let key = id + "/" + action
      guard active.insert(key).inserted else { return .refused("Already submitting this answer.") }
      var holding = false
      defer { if !holding { active.remove(key) } }
      // Check before asking for consent, then recheck at commit after any sheet or hold.
      _ = try verifiedHash(id)
      if doc.nodes.contains(where: {
        $0.type == "decisionCard" && $0.props["answer"]?.string == action
      }),
        let saved = store.answers[id]?[action + "/"], let row = batch.first,
        ["value", "number", "note"].allSatisfy({ saved[$0] == row[$0] })
      {
        return .refused("Already saved. Choose a different answer or edit your note.")
      }
      if a.authorizes != nil {
        let payload = try String(
          decoding: JSONSerialization.data(
            withJSONObject: batch, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
        guard try await presenter.confirm(request(doc, "card.authorize", payload, a)) else {
          return .cancelled
        }
        for i in batch.indices { batch[i]["confirmed"] = "sheet" }
        return .written(try write(id, batch))
      }
      let p = PendingBatch()
      holding = true
      pending.append(p)
      p.task = Task {
        defer {
          active.remove(key)
          pending.removeAll { $0.id == p.id }
        }
        do {
          try await Task.sleep(for: .milliseconds(hold))
          try Task.checkCancellation()
          _ = try write(id, batch)
        } catch is CancellationError {} catch { store.message = String(describing: error) }
      }
      return .pending(p)
    } catch { return .refused(String(describing: error)) }
  }
  public func call(cardID id: String, token: Data, args: Data) async -> Data? {
    let now = ContinuousClock.now
    calls.removeAll { $0.duration(to: now) >= .seconds(1) }
    guard calls.count < 10 else { return nil }
    calls.append(now)
    guard var t = tokens[token], t.cardID == id, t.maxUses > 0, let doc = store.documents[id],
      args.count <= 262144, let v = try? StrictJSON.parse(args)
    else { return nil }
    t.maxUses -= 1
    tokens[token] = t
    switch t.capability {
    case "local.set", "local.toggle":
      guard let path = v["path"]?.string else { return nil }
      if t.capability == "local.toggle" {
        store.set(id, path, .bool(store.value(id, path) != .bool(true)))
      } else if let x = v["value"] {
        store.set(id, path, x)
      } else {
        return nil
      }
    case "nav.openTask":
      guard let task = v["task"]?.string, CardValidator.task(task) else { return nil }
      print("openTask", task)
    case "clipboard.copy", "handoff.queue":
      guard let q = try? request(doc, t.capability, String(decoding: args, as: UTF8.self)),
        await presenter.confirm(q)
      else { return nil }
      return Data("notBuilt".utf8)
    case "card.record", "card.authorize":
      guard let name = v["action"]?.string, let a = doc.answers.first(where: { $0.action == name }),
        (a.authorizes != nil) == (t.capability == "card.authorize"),
        !doc.nodes.contains(where: {
          ["decisionCard", "checklist"].contains($0.type) && $0.props["answer"]?.string == name
        }), let items = v["items"]?.array
      else { return nil }
      let r = await submit(
        cardID: id, action: name,
        items: items.map { ($0["part"]?.string, $0["value"]?.string, $0["number"]?.number) },
        note: nil)
      switch r {
      case .written, .pending: break
      default: return nil
      }
    default: return nil
    }
    return Data("ok".utf8)
  }
}
