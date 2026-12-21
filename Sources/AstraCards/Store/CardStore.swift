import Foundation
import Observation

@Observable @MainActor public final class ValueBox {
  public var value: JSONValue?
  init(_ value: JSONValue?) { self.value = value }
}
@MainActor @Observable public final class CardStore {
  public let journal: Journal
  public private(set) var documents = [String: CardDocument]()
  public var replaced = Set<String>()
  public var message = ""
  public private(set) var answers = [String: [String: [String: String]]]()
  public var staticCards = Set<String>()
  @ObservationIgnored var data = [String: JSONValue]()
  @ObservationIgnored var boxes = [String: [String: ValueBox]]()
  @ObservationIgnored var files = [String: URL]()
  @ObservationIgnored var hashes = [String: String]()
  public init(journal: Journal) {
    self.journal = journal
    let complete = JournalLine.completeBatches(journal.replay.filter { $0.kind == "card.answer" })
    for l in journal.replay {
      let id = String(l.subject.dropFirst(5))
      if l.kind == "card.publish" { hashes[id] = l.evidence.first?["sha256"]?.string }
      if l.kind == "card.answer" {
        guard complete.contains(l.data["batch"] ?? "") else {
          message = "An incomplete answer was skipped. Review the card and retry if needed."
          continue
        }
        record(id, l.data)
      }
    }
  }
  func record(_ id: String, _ fields: [String: String]) {
    let key = (fields["action"] ?? "") + "/" + (fields["part"] ?? "")
    answers[id, default: [:]][key] = fields
  }
  func accept(_ doc: CardDocument, _ url: URL, _ hash: String, _ fallback: Bool) {
    let id = doc.header.id
    hashes[id] = hash
    files[id] = url
    data[id] = doc.data
    documents[id] = doc
    if fallback { staticCards.insert(id) }
  }
  public func value(_ id: String, _ path: String) -> JSONValue? {
    if let box = boxes[id]?[path] { return box.value }
    let box = ValueBox(data[id]?.get(path))
    boxes[id, default: [:]][path] = box
    return box.value
  }
  public func set(_ id: String, _ path: String, _ v: JSONValue) {
    do {
      try data[id]?.set(path, v)
      for (p, box) in boxes[id] ?? [:]
      where p == path || p.hasPrefix(path + "/") || path.hasPrefix(p + "/") {
        box.value = data[id]?.get(p)
      }
    } catch { message = String(describing: error) }
  }
}
