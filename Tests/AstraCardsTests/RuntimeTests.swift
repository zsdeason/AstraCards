import Foundation
import Testing

@testable import AstraCards

struct RuntimeTests {
  @Test func testStub() async throws {
    let value = try await StubCardRuntime().load(
      cardID: "x", source: Data(), data: Data(), grants: Data(), seed: 1)
    #expect(value == nil)
    #expect(throws: EngineError.notBuilt) { try QuickJSEngine().makeContext(EngineLimits()) }
  }
}
