import CryptoKit
import Foundation

public struct JournalLine {
  public let id, kind, subject, writer, prev: String
  public let seq, ts: Int64
  public let data: [String: String]
  public let evidence: [JSONValue]
  let raw: JSONValue
  init(_ value: JSONValue, key: Curve25519.Signing.PublicKey, kid: String, app: String) throws {
    guard var body = value.object, value["v"] == .int(2), case .int(let sequence) = value["seq"],
      case .int(let timestamp) = value["ts"], let fields = value["data"]?.object,
      let records = value["evidence"]?.array, records.count <= 8,
      records.allSatisfy({ $0["path"]?.string != nil && $0["sha256"]?.string != nil })
    else { throw CardError("Invalid v2 fields") }
    raw = value
    seq = sequence
    ts = timestamp
    evidence = records
    id = try value.field("id")
    kind = try value.field("kind")
    subject = try value.field("subject")
    writer = try value.field("writer")
    prev = try value.field("prev")
    var dict = [String: String]()
    for k in fields.keys {
      guard let s = fields[k]?.string, dict.updateValue(s, forKey: k) == nil else {
        throw CardError("Invalid data")
      }
    }
    data = dict
    let actor = try value.field("actor")
    body["id"] = nil
    body["sig"] = nil
    let bytes = try Data(JSONValue.object(body).jcs().utf8)
    guard id == bytes.sha else { throw CardError("Wrong id") }
    if writer == app || actor == "host" || actor == "user" || kind == "card.answer"
      || kind == "card.publish"
    {
      guard writer == app, value["kid"]?.string == kid, let s = value["sig"]?.string,
        let sig = Data(base64Encoded: s), key.isValidSignature(sig, for: bytes)
      else { throw CardError("Invalid app signature") }
    }
  }
}
public struct JournalReport {
  public var lines = [JournalLine](), errors = [String]()
  public var torn = 0
  let kid: String, pinned: Bool, writer: String
  var own: [JournalLine] { lines.filter { $0.writer == writer } }
  public var summary: String {
    if !errors.isEmpty { return errors.map { "FAIL " + $0 }.joined(separator: "\n") }
    return
      "PASS: \(lines.count) lines, \(own.count) app lines verified, \(torn) torn, 0 rejected, key=\(kid) pinned=\(pinned ? "yes":"no")"
  }
}
public enum JournalChecker {
  public static func check(_ location: JournalLocation, pin: String? = nil) throws -> JournalReport
  {
    let dir = try JournalDirectory(location.url)
    let (pub, writer) = try dir.publicFile()
    if let pin, pin != pub.base64EncodedString() { throw CardError("Pinned key mismatch") }
    return try replay(dir, pub, writer, pin != nil)
  }
  static func replay(_ dir: JournalDirectory, _ pub: Data, _ writer: String, _ pinned: Bool) throws
    -> JournalReport
  {
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: pub)
    let kid = String(pub.sha.prefix(16))
    var r = JournalReport(kid: kid, pinned: pinned, writer: writer)
    var seen = Set<String>()
    var count = 0
    let torn = try dir.scan { bytes in
      count += 1
      guard let value = try? StrictJSON.parse(bytes) else {
        r.torn += 1
        return
      }
      do {
        guard try Data(value.jcs().utf8) == bytes else { throw CardError("Noncanonical JSON") }
        let line = try JournalLine(value, key: key, kid: kid, app: writer)
        if seen.insert(line.id).inserted { r.lines.append(line) }
      } catch { r.errors.append("Line \(count) \(error)") }
    }
    r.torn += torn
    r.lines.sort { a, b in
      if a.writer == writer { return b.writer != writer || a.seq < b.seq }
      if b.writer == writer { return false }
      return (a.ts, a.writer, a.seq) < (b.ts, b.writer, b.seq)
    }
    var prev = ""
    for (i, line) in r.own.enumerated() {
      if line.seq != i + 1 || line.prev != prev { r.errors.append("Broken chain at \(line.seq)") }
      prev = line.id
    }
    return r
  }
}
