import Foundation
import CoreServices
import Darwin

public struct Steering {
  let journal, state: URL
  let pin, agent: String

  public init(_ journal: URL, _ state: URL, _ pin: String, _ agent: String) throws {
    guard agent.matches("[a-z0-9-]{1,32}"), !pin.isEmpty else { throw CardError("Expected agent and pin") }
    self.journal = journal
    self.state = state
    self.pin = pin
    self.agent = agent
  }

  struct Ledger: Codable {
    var pin, agent: String
    var head = ""
    var receipts = [String:String]()
    var completed: Set<String>?
    var writer = uuidString()
  }

  private func locked<T>(_ body: (inout Ledger, JournalReport) throws -> T) throws -> T {
    let dir = try JournalDirectory(state, create:true)
    let fd = try dir.file("steering.lock", O_CREAT | O_RDWR)
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw CardError("Cannot lock producer state") }
    let file = state.appendingPathComponent(agent + ".json")
    var ledger = Ledger(pin:pin, agent:agent)
    if try dir.names().contains(file.lastPathComponent) {
      let h = FileHandle(fileDescriptor:try dir.file(file.lastPathComponent,O_RDONLY),closeOnDealloc:true)
      ledger = try JSONDecoder().decode(Ledger.self, from:h.readToEnd() ?? Data())
    }
    let r = try JournalChecker.check(JournalLocation(url:journal),pin:pin)
    guard ledger.pin == pin, ledger.agent == agent, r.errors.isEmpty, r.torn == 0,
      ledger.head.isEmpty || r.own.contains(where: { $0.id == ledger.head })
    else { throw CardError("Producer state mismatch or incomplete journal") }
    func save() throws { try JSONEncoder().encode(ledger).write(to:file,options:.atomic) }
    if ledger.head != (r.own.last?.id ?? "") {
      ledger.head = r.own.last?.id ?? ""
      try save()
    }
    let before = ledger
    let result = try body(&ledger,r)
    if ledger.receipts != before.receipts || ledger.completed != before.completed { try save() }
    return result
  }

  public func publish(_ draft: URL, _ root: LibraryRoot) throws -> String {
    let raw = try CardFile(draft).read()
    _ = try StrictJSON.parse(raw)
    guard var obj = try JSONSerialization.jsonObject(with:raw) as? [String:Any] else {
      throw CardError("Expected card object")
    }
    if obj["id"] == nil { obj["id"] = uuidString() }
    var env = obj["envelope"] as? [String:Any] ?? [:]
    if env["producer"] == nil {
      env["producer"] = ["agent":agent,"model":"unknown","effort":"unknown","build":"local"]
    }
    env["claims"] = ["sawUntrusted":true]
    if env["inputs"] == nil { env["inputs"] = [] }
    obj["envelope"] = env
    let initial = try CardValidator.decode(JSONSerialization.data(withJSONObject:obj))
    guard initial.header.envelope.producer.agent == agent,
      var inputs = env["inputs"] as? [[String:Any]] else { throw CardError("Wrong producer") }
    for i in inputs.indices where inputs[i]["kind"] as? String == "library" {
      guard let path = inputs[i]["path"] as? String,
        path.hasPrefix("Projects/") || path.hasPrefix("Operations/"),
        ["md","txt"].contains((path as NSString).pathExtension),
        !path.split(separator:"/").contains(".."), !path.utf8.contains(0)
      else { throw CardError("Unsafe input") }
      let url = root.url.appendingPathComponent(path)
      guard url.resolvingSymlinksInPath().path == url.path else { throw CardError("Linked input") }
      inputs[i]["sha256"] = try CardFile(url).read().sha
    }
    env["inputs"] = inputs
    obj["envelope"] = env
    let bytes = try JSONSerialization.data(withJSONObject:obj,options:[.sortedKeys,.withoutEscapingSlashes])
    let doc = try CardValidator.decode(bytes)
    let id = doc.header.id, subject = "card:" + id
    let rootDir = try JournalDirectory(root.url)
    func child(_ parent: Int32, _ name: String) throws -> Int32 {
      guard mkdirat(parent,name,0o700) == 0 || errno == EEXIST else { throw CardError("Cannot create inbox") }
      let fd = openat(parent,name,O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { throw CardError("Unsafe inbox") }
      return fd
    }
    let orbit = try child(rootDir.fd,"Orbit")
    defer { close(orbit) }
    let cards = try child(orbit,"cards")
    defer { close(cards) }
    return try locked { ledger,r in
      guard ledger.receipts[subject] == nil, !r.own.contains(where: { $0.subject == subject }) else {
        throw CardError("ID already used")
      }
      let tmp = ".tmp-" + uuidString()
      let f = openat(cards,tmp,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
      guard f >= 0 else { throw CardError("Cannot stage draft") }
      defer { close(f); unlinkat(cards,tmp,0) }
      try rootDir.writeOnce(bytes,to:f)
      guard renameatx_np(cards,tmp,cards,id+".card.json",UInt32(RENAME_EXCL)) == 0 else {
        throw CardError("Cannot publish or existing card")
      }
      ledger.receipts[subject] = bytes.sha
      return subject
    }
  }

  private func eligible(_ ledger: Ledger, _ r: JournalReport) -> [JournalLine] {
    let done = ledger.completed ?? []
    let retired = Set(r.own.compactMap { line -> String? in
      guard line.kind == "card.publish", let prior = line.data["supersedes"],
        prior != line.subject, ledger.receipts[prior] != nil,
        let digest = ledger.receipts[line.subject],
        digest == line.evidence.first?["sha256"]?.string else { return nil }
      return prior
    })
    let answers = r.own.filter { $0.kind == "card.answer" }
    let complete = JournalLine.completeBatches(answers)
    var seen = Set<[String]>()
    return answers.reversed().filter { l in
      let d = l.data
      guard let key = d["batch"], complete.contains(key),
        let hash = ledger.receipts[l.subject], l.evidence.first?["sha256"]?.string == hash,
        seen.insert([l.subject,d["action"] ?? "",d["part"] ?? ""]).inserted,
        !done.contains(l.id), !retired.contains(l.subject) else { return false }
      return d["authorizes"] == nil || d["confirmed"] == "sheet"
    }.reversed()
  }

  public func pending() throws -> [JournalLine] {
    try locked { ledger,r in
      let claimed = Set(try claims().names())
      return eligible(ledger,r).filter { !claimed.contains($0.id) }
    }
  }
  private func claims() throws -> JournalDirectory {
    try JournalDirectory(journal.appendingPathComponent("claims"),create:true)
  }
  public func claim(_ id: String) throws -> String {
    try locked { ledger,r in
      guard eligible(ledger,r).contains(where: { $0.id == id }) else { throw CardError("Unavailable answer") }
      let dir = try claims()
      let f = try dir.file(id,O_CREAT | O_EXCL | O_WRONLY)
      defer { close(f) }
      let token = uuidString()
      try dir.writeOnce(Data(Data(token.utf8).sha.utf8),to:f)
      return token
    }
  }
  public func ack(_ id: String, _ token: String) throws {
    try locked { ledger,r in
      guard let line = eligible(ledger,r).first(where: { $0.id == id }) else { throw CardError("Unavailable answer") }
      let h = FileHandle(fileDescriptor:try claims().file(id,O_RDONLY),closeOnDealloc:true)
      guard try h.read(upToCount:65) == Data(Data(token.utf8).sha.utf8) else { throw CardError("Invalid claim") }
      ledger.completed = (ledger.completed ?? []).union([id])
      let now = Date()
      let day = String(ISO8601DateFormatter().string(from:now).prefix(10))
      let seq = (r.lines.filter { $0.writer == ledger.writer }.map(\.seq).max() ?? 0)
      guard seq < 9007199254740991 else { throw CardError("Invalid sequence") }
      var obj: JSONObject = [
        "v":.int(2),"ts":.int(Int64(now.timeIntervalSince1970*1000)),"seq":.int(seq+1),
        "writer":.string(ledger.writer),"actor":.string("builder"),"prev":.string(""),
        "subject":.string(line.subject),"kind":.string("card.ack"),"evidence":.array([]),
        "data":.object(["answer":.string(id),"note":.string("Reviewed locally only")])]
      obj["id"] = .string(try Data(JSONValue.object(obj).jcs().utf8).sha)
      try JournalDirectory(journal).append(Data(JSONValue.object(obj).jcs().utf8),
        name:"events-\(day).\(ledger.writer).jsonl")
    }
  }

  public func wait(_ card: String, seconds: Int) throws -> [JournalLine] {
    let signal = DispatchSemaphore(value:0)
    var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(signal).toOpaque(),
      retain:nil,release:nil,copyDescription:nil)
    guard let stream = FSEventStreamCreate(nil,{ _,info,_,_,_,_ in
      if let info { Unmanaged<DispatchSemaphore>.fromOpaque(info).takeUnretainedValue().signal() }
    }, &context,[journal.path] as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.1,
      UInt32(kFSEventStreamCreateFlagFileEvents)) else { throw CardError("Cannot observe journal") }
    let queue = DispatchQueue(label:"cards.wait")
    FSEventStreamSetDispatchQueue(stream,queue)
    defer { FSEventStreamInvalidate(stream); queue.sync {}; FSEventStreamRelease(stream); withExtendedLifetime(signal) {} }
    guard FSEventStreamStart(stream) else { throw CardError("Cannot start observation") }
    defer { FSEventStreamStop(stream) }
    let deadline = DispatchTime.now() + .seconds(seconds)
    repeat {
      let found = try pending().filter { $0.subject == card }
      if !found.isEmpty { return found }
    } while DispatchTime.now() < deadline && signal.wait(timeout:deadline) == .success
    return []
  }
}

extension JournalLine {
  public func verifiedJSON() throws -> String {
    try JSONValue.object(["format":.int(1),"line":raw,"sig":.string("ok"),"batch":.string("complete")]).jcs()
  }
}
