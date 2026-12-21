import Darwin
import Foundation

final class JournalDirectory {
  let fd: Int32
  let url: URL
  init(_ url: URL, create: Bool = false) throws {
    self.url = url
    if create {
      try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw CardError("Cannot open directory \(url.path)") }
  }
  deinit { close(fd) }
  func file(_ name: String, _ flags: Int32) throws -> Int32 {
    let f = openat(fd, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
    var info = stat()
    guard f >= 0, fstat(f, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
      info.st_uid == getuid()
    else {
      if f >= 0 { close(f) }
      throw CardError("Unsafe or inaccessible journal file \(name)")
    }
    return f
  }
  func writeOnce(_ data: Data, to f: Int32) throws {
    let count = data.withUnsafeBytes { Darwin.write(f, $0.baseAddress, $0.count) }
    guard count == data.count, fsync(f) == 0 else {
      throw CardError("Journal write or sync failed")
    }
  }
  func append(_ data: Data, name: String) throws {
    let f = try file(name, O_WRONLY | O_APPEND | O_CREAT)
    defer { close(f) }
    let reader = try file(name, O_RDONLY)
    defer { close(reader) }
    var end: UInt8 = 0
    let size = lseek(reader, 0, SEEK_END)
    guard size >= 0, size == 0 || pread(reader, &end, 1, size - 1) == 1 else {
      throw CardError("Cannot inspect journal tail")
    }
    var bytes = Data()
    if size > 0 && end != 10 { bytes.append(10) }
    bytes.append(data)
    bytes.append(10)
    try writeOnce(bytes, to: f)
  }
  func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path) }
  var events: [String] {
    get throws {
      try names().filter { $0.matches(#"events-\d{4}-\d{2}-\d{2}(?:\.[a-zA-Z0-9-]+)?\.jsonl"#) }
        .sorted()
    }
  }
  func scan(_ visit: (Data) -> Void) throws -> Int {
    var torn = 0
    for name in try events {
      let f = try file(name, O_RDONLY)
      defer { close(f) }
      var buffer = [UInt8](repeating: 0, count: 32768)
      var line = Data()
      var overflow = false
      while true {
        let n = read(f, &buffer, 32768)
        guard n >= 0 else { throw CardError("Cannot read \(name)") }
        if n == 0 { break }
        for byte in buffer.prefix(n) {
          if byte == 10 {
            if overflow { torn += 1 } else { visit(line) }
            line.removeAll(keepingCapacity: true)
            overflow = false
          } else if line.count < 8192 {
            line.append(byte)
          } else {
            overflow = true
          }
        }
      }
      if overflow || !line.isEmpty { torn += 1 }
    }
    return torn
  }
  func pubNames() throws -> [String] {
    if try !names().contains("keys") { return [] }
    return try JournalDirectory(url.appendingPathComponent("keys")).names().filter {
      $0.hasSuffix(".pub")
    }
  }
  func publicFile() throws -> (Data, String) {
    let list = try pubNames()
    guard list.count == 1 else { throw CardError("Expected one public key, found \(list.count)") }
    let keys = try JournalDirectory(url.appendingPathComponent("keys"))
    let f = try keys.file(list[0], O_RDONLY)
    let h = FileHandle(fileDescriptor: f, closeOnDealloc: true)
    let parts = String(decoding: try h.read(upToCount: 256) ?? Data(), as: UTF8.self).split(
      whereSeparator: { $0.isWhitespace })
    guard parts.count == 2, let d = Data(base64Encoded: String(parts[0])), d.count == 32,
      list[0] == String(d.sha.prefix(16)) + ".pub", String(parts[1]).uuid
    else { throw CardError("Invalid public key") }
    return (d, String(parts[1]))
  }
}
