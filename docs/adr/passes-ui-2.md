# passes-ui-2: EAN-13 / UPC-A / Code39 render through hand-rolled 1D encoders; QR ships UTF-8 without ECI

Apple ships no CoreImage generator for EAN-13, UPC-A or Code39, so `PassesCore.OneDimensionalBarcodeEncoder` encodes them into single-row `BarcodeMatrix` values from the GS1 / AIM module patterns, with no new dependency. Shape matches what Android's ZXing renders: Code39 wide:narrow 2:1, UPC-A as the leading-zero EAN-13 symbol, quiet zones included. Where an encoder's margin is under the symbology's quiet zone (CoreImage QR, EAN-13's right side), `PassesUI` adds the white to the raster before drawing. `BarcodeRenderer` rasterizes the row with nearest-neighbor upscale so modules stay crisp, and `CompactCodeView`'s 1D arm routes through the same encoder.

## One encode entry point

`PassesCore.BarcodeEncoder` is the single encode entry for every `ScannableFormat`. The 1D trio goes through `OneDimensionalBarcodeEncoder`; QR, Code128, PDF417 and Aztec go through the CoreImage generators (pinned error correction and the Latin-1 charset posture are in `barcode-decode-1`). `BarcodeRenderer.cgImage(payload:format:)`, `CompactCodeView.renderImage` and the trial-encode gate on the storage layer's scannable-card write paths all call it, so save-time approval and draw-time render judge encodability with the same code and cannot diverge.

The encoder re-validates structure (charset, exact length, check digit via `ScannableFormatConstraints`) and returns `nil` on failure. It refuses an empty payload for every format, so an empty QR renders the failure tile rather than the empty-but-scannable symbol `CIQRCodeGenerator` emits; a persisted row is never empty, so this is reachable only with a caller-constructed in-memory card.

Failure visuals: the 1D trio degrades to a 1x1 grey placeholder on detail surfaces; QR / Code128 and the compact path show their failure tiles. Rows on disk that clear the validator but fail the encode (the CJK-density case) are not backfilled: they show the failure tile and stay editable to a valid payload.

Correctness is pinned by structural table tests plus a Vision decode round-trip per symbology (`OneDimensionalBarcodeEncoderTests`, `OneDRoundTripTests`).

## QR ships UTF-8 without an ECI header

Android pins ZXing's QR character set to UTF-8 with an ECI header because ZXing otherwise transliterated non-Latin-1 payloads. `CIQRCodeGenerator` always encodes raw UTF-8 bytes and exposes no ECI control, and hand-rolling a QR encoder only to emit the header was rejected. The de-facto mobile convention, UTF-8 without ECI, is accepted.

- `QrCharsetRoundTripTests` round-trips Android's original defect payload (accented Latin plus CJK; literal at `QrCharsetRoundTripTests.swift:22`), CJK-only and supplementary-plane payloads verbatim through `BarcodeEncoder` and Vision.
- `qrByteModeCeilingIsExactAtTheBoundary` pins the absence of an ECI header: its 2331-byte success arm fails if the generator ever spends capacity on one (Vision decodes both forms alike, so the round-trip suite cannot detect it). The v40-M byte-mode ceiling is therefore 2331 on iOS where Android's header lowers it to 2330.
- Residual accepted risk: a strictly spec-conformant reader defaults ECI-less symbols to Latin-1 and shows mojibake for non-ASCII payloads. ASCII is unambiguous everywhere.

## Pass barcodes follow the declared charset

A pkpass barcode declares its `messageEncoding`, and `PassBarcodeBytes` writes that charset's bytes or draws no code. An ASCII message is kept and drawn whatever it declares, UTF-16 and unknown names included: its bytes are the same in every charset issuers use. A non-ASCII message must declare UTF-8, ISO-8859-1, US-ASCII or UTF-16 (`BarcodeMessageEncoding`), else it is dropped at import and not drawn from a stored row. passes-android applies that list to every message; iOS differs because it runs no charset converter for an ASCII one. A refused code leaves its alt text on screen.

| Message | QR | Aztec, PDF417 | Code128 |
|---|---|---|---|
| ASCII, any declared charset | drawn | drawn | drawn |
| non-ASCII, declared UTF-8 | drawn as UTF-8 | drawn as UTF-8 behind an ECI header | none |
| non-ASCII, declared ISO-8859-1 | drawn as ISO-8859-1 | drawn as ISO-8859-1 | none: the generator takes ASCII |
| non-ASCII, declared US-ASCII, UTF-16 or anything else | none | none | none |

ISO-8859-1 is QR's default, so those bytes need no header, and they are the ones passes-android writes. A reader that guesses the charset instead, as Vision does, can still misread some accented text in such a QR. Writing UTF-8 there would suit that reader and hand every other one bytes the issuer did not declare.

### Aztec and PDF417 declared UTF-8 carry an ECI header (ruled 2026-12-27)

Without a header readers take these symbols' bytes for ISO-8859-1, and the CoreImage generators write none. For a non-ASCII message declared UTF-8, `EciSymbols` builds the codewords itself, announcing the bytes by ECI assignment 26, as passes-android does, and `CIBarcodeGenerator` draws them from a `CIAztecCodeDescriptor` or `CIPDF417CodeDescriptor`. The header path uses `BarcodeEncoder`'s levels (Aztec 33%, PDF417 level 3), and keeps the quiet zones and PDF417's shape of 2.7 to 3.5 to 1. The encoder compacts bytes only, so it holds at most 1,869 bytes of UTF-8 in Aztec (less where runs need stuffed bits) and 1,084 in PDF417; a longer message draws no code. Every other case still goes to the format's own generator.

Such a symbol counts as drawable when a pass offers several barcodes, so it wins over a later QR.

Accepted risk: a reader without ECI support may refuse the symbol or read other text.

`PassBarcodeCharsetTests` and `EciSymbolTests` round-trip short messages through Vision, and the first shows the refused writings reading back wrong. Long ones are read back from the descriptor's words, since which of them Vision reads differs from machine to machine. One fixed module pattern per format, checked against ZXing 3.5.4, also runs where Vision reads no code.

Android source: `passes-android-main/passes-ui/src/main/kotlin/is/walt/passes/ui/ScannableCardView.kt`.
