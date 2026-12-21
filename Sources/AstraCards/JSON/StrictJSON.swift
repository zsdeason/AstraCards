import Foundation

public struct CardError: Error, CustomStringConvertible {
  public let description: String
  public init(_ reason: String) { description = reason }
}
// Swift String equality folds canonically equivalent keys. Preserve the exact units.
public struct JSONObject: Hashable, ExpressibleByDictionaryLiteral {
  private var storage: [[UInt16]: JSONValue] = [:]
  public init(dictionaryLiteral elements: (String, JSONValue)...) {
    for (k, v) in elements { self[k] = v }
  }
  public subscript(_ k: String) -> JSONValue? {
    get { storage[Array(k.utf16)] }
    set { storage[Array(k.utf16)] = newValue }
  }
  public var keys: [String] { storage.keys.map { String(decoding: $0, as: UTF16.self) } }
  public var values: [JSONValue] { Array(storage.values) }
}
public enum JSONValue: Hashable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object(JSONObject)
  public var number: Double? {
    switch self {
    case .int(let i): return Double(i)
    case .double(let d): return d
    default: return nil
    }
  }
  public var string: String? {
    if case .string(let s) = self { return s }
    return nil
  }
  public var array: [Self]? {
    if case .array(let a) = self { return a }
    return nil
  }
  public var object: JSONObject? {
    if case .object(let o) = self { return o }
    return nil
  }
  public subscript(_ k: String) -> Self? { object?[k] }
}
struct StrictJSON {
  let b: [UInt8]
  var i = 0
  static func parse(_ data: Data) throws -> JSONValue {
    var parser = Self(b: Array(data))
    let v = try parser.value(0)
    parser.space()
    guard parser.i == data.count else { throw parser.error }
    return v
  }
  var error: CardError { CardError("Invalid JSON at byte \(i)") }
  var byte: UInt8 { i < b.count ? b[i] : 0 }
  mutating func take(_ c: UInt8) -> Bool {
    guard byte == c, i < b.count else { return false }
    i += 1
    return true
  }
  mutating func space() { while byte == 32 || byte == 10 || byte == 9 || byte == 13 { i += 1 } }
  mutating func value(_ depth: Int) throws -> JSONValue {
    space()
    if byte == 123 || byte == 91 {
      guard depth < 64 else { throw error }
      let map = byte == 123
      let end: UInt8 = map ? 125 : 93
      i += 1
      space()
      var a: [JSONValue] = []
      var o: JSONObject = [:]
      if !take(end) {
        repeat {
          space()
          if map {
            let k = try quoted()
            space()
            guard o[k] == nil, take(58) else { throw error }
            o[k] = try value(depth + 1)
          } else {
            a.append(try value(depth + 1))
          }
          space()
        } while take(44)
        guard take(end) else { throw error }
      }
      return map ? .object(o) : .array(a)
    }
    if byte == 34 { return .string(try quoted()) }
    for (s, v) in [("null", JSONValue.null), ("true", .bool(true)), ("false", .bool(false))]
    where byte == s.utf8.first {
      for c in s.utf8 { guard take(c) else { throw error } }
      return v
    }
    let start = i
    _ = take(45)
    if !take(48) { try digits() }
    var whole = true
    if take(46) {
      whole = false
      try digits()
    }
    if take(101) || take(69) {
      whole = false
      _ = take(45) || take(43)
      try digits()
    }
    let s = String(decoding: b[start..<i], as: UTF8.self)
    if whole, let n = Int64(s) { return .int(n) }
    guard let d = Double(s), d.isFinite else { throw error }
    return .double(d)
  }
  mutating func digits() throws {
    let start = i
    while byte >= 48 && byte <= 57 { i += 1 }
    if i == start { throw error }
  }
  mutating func hex() throws -> UInt32 {
    var n: UInt32 = 0
    for _ in 0..<4 {
      n *= 16
      switch byte {
      case 48...57: n += UInt32(byte - 48)
      case 65...70: n += UInt32(byte - 55)
      case 97...102: n += UInt32(byte - 87)
      default: throw error
      }
      i += 1
    }
    return n
  }
  mutating func quoted() throws -> String {
    guard take(34) else { throw error }
    var out = [UInt8]()
    while !take(34) {
      guard byte >= 32 else { throw error }
      if !take(92) {
        out.append(byte)
        i += 1
        continue
      }
      let c = byte
      i += 1
      switch c {
      case 34, 47, 92: out.append(c)
      case 98: out.append(8)
      case 102: out.append(12)
      case 110: out.append(10)
      case 114: out.append(13)
      case 116: out.append(9)
      case 117:
        var n = try hex()
        if (0xd800...0xdbff).contains(n) {
          guard take(92), take(117) else { throw error }
          let low = try hex()
          guard (0xdc00...0xdfff).contains(low) else { throw error }
          n = 0x10000 + (n - 0xd800) * 1024 + low - 0xdc00
        }
        guard let scalar = UnicodeScalar(n) else { throw error }
        out += scalar.utf8
      default: throw error
      }
    }
    guard let s = String(bytes: out, encoding: .utf8) else { throw error }
    return s
  }
}
