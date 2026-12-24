# passes-iOS

Walt Passes for iOS: PDF pass parser, encrypted storage, secure rendering.

This is the iOS counterpart of
[`passes-android`](https://github.com/tutu-wallet/passes-android) and is
consumed by `tutu-wallet/ios` (private) as a Swift
Package dependency.

The two kernels mirror each other's *contracts*: the same result shapes, the
same trust-claim surface, the same faithful-payload posture. They are allowed to
diverge where the platforms' process models genuinely differ, and where they do,
the ADR for that area records why. `DecodeFailureReason.decodeTimedOut` shows the
difference: Android kills its isolated decode process at the budget, while iOS
cannot kill Vision mid-decode, so its timeout bounds only the caller's wait (see
[`docs/adr/barcode-decode-1.md`](docs/adr/barcode-decode-1.md)).

## Modules

Pure-logic targets are split from their SwiftUI counterparts (`*Core` vs. the
UI target) so the logic stays testable without a UI host.

| Target | Purpose |
|---|---|
| `PassesCore` | Domain types, the `PassParser` trust-claim surface, the PNG decoder, pkpass signature verification (swift-certificates), the `ZipStreamReader` and `PassBundleReader` archive readers (`zip-reader-1`), `ZipStreamWriter` (`zip-writer-1`) and `PassEncoder`, which writes a parsed pass as an unsigned `.pkpass` |
| `PassesBarcode` | Bounded barcode decode (Vision) over still images and camera frames |
| `PassesImageDecode` | Shared header-gated bounded decode mechanism (no public product) |
| `PassesImage` | In-process bounded image decode-and-retain (`image-decode-1`) |
| `PassesDocument` | Sniff-and-branch document import, with one question before it stores, and a restore that asks nobody (`image-decode-1`) |
| `PassesPDFCore` | Pure PDF parsing/validation and the sealed `Document` model family |
| `PassesPDF` | PDF import and bounded rendering |
| `PassesPDFUI` | SwiftUI document views |
| `PassesStorage` | GRDB-backed, device-only encrypted persistence (iOS Data Protection) |
| `PassesUICore` | UI identity primitives and pass-display logic |
| `PassesUI` | SwiftUI pass / scannable-card views, `BoundedImage` with its `PassImageCache`, and the one formatter for field values (`formatFieldValue`, `FieldLinkScanner.scanFieldValue`) |

## What a parsed pass holds

All five PKPASS types, with front and back fields, each value as the file writes it and its
formatting keys, the barcode, `logoText`, a boarding pass's transit type, every locale's strings,
and the PNG images at the root and under `<locale>.lproj/` (`Pass.pickImage` chooses one).
`formatFieldValue` applies the date, number and currency keys. `BoundedImage` draws one image,
decoded by the kernel's own PNG decoder (`passes-ui-9`). `PassFront` draws the pass in the issuer's
design, by type, with `logoText`, the transit type and its images, and washes an expired or voided
pass in the host's colours (`passes-ui-10`). `PassBack` prints each value through the formatter.

## Security

See [`SECURITY.md`](SECURITY.md) for the trust-claim surface every
implementation must uphold and how to report a vulnerability.

## Build & test

```bash
swift build
swift test
```

iOS-specific code paths build via `xcodebuild` against an iOS simulator.

## License

Apache 2.0. See [`LICENSE`](LICENSE).
