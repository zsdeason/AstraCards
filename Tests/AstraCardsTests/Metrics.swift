import Foundation
import Testing

@testable import AstraCards

struct Metrics {
  @Test func measure() throws {
    var bytes = try Data(contentsOf: fixture())
    bytes += Data(repeating: 32, count: 262144 - bytes.count)
    let start = Date()
    let errors = CardValidator.validate(bytes: bytes, fileName: fixture().lastPathComponent)
    #expect(errors.isEmpty)
    print("MEASURE validate", -start.timeIntervalSinceNow * 1000)
    let t = try Temp()
    let j = try t.open()
    var times = [Double]()
    for i in 0..<10000 {
      let begin = Date()
      try add(j)
      if i < 100 { times.append(-begin.timeIntervalSinceNow * 1000) }
    }
    print("MEASURE append", times.sorted()[94])
    let begin = Date()
    let r = try JournalChecker.check(t.location)
    print("MEASURE replay", -begin.timeIntervalSinceNow * 1000)
    #expect(r.lines.count == 10000 && r.errors.isEmpty)
    if let path = ProcessInfo.processInfo.environment["CARDS_TEST_EXPORT"] {
      try FileManager.default.copyItem(at: t.dir, to: URL(fileURLWithPath: path))
    }
  }
}
