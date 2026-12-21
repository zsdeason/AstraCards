import CryptoKit
import Foundation
import Security

extension Data {
  var sha: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}
func uuidString() -> String { UUID().uuidString.lowercased() }
public struct KeyMaterial: Codable {
  let secret: Data
  let writer: String
  var seq: Int64
  var last: String
  init() {
    secret = Curve25519.Signing.PrivateKey().rawRepresentation
    writer = uuidString()
    seq = 0
    last = ""
  }
  var key: Curve25519.Signing.PrivateKey { get throws { try .init(rawRepresentation: secret) } }
}
public protocol SigningKeyStore {
  func load() throws -> KeyMaterial?
  func save(_ material: KeyMaterial) throws
}
public final class InMemoryKeyStore: SigningKeyStore {
  public init() {}
  private var material: KeyMaterial?
  public func load() throws -> KeyMaterial? { material }
  public func save(_ material: KeyMaterial) throws { self.material = material }
}
public struct KeychainKeyStore: SigningKeyStore {
  public init() {}
  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "org.example.astracards.demo-signing",
      kSecAttrAccount as String: "v2",
    ]
  }
  public func load() throws -> KeyMaterial? {
    var q = query
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let code = SecItemCopyMatching(q as CFDictionary, &result)
    if code == errSecItemNotFound { return nil }
    guard code == errSecSuccess, let d = result as? Data else {
      throw CardError("Keychain read \(code)")
    }
    return try JSONDecoder().decode(KeyMaterial.self, from: d)
  }
  public func save(_ material: KeyMaterial) throws {
    let value = [kSecValueData as String: try JSONEncoder().encode(material)]
    var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
    if status == errSecItemNotFound && material.seq == 0 {
      status = SecItemAdd(query.merging(value) { _, b in b } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw CardError("Keychain write \(status)") }
  }
}
public protocol CardClock { func nowMs() -> Int64 }
public struct SystemClock: CardClock {
  public init() {}
  public func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
public struct JournalLocation {
  public let url: URL
  public init(url: URL) { self.url = url }
}
