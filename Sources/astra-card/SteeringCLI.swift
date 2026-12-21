import Foundation
import AstraCards

func steer(_ args: [String]) throws {
  let env = ProcessInfo.processInfo.environment
  var flags = [String:String](), values = [String]()
  var it = args.dropFirst().makeIterator()
  while let key = it.next() {
    if !key.hasPrefix("--") { values.append(key); continue }
    guard ["--pin","--agent","--card","--timeout","--format"].contains(key),
      let value = it.next(), flags.updateValue(value,forKey:key) == nil else {
      throw CardError("Invalid option")
    }
  }
  func path(_ key: String) throws -> URL {
    guard let s = env["ASTRA_CARDS_"+key], s.hasPrefix("/") else {
      throw CardError("Set absolute ASTRA_CARDS_"+key)
    }
    return URL(fileURLWithPath:s)
  }
  let cli = try Steering(path("JOURNAL"),path("STATE"),flags["--pin"] ?? env["ASTRA_CARDS_PIN"] ?? "",
    flags["--agent"] ?? env["ASTRA_CARDS_AGENT"] ?? "")
  var lines: [JournalLine]
  switch args[0] {
  case "publish" where values.count == 1:
    print(try cli.publish(URL(fileURLWithPath:values[0]), LibraryRoot(url:path("LIBRARY"))))
    return
  case "pending" where values.isEmpty:
    lines = try cli.pending()
  case "wait" where values.isEmpty:
    guard let card = flags["--card"], card.hasPrefix("card:"),
      let id = UUID(uuidString:String(card.dropFirst(5))), card == "card:"+id.uuidString.lowercased(),
      let seconds = Int(flags["--timeout"] ?? "540"), (0...86400).contains(seconds)
    else { throw CardError("Expected --card card:<uuid> [--timeout seconds]") }
    lines = try cli.wait(card,seconds:seconds)
    if lines.isEmpty { exit(2) }
  case "claim" where values.count == 1:
    print(try cli.claim(values[0]))
    return
  case "ack" where values.count == 1:
    guard let token = readLine() else { throw CardError("Supply claim token on stdin") }
    try cli.ack(values[0],token)
    return
  default: throw CardError("Expected publish <draft>, pending, wait --card, claim <id> or ack <id>")
  }
  for l in lines {
    if flags["--format"] == "json" {
      print(try l.verifiedJSON())
    } else {
      let fields = ["action","part","value","number","confirmed"].compactMap { key in
        l.data[key].map { key+"="+$0.debugDescription }
      }
      print(l.subject,fields.joined(separator:" "),"sig=ok batch=complete line="+l.id)
    }
  }
}
