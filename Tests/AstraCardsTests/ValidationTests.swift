import Foundation
import Testing

@testable import AstraCards

let base = "6b0f6c1e-2d0f-4c5c-9a51-6f0f3b1e8a1"
func fixture(_ n: Int = 0) -> URL {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
    "Fixtures/good/\(base)\(n).card.json")
}
func parse(_ s: String) throws -> JSONValue { try StrictJSON.parse(Data(s.utf8)) }
struct ValidationTests {
  @Test func parser() throws {
    #expect(
      try parse("[true,1,1.5,0,1e300]")
        == .array([.bool(true), .int(1), .double(1.5), .int(0), .double(1e300)]))
    for s in [
      #"{"a":0,"\u0061":1}"#, #""\uD800""#,
      String(repeating: "[", count: 65) + String(repeating: "]", count: 65), "true false", "01",
      "1.", "[1,]", "1e999",
    ] { #expect(throws: Error.self) { try parse(s) } }
    #expect(throws: Error.self) { try StrictJSON.parse(Data([34, 255, 34])) }
    var v = try parse(#"{"~/":[1]}"#)
    try v.set("/~0~1/0", .int(42))
    #expect(v.get("/~0~1/0") == .int(42))
  }
  @Test func canonical() throws {
    #expect(
      try parse(#"{"b":1,"a":"/é\n","c":[true,null]}"#).jcs()
        == #"{"a":"/é\n","b":1,"c":[true,null]}"#)
    #expect(try parse(#"{"\ue000":1,"😀":-0.0}"#).jcs() == "{\"😀\":0,\"\u{e000}\":1}")
    #expect(try JSONValue.string("\u{1f}\u{7f}").jcs() == "\"\\u001f\u{7f}\"")
    #expect(try parse(#"{"é":1,"e\u0301":2}"#).jcs() == "{\"e\u{301}\":2,\"é\":1}")
    #expect(throws: Error.self) { try JSONValue.int(9_007_199_254_740_992).jcs() }
  }
  @Test func mutations() throws {
    let name = fixture().lastPathComponent
    func check(_ bytes: Data, _ file: String? = nil) -> String? {
      CardValidator.validate(bytes: bytes, fileName: file ?? name).first?.rule
    }
    for i in 0...4 {
      #expect(try check(Data(contentsOf: fixture(i)), fixture(i).lastPathComponent) == nil)
    }
    let bytes = try Data(contentsOf: fixture())
    #expect(check(Data()) == "R00")
    #expect(check(bytes, "x") == "R03")
    #expect(check(Data(count: 262145)) == "R04")
    let cases: [(String, String, JSONValue)] = [
      ("R01", "/schema", .string("x")), ("R02", "/catalog", .string("x")),
      ("R05", "/title", .string("")), ("R06", "/fallback", .string("")),
      ("R07", "/root", .string("gone")), ("R08", "/nodes/1/id", .string("root")),
      ("R09", "/nodes/1/id", .string("!")), ("R10", "/nodes/0/children/0", .string("root")),
      ("R11", "/nodes/1/label", .string(String(repeating: "x", count: 4097))),
      (
        "R12", "/answers",
        .array(Array(repeating: try StrictJSON.parse(bytes).get("/answers/0")!, count: 21))
      ), ("R13", "/nodes/0/answer", .string("bad")),
      ("R14", "/nodes/0/options/0/id", .string("bad")), ("R15", "/answers/0/number/min", .int(81)),
      ("R16", "/answers/0/scope/paths", .bool(false)),
      ("R17", "/envelope/producer/build", .string("12345678901234567")),
      ("R18", "/envelope/inputs/0/path", .string("Projects/../a")), ("R19", "/task", .string("x")),
      ("R20", "/nodes/1/value/$bind", .string("/~2")), ("R21", "/nodes/1/type", .string("button")),
    ]
    for (rule, path, value) in cases {
      var doc = try StrictJSON.parse(bytes)
      try doc.set(path, value)
      #expect(try check(Data(doc.jcs().utf8)) == rule, "\(path)")
    }
  }
}
