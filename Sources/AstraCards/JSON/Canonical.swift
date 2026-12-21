import Foundation

extension JSONValue {
  public func jcs() throws -> String {
    switch self {
    case .null: return "null"
    case .bool(let b): return String(b)
    case .int, .double:
      guard let n = number, abs(n) <= 9_007_199_254_740_991, n.rounded() == n else {
        throw CardError("Unsafe canonical integer")
      }
      return String(Int64(n))
    case .string(let s):
      var result = "\""
      for c in s.unicodeScalars {
        switch c.value {
        case 34: result += "\\\""
        case 92: result += "\\\\"
        case 8: result += "\\b"
        case 9: result += "\\t"
        case 10: result += "\\n"
        case 12: result += "\\f"
        case 13: result += "\\r"
        case 0..<32: result += String(format: "\\u%04x", c.value)
        default: result.unicodeScalars.append(c)
        }
      }
      return result + "\""
    case .array(let a): return try "[" + a.map { try $0.jcs() }.joined(separator: ",") + "]"
    case .object(let o):
      let keys = o.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
      return try "{"
        + keys.map { try Self.string($0).jcs() + ":" + o[$0]!.jcs() }.joined(separator: ",") + "}"
    }
  }
  static func tokens(_ path: String) throws -> [String] {
    if path.isEmpty { return [] }
    guard path.utf8.first == 47, path.range(of: "~(?![01])", options: .regularExpression) == nil
    else { throw CardError("Invalid pointer") }
    return path.utf8.split(separator: 47, omittingEmptySubsequences: false).dropFirst().map {
      String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "~1", with: "/")
        .replacingOccurrences(of: "~0", with: "~")
    }
  }
  private func index(_ key: String) -> Int? {
    guard let n = Int(key), n >= 0, String(n) == key else { return nil }
    return n
  }
  public func get(_ path: String) -> Self? {
    guard let keys = try? Self.tokens(path) else { return nil }
    var v = self
    for key in keys {
      if let a = v.array, let n = index(key), n < a.count {
        v = a[n]
      } else if let next = v[key] {
        v = next
      } else {
        return nil
      }
    }
    return v
  }
  public mutating func set(_ path: String, _ value: Self) throws {
    let keys = try Self.tokens(path)
    guard keys.count <= 64 else { throw CardError("Pointer too deep") }
    try replace(keys[...], value)
  }
  private mutating func replace(_ keys: ArraySlice<String>, _ value: Self) throws {
    guard let k = keys.first else {
      self = value
      return
    }
    if var o = object, var v = o[k] ?? (keys.count == 1 ? .null : nil) {
      try v.replace(keys.dropFirst(), value)
      o[k] = v
      self = .object(o)
    } else if var a = array, let n = index(k), n < a.count {
      try a[n].replace(keys.dropFirst(), value)
      self = .array(a)
    } else {
      throw CardError("Missing path")
    }
  }
}
