import Foundation

protocol CardRuntime {
  func load(cardID: String, source: Data, data: Data, grants: Data, seed: UInt64) async throws
    -> Data?
  func event(cardID: String, callbackID: String, payload: Data)
  func unload(cardID: String)
  func ping() async -> Bool
  func terminate()
}
protocol CardHost: AnyObject {
  func ops(cardID: String, batch: Data)
  func call(cardID: String, token: Data, args: Data) async -> Data?
  func log(cardID: String, level: Int, message: String)
}
struct EngineLimits {
  var memoryBytes = 12 << 20
  var stackBytes = 1 << 20
  var firstRenderMs = 250
  var callbackMs = 50
}
protocol Engine { func makeContext(_ limits: EngineLimits) throws -> EngineContext }
protocol EngineContext {
  func compile(_ src: Data) throws -> Data
  func run(_ bytecode: Data, deadlineMs: Int) throws
  func call(_ id: String, _ args: Data, deadlineMs: Int) throws
  func pumpJobs(deadlineMs: Int) throws
  func dispose()
}
enum EngineError: Error { case notBuilt }
struct QuickJSEngine: Engine {
  func makeContext(_ limits: EngineLimits) throws -> EngineContext { throw EngineError.notBuilt }
}
struct StubCardRuntime: CardRuntime {
  func load(cardID: String, source: Data, data: Data, grants: Data, seed: UInt64) async throws
    -> Data?
  { nil }
  func event(cardID: String, callbackID: String, payload: Data) {}
  func unload(cardID: String) {}
  func ping() async -> Bool { false }
  func terminate() {}
}
