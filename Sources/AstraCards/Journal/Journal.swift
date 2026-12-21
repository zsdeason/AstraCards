import Darwin
import Foundation

public final class Journal {
  private let dir: JournalDirectory, store: SigningKeyStore, clock: CardClock
  private let mutex = NSLock()
  private var material: KeyMaterial
  private let lock: FileHandle
  public let readOnly: Bool, writer: String, kid: String, publicKey: String
  public let replay: [JournalLine]
  public private(set) var alert: String?
  private var stopped = false
  private let day: DateFormatter = {
    let d = DateFormatter()
    d.locale = Locale(identifier: "en_US_POSIX")
    d.timeZone = TimeZone(secondsFromGMT: 0)
    d.dateFormat = "yyyy-MM-dd"
    return d
  }()
  public init(
    _ location: JournalLocation, _ store: SigningKeyStore, clock: CardClock = SystemClock()
  ) throws {
    let dir = try JournalDirectory(location.url, create: true)
    self.dir = dir
    self.store = store
    self.clock = clock
    let f = try dir.file(".app.lock", O_RDWR | O_CREAT)
    lock = FileHandle(fileDescriptor: f, closeOnDealloc: true)
    readOnly = flock(f, LOCK_EX | LOCK_NB) != 0
    if readOnly { alert = "read-only: another AstraCards instance is running" }
    let pubs = try dir.pubNames()
    var m: KeyMaterial
    if let saved = try store.load() {
      m = saved
    } else {
      var expected = pubs.first.map { String($0.dropLast(4)) }
      _ = try dir.scan { bytes in
        if let v = try? StrictJSON.parse(bytes), ["user", "host"].contains(v["actor"]?.string) {
          expected = v["kid"]?.string ?? "unknown"
        }
      }
      if let expected { throw CardError("Missing signing key \(expected)") }
      guard !readOnly else { throw CardError("Writer is initializing") }
      m = KeyMaterial()
      try store.save(m)
    }
    let pub = try m.key.publicKey.rawRepresentation
    writer = m.writer
    kid = String(pub.sha.prefix(16))
    publicKey = pub.base64EncodedString()
    guard writer.uuid else { throw CardError("Invalid writer") }
    if pubs.isEmpty && !readOnly {
      let keys = try JournalDirectory(location.url.appendingPathComponent("keys"), create: true)
      let k = try keys.file(kid + ".pub", O_CREAT | O_EXCL | O_WRONLY)
      defer { close(k) }
      try keys.writeOnce(Data("\(publicKey) \(writer)\n".utf8), to: k)
    } else {
      let pair = try dir.publicFile()
      guard pair.0 == pub, pair.1 == writer else { throw CardError("Journal key mismatch") }
    }
    let report = try JournalChecker.replay(dir, pub, writer, true)
    replay = report.own
    let high = replay.last?.seq ?? 0
    if high > m.seq {
      m.seq = high
      m.last = replay.last!.id
      if !readOnly { try store.save(m) }
    }
    material = m
    if !report.errors.isEmpty {
      alert = [alert, report.errors.first].compactMap { $0 }.joined(separator: " · ")
    }
    if high < m.seq && !readOnly {
      alert = "Tamper alert · expected \(m.seq), found \(high)"
      _ = try append(
        kind: "journal.gap", actor: "host", subject: "journal",
        data: ["expected": String(m.seq), "found": String(high)])
    }
  }
  @discardableResult func append(
    kind: String, actor: String, subject: String, data: [String: String], evidence: [JSONValue] = []
  ) throws -> String {
    mutex.lock()
    defer { mutex.unlock() }
    guard !readOnly, !stopped, material.seq < 9_007_199_254_740_991, evidence.count <= 8 else {
      throw CardError("Journal unavailable for writing")
    }
    let now = clock.nowMs()
    let seq = material.seq + 1
    var fields: JSONObject = [:]
    for (k, v) in data { fields[k] = .string(v) }
    var line: JSONObject = [
      "v": .int(2), "ts": .int(now), "seq": .int(seq), "writer": .string(writer),
      "kid": .string(kid), "prev": .string(material.last), "kind": .string(kind),
      "actor": .string(actor), "subject": .string(subject), "data": .object(fields),
      "evidence": .array(evidence),
    ]
    let bytes = try Data(JSONValue.object(line).jcs().utf8)
    let id = bytes.sha
    line["id"] = .string(id)
    line["sig"] = .string(try material.key.signature(for: bytes).base64EncodedString())
    let payload = try Data(JSONValue.object(line).jcs().utf8)
    guard payload.count <= 8192 else { throw CardError("Journal line exceeds 8 KiB") }
    let date = day.string(from: Date(timeIntervalSince1970: Double(now) / 1000))
    do {
      try dir.append(payload, name: "events-\(date).\(writer).jsonl")
      material.seq = seq
      material.last = id
      try store.save(material)
    } catch {
      stopped = true
      throw error
    }
    return id
  }
}

extension Journal {
  public func writeCapabilities() throws {
    guard !readOnly, alert == nil else { return }
    let info = [
      "schema": ["astra.card/1"], "catalog": ["astra.catalog/1"],
      "components": ["stack","text","divider","badge","taskChip","toggle","slider","meter","decisionCard","checklist","button"],
      "capabilities": ["card.record","card.authorize"]
    ]
    try JSONEncoder().encode(info).write(to: dir.url.appendingPathComponent("capabilities.json"), options: .atomic)
  }
}
