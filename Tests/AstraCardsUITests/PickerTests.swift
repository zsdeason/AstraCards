import AppKit
import Testing
@testable import AstraCardsUI

@MainActor struct PickerTests {
  @Test
  func reopenFolder() throws {
    _ = NSApplication.shared
    let key = UUID().uuidString
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(key, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    defer {
      UserDefaults.standard.removeObject(forKey: key)
      try? FileManager.default.removeItem(at: url)
    }
    var count = 0
    for _ in 0..<2 {
      let selected = try Session().folder(key,url) { panel in
        count += 1
        #expect(panel.canChooseDirectories && !panel.canChooseFiles)
        return url
      }
      #expect(selected.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path)
    }
    #expect(count == 1)
  }
}
