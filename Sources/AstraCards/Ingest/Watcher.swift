import CoreServices
import Foundation

public final class CardWatcher {
  private var stream: FSEventStreamRef?
  private let ingest: CardIngest, dir: URL
  public init(_ root: LibraryRoot, _ ingest: CardIngest) throws {
    self.ingest = ingest
    dir = root.cards
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
      copyDescription: nil)
    guard
      let s = FSEventStreamCreate(
        nil,
        { _, info, n, raw, flags, _ in
          guard let info else { return }
          let w = Unmanaged<CardWatcher>.fromOpaque(info).takeUnretainedValue()
          let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
          for i in 0..<n {
            let url = URL(fileURLWithPath: String(cString: paths[i]))
            let scan = flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0
            Task { if scan { await w.ingest.scanOnce(w.dir) } else { await w.ingest.receive(url) } }
          }
        }, &context, [dir.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.3, UInt32(kFSEventStreamCreateFlagFileEvents))
    else { throw CardError("Cannot create watcher") }
    FSEventStreamSetDispatchQueue(s, .main)
    guard FSEventStreamStart(s) else {
      FSEventStreamInvalidate(s)
      FSEventStreamRelease(s)
      throw CardError("Cannot watch cards")
    }
    stream = s
  }
  public func stop() {
    if let s = stream {
      FSEventStreamStop(s)
      FSEventStreamInvalidate(s)
      FSEventStreamRelease(s)
      stream = nil
    }
  }
  deinit { stop() }
}
