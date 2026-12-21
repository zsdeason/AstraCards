# AstraCards

A macOS inbox for small decisions. Drop a JSON card into a directory, review the options in SwiftUI and record the answer in a signed local journal. A separate command-line tool can verify the record or read the answer.

![SwiftUI preview of a CPU limit decision with 40 percent selected](docs/decision.png)

The sample asks how much CPU a particle renderer should use. Choosing **Custom** reveals a slider. The card declares the allowed range, and the submission path checks it again. Recording an answer does not change the renderer.

## Try it without setting up a journal

Use macOS 14 or newer with a Swift 6 toolchain. The package uses Apple frameworks and has no third-party dependencies.

```sh
swift test
swift run astra-card validate Tests/AstraCardsTests/Fixtures/good/*.card.json
```

The validator prints one result per file and returns a nonzero exit code if any card fails. The tests use temporary folders and in-memory signing keys.

## Open the demo

Run these commands from the repository root. Keep the shell open to use the same temporary directory for verification.

```sh
demo=$(mktemp -d)
mkdir -p "$demo/library/Orbit/cards" "$demo/journal"
cp Tests/AstraCardsTests/Fixtures/good/*10.card.json "$demo/library/Orbit/cards/"
ASTRA_CARDS_LIBRARY="$demo/library" ASTRA_CARDS_JOURNAL="$demo/journal" swift run astra-cards-demo
```

Choose a value, submit and confirm it. Quit the demo, then run the following command.

```sh
swift run astra-card check-journal "$demo/journal"
```

The GUI stores signing material in the macOS Keychain. Use a fresh folder for examples and keep real journals private. With no `--pin` argument the checker uses the public key stored alongside the journal. For independent verification, supply a previously trusted base64 public key with `--pin`.

## Follow a decision through the code

| Stage | What to inspect |
| --- | --- |
| [Parse](Sources/AstraCards/JSON/StrictJSON.swift) | Duplicate keys, malformed strings and nesting limits |
| [Validate](Sources/AstraCards/Validate/CardValidator.swift) | Node references, answer constraints and allowed library paths |
| [Ingest](Sources/AstraCards/Ingest/CardIngest.swift) | Size limits, symlink handling and replacement detection |
| [Confirm](Sources/AstraCards/Bridge/Bridge.swift) | Cancellation, revalidation and recorded changes |
| [Replay](Sources/AstraCards/Journal/Checker.swift) | Writer identity, signatures and event order |

[Bridge tests](Tests/AstraCardsTests/BridgeTests.swift) cover a useful failure case. Undo a pending answer, submit again and reopen the store. Only the accepted answer should survive. The [journal tests](Tests/AstraCardsTests/JournalTests.swift) cover torn writes, locking and replay.

The screenshot uses the real decision view with a preselected fixture and the optional note field disabled for SwiftUI image rendering. To regenerate it, run `ASTRA_PREVIEW_PNG="$PWD/docs/decision.png" swift test --filter decisionPreview`.

Project by Rain, developed with AI assistance.
