import AppKit
import AstraCardsUI
import SwiftUI

@main struct Demo: App {
  init() {
    NSApplication.shared.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    if ProcessInfo.processInfo.environment["ASTRA_CARDS_SMOKE"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
    }
  }
  var body: some Scene {
    Window("Cards", id: "cards") { CardsRootView() }.defaultSize(width: 800, height: 720)
  }
}
