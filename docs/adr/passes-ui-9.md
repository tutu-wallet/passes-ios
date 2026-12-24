# passes-ui-9: Pass images are decoded in Swift

`BoundedImage` decodes PNG with a decoder of the kernel's own, a port of the passes-android one at `b629df0`, so that no platform image codec reads pass image bytes. The bounds and the chunks read are Android's, and `SECURITY.md` states them. The colour-space order and the refusals are Android's too, as in section 6 of its [`TRUST_CLAIMS.md`](https://github.com/tutu-wallet/passes-android/blob/b629df0/passes-ui/TRUST_CLAIMS.md). `docs/adr/passes-ui-6.md` says where a list may draw such an image, and a document's list thumbnail is drawn the same way. This record holds what differs.

- **Surface.** The decoder is package-visible, not public. `BoundedImage` is the only public way in from bytes; `PassFront` draws a pass's images through the same decode (`passes-ui-10`).
- **Colour space.** CoreGraphics takes no matrix and curve as numbers. Numbers that match sRGB or Display P3 take the named space; other numbers are written by the kernel into a minimal ICC profile of its own, which the platform reads. No byte of a file's profile reaches it. A number that does not fit the profile's 16.16 fixed point, a gamma that rounds to 0 there, and a profile the platform refuses, are drawn as sRGB.
- **Cache.** It holds decoded pixels and no image bytes. An entry is found by the SHA-256 of the bytes and the bounds, and weighs its pixels and 1,024 bytes.
- **Waiting.** A cancelled view stops waiting at once, whether its decode is queued or running. A running decode still finishes and is kept, so slow images ahead in line delay the ones behind them.
- **Clearing.** A view made before `clear()` keeps the image it holds and puts nothing back in that cache while its bytes and bounds stay the same.
- **Faults.** Swift catches no trap and no failed allocation: either ends the process, where Android refuses a fault in the decode as `Other`.
- **Memory.** Each decode holds the file, two rows and its output twice.
- **Unsafe buffers.** The row and filter loops use unsafe buffers, whose safety rests on the preconditions in `PngFilters`, `PngPixelFormat` and `PngRows`.
- **Layout.** With both sides fixed the image is fitted in them, as on Android. With a side open Android's view does not grow past the image's own pixels, and this one does: it is at most twice as tall as the width it is offered and twenty times as wide as the height it is offered. Offered neither side, it takes its own pixel size, scaled down into the same shapes. A frame of a more extreme shape is not filled along its long side. For an image within those shapes, `scaledToFill()`, a frame with both sides, `clipped()` and `contentShape(Rectangle())` fill a tile and crop; without the last, the cropped part still takes taps. While loading, and after a refusal, a square takes the image's place.
- **Trailing zlib bytes.** As on Android, image data is inflated only until the rows are filled, so a stream's checksum is checked only if zlib reaches it on the way.

Not applied, as on Android: EXIF orientation, a gain map, `cICP`, and a tone curve stored as a table other than sRGB's.
