public struct CardHeader {
  public let schema, catalog, id, title: String
  public let task, supersedes: String?
  public let envelope: Envelope
  public let fallback: String
}
public struct CardDocument {
  public let header: CardHeader
  public let data: JSONValue
  public let root: String
  public let nodes: [Node]
  public let answers: [AnswerSpec]
  public let program: String?
  public let programLang: String?
}
public struct Envelope {
  public let producer: Producer
  public let inputs: [Input]
  public let claims: Claims?
}
public struct Producer {
  public let agent, model, effort, build: String
}
public struct Input {
  public let kind: String
  public let path: String?
  public let sha256: String?
  public let ref: String?
}
public struct Claims {
  public let sawUntrusted: Bool?
}
public struct Node {
  public let id: String
  public let type: String
  public let children: [String]
  public let props: JSONObject
}
public struct AnswerSpec {
  public let action: String
  public let ids: [String]?
  public let parts: [String]?
  public let number: NumberSpec?
  public let text: TextSpec?
  public let authorizes: String?
  public let scope: JSONValue?
}
public struct NumberSpec {
  public let path: String
  public let min: Double
  public let max: Double
  public let with: [String]?
}
public struct TextSpec {
  public let path: String
  public let maxLength: Int
}
public enum Trust: String { case tainted, clean }  // Session 1: always .tainted
public enum Op {
  case begin(CardHeader)
  case upsert(Node)
  case remove(String)
  case data(path: String, value: JSONValue)
  case end
}
