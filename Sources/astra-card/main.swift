import AstraCards
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
func run() throws {
  switch args.first {
  case "publish", "pending", "wait", "claim", "ack": try steer(args)
  case "check-journal" where args.count == 2 || (args.count == 4 && args[2] == "--pin"):
    let result = try JournalChecker.check(
      JournalLocation(url: URL(fileURLWithPath: args[1])), pin: args.count == 4 ? args[3] : nil)
    print(result.summary)
    if !result.errors.isEmpty { exit(1) }
  case "answers" where args.count >= 4:
    var rest = Array(args.dropFirst())
    var options = [String: String]()
    while let flag = rest.first, flag.hasPrefix("--"), rest.count > 1 {
      rest.removeFirst()
      options[flag] = rest.removeFirst()
    }
    guard rest.count == 1, (options["--card"] == nil) != (options["--task"] == nil),
      Set(options.keys).isSubset(of: ["--card", "--task", "--format", "--pin"]),
      ["brief", "json"].contains(options["--format"] ?? "brief")
    else { throw CardError("Invalid answer query") }
    let report = try JournalChecker.check(
      JournalLocation(url: URL(fileURLWithPath: rest[0])), pin: options["--pin"])
    for s in try AnswerReader.read(
      report, card: options["--card"], task: options["--task"], json: options["--format"] == "json")
    { print(s) }
  case "--version": print("AstraCards 1.0 astra.card/1 astra.catalog/1")
  case "validate" where args.count > 1:
    var bad = false
    for file in args.dropFirst() {
      do {
        let url = URL(fileURLWithPath: file)
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let bytes = try h.read(upToCount: 262145) ?? Data()
        if let e = CardValidator.validate(bytes: bytes, fileName: url.lastPathComponent).first {
          print("REJECTED", file, e)
          bad = true
        } else {
          print("OK", file)
        }
      } catch {
        print("REJECTED", file, "R00", error)
        bad = true
      }
    }
    if bad { exit(1) }
  default: throw CardError("Expected --version, validate, check-journal, answers, publish, pending, wait, claim or ack")
  }
}
do { try run() } catch {
  print("FAIL", error)
  exit(1)
}
