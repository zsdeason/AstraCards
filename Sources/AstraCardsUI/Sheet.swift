import AstraCards
import SwiftUI

@MainActor @Observable final class SheetPresenter: ConfirmationPresenter {
  var request: ConfirmRequest?
  private var continuation: CheckedContinuation<Bool, Never>?
  func confirm(_ request: ConfirmRequest) async -> Bool {
    guard continuation == nil else { return false }
    return await withCheckedContinuation {
      continuation = $0
      self.request = request
    }
  }
  func finish(_ yes: Bool) {
    request = nil
    let c = continuation
    continuation = nil
    c?.resume(returning: yes)
  }
}
struct ConfirmationSheet: View {
  let q: ConfirmRequest, presenter: SheetPresenter
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Review authorization").font(.title.bold())
      Text(verbatim: q.trustBanner).foregroundStyle(.red).bold()
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(verbatim: q.title).font(.headline)
          Text(verbatim: q.producer)
          Text(verbatim: q.capability).foregroundStyle(.cyan)
          Text(verbatim: q.authorizes ?? "")
          Text(verbatim: q.scope ?? "").font(.body.monospaced())
          Divider()
          Text("Exact payload").bold()
          Text(verbatim: q.literalPayload).font(.caption.monospaced())
        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Spacer()
        Button("Cancel") { presenter.finish(false) }.keyboardShortcut(.cancelAction)
        Button("Confirm") { presenter.finish(true) }.buttonStyle(.borderedProminent)
      }
    }.padding(24).frame(width: 560, height: 540)
  }
}
