import Foundation

public enum AnswerReader {
  public static func read(
    _ report: JournalReport, card: String? = nil, task: String? = nil, json: Bool = false
  ) throws -> [String] {
    guard report.errors.isEmpty else { throw CardError(report.summary) }
    let lines = report.own.filter {
      $0.kind == "card.answer" && (card == nil || $0.subject == card)
        && (task == nil || $0.data["task"] == task)
    }
    let batches = JournalLine.completeBatches(lines)
    return try lines.map { l in
      let d = l.data
      let signature = report.pinned ? "ok" : "unpinned"
      let state = batches.contains(d["batch"] ?? "") ? "complete" : "partial"
      if json {
        return try JSONValue.object([
          "format": .int(1), "line": l.raw, "sig": .string(signature), "batch": .string(state),
        ]).jcs()
      }
      let fields = ["value", "part", "number", "confirmed"].compactMap { k in
        d[k].map { " \(k)=\($0)" }
      }.joined()
      return (d["action"] ?? "") + fields
        + " sig=\(signature) batch=\(state) line=\(l.id.prefix(12))"
    }
  }
}

extension JournalLine {
  static func completeBatches(_ answers: [JournalLine]) -> Set<String> {
    let groups = Dictionary(grouping: answers) { $0.data["batch"] ?? "" }
    return Set(groups.compactMap { key, rows in
      guard key.uuid, let first = rows.first, Int(first.data["of"] ?? "") == rows.count,
        Set(rows.map { $0.data["part"] }).count == rows.count,
        rows.allSatisfy({
          $0.subject == first.subject && $0.data["action"] == first.data["action"]
            && $0.data["of"] == first.data["of"] && $0.evidence == first.evidence
            && ($0.data["authorizes"] == nil || $0.data["confirmed"] == "sheet")
        }) else { return nil }
      return key
    })
  }
}
