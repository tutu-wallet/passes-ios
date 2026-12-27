# Security Policy

`passes-iOS` is a security-sensitive component of Walt: parsed PDF passes,
their encrypted storage, and rendering go through this package. The
trust-claim surface mirrors `passes-android`.

## Trust-claim surface

Implementations of the public protocols in this package MUST uphold:

- **Untrusted input.** Every byte that arrives at `PassParser` /
  `PDFImporter` is treated as fully untrusted. No MIME or file-extension
  branching may relax validation.
- **One question before a document is stored.** `DocumentImporter.import`
  asks the host once, after the document has decoded or rendered and before
  anything is stored, with a preview made from pixels the kernel already drew
  and, for an image, the code read from it or why there is none to offer, a
  failed code read included. A decoded image raster is redrawn into the
  kernel's own bitmap and is independent of the imported bytes. It
  offers no code that the card validator refuses or the encoder cannot draw,
  and the answer can leave the code out but not change it. `restore` is for a
  wallet file and asks nobody: it keeps a code only where the decoder reads
  the very payload, byte for byte, and format that the file names, one the
  validator refuses included. The kernel cannot see whether a host that
  answers `import` put the question to the user.
- **Bounded work.** PDF decode and image decode are bounded. The parser caps
  archive size, entry count, entry size, nesting depth, string length,
  manifest names and the certificates in a signature before the expensive
  steps: a manifest string over 1,024 bytes, or more manifest keys than the
  archive has entries, is refused before the JSON parse, and a signature that
  embeds more than eight certificates before its chain is checked. The
  format-level threats are enumerated once for both platforms in the passes-android
  [PDF threat model](https://github.com/tutu-wallet/passes-android/blob/main/docs/PDF_THREAT_MODEL.md);
  where the iOS controls differ, the decision is recorded in `docs/adr/`.
  `manifest.json`, `pass.json` and `.strings` files are decoded strictly as
  UTF-8, UTF-16 or UTF-32, chosen by a byte order mark, else by UTF-16's
  NUL-byte pattern, else UTF-8 (UTF-32 only with a mark). A surrogate pair
  written as two UTF-32 code points is read as that character; a lone
  surrogate, and any bytes that do not decode, fail the file and are never
  replaced. A `manifest.json` or `pass.json` that does not decode refuses the
  pass; a `.strings` file that does not decode drops its locale and the pass
  still imports. `pass.json`'s depth and string-length limits apply to the
  UTF-8 form of the decoded text, and the JSON parser reads that same text.
  A pass image, at the root or as `<locale>.lproj/<role>.png`, is kept only when it starts
  with a PNG signature and header, and its declared pixel count is capped from that header;
  any other entry under an image name is left out of the parsed pass. The parser decodes no
  image. Hashes and the signature are over each entry's bytes as shipped. An archive
  read from a stream stops being read once it passes the size cap, whatever
  size the source declares.
- **Pass images are decoded in Swift.** `BoundedImage`, and `PassFront` through the same decode,
  read PNG with a decoder of the kernel's own (`docs/adr/passes-ui-9.md`), so no platform image
  codec sees pass image bytes. A source over 4096 x 4096 pixels of area or 65,535 on a side is
  refused from its header. The output is sampled down to the caller's `ImageRenderBounds` and never
  enlarged, and at most two decodes run at once. The view fits the image, never stretching it, and
  is at most twice as tall as the width it is offered and twenty times as wide as the height it is
  offered, so a file's shape cannot take over a layout. Only the chunks that carry the picture are
  read, inflated no further than the header allows; a colour profile is capped at 256 KiB and read
  as numbers. The system zlib inflates both, in the app process. No CRC is checked. The image drawn
  is built from the decoder's own pixels.
- **Bundles of archives are capped at the outer layer.** A `.pkpasses` file is a
  ZIP of ZIPs, and the per-archive limits above bound only one archive.
  `PassBundleReader` applies `BundleConfig` caps (entry count, per-entry and
  cumulative decompressed bytes, outer compressed bytes) before the entry that
  passes one is handed over, and delivers each inner archive as bytes for the caller
  to run through `PassParser`, so the single-archive hardening and signature
  check run unchanged on every inner pass. Entry names reach only the sink and
  the allowlist, never a result.
- **The streaming ZIP reader treats its input as untrusted.** `ZipStreamReader`, which
  the bundle reader is built on, holds one entry's bytes at a time, stops inflating when a
  cap is passed, checks each entry's CRC-32 and sizes, and then requires the
  central directory and end record to match the entries. A truncated or
  inconsistent archive never reads as complete. Entries delivered before a
  refusal stay delivered, so a caller that needs all or nothing stages them.
  In what it accepts, the central directory and end record hold nothing that leads a reader starting
  from the end, or following a ZIP64 locator, to another archive; entry content is not searched
  (`docs/adr/zip-reader-1.md`).
- **The ZIP writer holds to the reader's rules.** `ZipStreamWriter` checks names and limits before
  bytes reach the caller's sink, refuses a file that is itself a symbolic link, holds its buffers and a
  directory record per entry, logs nothing and deletes nothing. An archive is complete only once
  `finish` returns (`docs/adr/zip-writer-1.md`).
- **An encoded pass is unsigned and partial.** `PassEncoder` writes `pass.json`, `manifest.json`, the
  images and the `.strings` tables that `Pass` holds, and no `signature`: it reads back as
  `.unsigned`, and `ParserConfig.strict` refuses it. It does not claim to be the issuer's file, to
  keep the signature status the pass was imported with, or to hold what `Pass` does not, the pass
  type and team identifiers, `webServiceURL`, `authenticationToken` and `nfc` among them. The manifest
  is an integrity index, not provenance. Success means the parser read the bytes back to an equal
  `Pass`, bar a barcode it drops for its charset, which is written as it is and reported
  (`docs/adr/pass-model-1.md`). Text that was shortened or left out when a stored row loaded stays
  so. The archive holds the pass in the clear, so a host protects and removes it as it does the
  original.
- **Text limits.** Directory entries count towards the entry limit. The byte and mark limits
  on names and keys, the run limits and the link limit are fixed; the rest are `ParserConfig`
  defaults.
  - Run after `pass.json` or `.strings` is parsed or read, and before the text is compared: a
    name over 256 UTF-16 units (serial, organisation, description, `logoText`, field key and
    label, alt text, locale name); a value over 8,192 (field value, barcode message, `.strings`
    key or value); more than 1,024 keys in one `.strings` file, or 1,048,576 units of `.strings`
    text across locales. Each refuses the pass.
  - Run before the parse, on the bytes, and refusing the pass: more than 4,096 keys in
    `pass.json`; an archive entry name or JSON key over 1,024 bytes; a JSON key with more than
    30 combining marks in a row.
  - A translated name (organisation, `logoText` looked up with `lookupName`, or a label named on
    a confirmation sheet) over 256 units or with a line break is not used; the pass's own text is.
  - Locales holding a `pass.strings` or an entry under an image name count together, each once,
    towards the 64-locale limit.
  - A field keeps only the formatting keys the parser knows, and a pass its first four distinct
    currency codes, in field order.
  - A pass holds at most 256 fields, all its lists together; more refuses the pass.
  - The labels and values of all fields hold at most 65,536 units together, counted for the
    pass's own text and again for each locale's, a line break counting 40 and a Thai or Lao vowel
    sign am counting 4; more refuses the pass.
  - A run of more than 30 scalars that attach to the one before, or of more than 128 regional
    indicators, refuses the pass in a serial number, organisation name or field key, and is
    shortened in every other name, label, value, alt text, `logoText` and `.strings` value. A
    barcode message is left as it is.
  - A `.strings` entry whose key has more than 30 marks in a row is left out, and a value
    with such a run is not looked up or scanned for links. A repeated key counts towards the
    `.strings` limits each time it is read.
  - A back field's value gives at most 64 links, and an address holding an ellipsis, or
    running on to one without white space, is not a link.
  - The front of a pass draws at most 128 units of a label and 128 of a value, 64 of a header's
    and of `logoText`, with three header fields, four secondary or auxiliary fields to a row and a
    line limit on every issuer text but a code's `altText`, which is at most 256 units and wraps
    inside the code's panel.
  - The front draws at most 2,048 units of a pass's labels, values and `logoText` in all, in
    reading order: later fields are cut short, then left out, and an ellipsis under the last row
    says that some were. A host that wants all of them lists `pass.frontFields`. The signed name,
    the badge, the expired label and the code are outside that count.
  - Storage refuses a pass whose text is over 4 MiB and holds the default limits on rows as
    they load: names and values are shortened, an over-long barcode message is emptied, a row
    keeps its first 256 fields and four currency codes, values past the total are shortened,
    and a locale, localized image or strings key over a limit is left out. An image that is no
    PNG within the pixel cap is left out. A formatting key or transit type this version does not
    know reads as absent. The stored archive is unchanged.
- **Barcode charsets.** An ASCII barcode message is drawn whatever charset is declared. A
  non-ASCII one declared other than UTF-8, ISO-8859-1, US-ASCII or UTF-16 is dropped at import
  and not drawn from a stored row. The code carries the declared charset's bytes, and none is
  drawn where the symbol cannot hold them. A non-ASCII Aztec or PDF417 message declared UTF-8
  is encoded by this package behind an ECI header, its length bounded before any of it is read
  into the symbol (`docs/adr/passes-ui-2.md`).
- **No content in logs.** Telemetry uses enum-only signatures; pass content
  and PII are never logged or sent to a network.
- **What Apple-verified means.** The signature checks out and its certificate chains to a bundled
  Apple root. Every issuer in the chain must be allowed to issue certificates, and every
  certificate but the root must be valid by the device's clock when the pass is parsed. There is
  no revocation check, and a pass stored earlier keeps the status it was given then. The status
  says an Apple-issued certificate signed the pass, not which organisation did.
- **Local only.** `PassStorage` writes are encrypted at rest and excluded
  from iCloud backup. There is no remote storage of pass data.
- **The original archive is kept.** An imported pass is stored with the exact
  `.pkpass` bytes it was parsed from, so it can be exported unchanged. Those
  bytes can hold fields the parser ignores, `webServiceURL` and
  `authenticationToken` among them; nothing in this package acts on them, and
  only `PassRepository.loadArchiveBytes` reads them back. The bytes can carry
  the issuer's update credential, so a host must never log them or send them
  to telemetry, and must tell the user before sharing an original pass that
  it includes that credential. `upsert` takes a `ParsedPass`, which only the
  parser makes, so a pass cannot be stored with a signature status or bytes
  from another file. A test-only initializer exists behind `@_spi(Testing)`;
  app code must not import it. An imported pass replaces a stored one with the
  same type, serial number and organisation name, all chosen by the file, so any
  import, signed or not, can replace a stored pass, its status and its archive;
  the user's own label for it is kept.
- **`nfc`, `webServiceURL` and update credentials are parsed and ignored.** So are
  `authenticationToken`, `personalization` and `personalizationToken`. `Pass` has no field for
  any of them, and nothing in this package makes a network request or registers a payment AID.
- **Deletion overwrites.** A delete or a replacement, localized images included, overwrites the
  old content in the database file with zeros (`secure_delete`), in the same transaction.
  After the first open of a database written by an earlier version, its free
  pages are overwritten once, in the background. Until that finishes, older
  content can remain; a failed run is tried again at the next open, and one
  stopped early, by closing the repository or by the app ending, continues
  there. A page reused before the overwrite reaches it can keep a fragment,
  under a page in size, of older content, and SQLite can rarely keep a
  fragment in a page it has reorganised. The rollback journal is truncated,
  not overwritten, after each change, and has the same protection class and
  backup exclusion as the database. Flash storage may keep earlier versions
  of a block. All of it stays under iOS Data Protection.
- **Confirmation gating.** Outbound URL / phone / email actions parsed out
  of a pass require explicit user confirmation before launch.
- **Formatted values are never scanned for links.** A value formatted by its date or number
  keys (`formatFieldValue`) is Foundation's text for an instant or a number this package parsed,
  with at most the pass's three currency letters, and `FieldLinkScanner.scanFieldValue` gives it
  no links, so a date such as `2026-12-05` is not offered as a phone number. `PassFront` and
  `PassBack` print values through it.
- **The face.** `PassFront` draws the issuer's colours, text and images (`passes-ui-10`), clipped
  to its rounded shape, where they take no tap outside it. Four things on it are the kernel's, each
  in a slot no issuer text enters and no image is drawn over: the signature badge, the line with the
  signed `organizationName`, the expired or voided label and the code on its white panel. The one
  image under them is the background of an event ticket with no strip, which lies under the whole
  face; the code's panel is opaque over it. An expired or
  voided pass is washed: the host's wash pair in place of the pass's colours, images without their
  colours, no background, and a dated label on a row of its own above the header. The one
  exception to the pair is a field over a strip, which is white on the strip held to `#767676` or
  darker (`passes-ui-10`). Which images draw
  never depends on signature status. Issuer artwork and text can still depict a badge, a chip, a
  seal or a code elsewhere on the face; what bounds that is where the real ones sit, and the status
  in words off the face. The signed name's line wears the issuer's colours, so a file can make it
  hard to read; the badge is the statement that counts, and it is outlined where the face would
  hide its shape.

## What a host must do

The kernel draws what it is asked to; these obligations stay with the host, because the
kernel cannot see what a host draws around it. The reasoning is in the passes-android
[scannable card threat model](https://github.com/tutu-wallet/passes-android/blob/1b11120/docs/SCANNABLE_CARD_THREAT_MODEL.md)
(C1, C2 and the concessions under them, and Threat 4). What follows summarises it; the
bounds set there apply in full, with the tests a host owes. `docs/adr/passes-ui-6.md` and
`docs/adr/passes-ui-7.md` restate those for a list and for colour, and say where iOS is stricter.

- **The list is the host's, on five conditions.** An archive, or any in-app view whose items
  open their detail surfaces, is such a list.
  1. No item carries a signature status, a verified mark or anything that varies with status.
  2. Every user-created and document item shows its class label, never truncated, displaced or
     covered by supplied text, and its accessibility label names the class.
  3. Every pass item carries the host's pass mark, and no other item does. The mark depicts the
     class and never approval, has 3:1 contrast or better, and sits in host colours on the
     host's surface, outside the pass tile, where no supplied text reaches it. The item's
     accessibility label names its `PassType`.
  4. No item draws artifact imagery, one image in a tile apart: no code from a payload or a pass's
     barcode, no page or document image from any other source, and nothing from the user's picker.
     A tile of host-fixed size and position may show the pass file's `backgroundColor` or a colour of
     the host's, with at most a letter or a glyph. On a pass it may show one image from the pass file,
     the same at every status, and on a document what `loadDocumentListThumbnail` returns, under the
     same conditions for every document; where that is nil, no image. Either is drawn by
     `BoundedImage` with `ImageRenderBounds` near twice the tile's size in pixels. Nothing of a file's
     pixels or colour reaches outside it, nor does its touch area, and nothing is stated by the tile alone.
  5. Each item opens a detail surface. A pass's states its signature status in words; any other
     item's shows the host's "Pass type" row.
- **Draw pass images and list thumbnails only through `BoundedImage`, or leave a pass's to
  `PassFront`.** A host decodes their bytes with no platform image codec or image loader of its
  own. A host that keeps a `PassImageCache` clears it once a deleted entry's row and its removal
  sheet have both left the screen: the cache holds decoded pixels, in memory only, until then, and
  the kernel cannot see a deletion. A view holds its own image for as long as it lives, after
  `clear()` too. On an import surface and an after-save surface the host uses no cache it keeps.
- **Off the list, two surfaces may draw an entry's tile:** a window that asks whether to remove
  that entry, and a confirm that lists the passes of a bundle. Conditions 1 to 4 hold there, and a
  bundle confirm's tiles show no image from the file.
  Every pass a bundle would save has a row, and the rows state no status. The host never says or
  implies that any of them is verified or comes from the organisation it names, and draws no mark
  of approval there. Supplied text is bidi-isolated and never covers or displaces the question or
  its answers, and the question carries none of it.
- **Colour carries no trust meaning.** No colour of an item, a tile or a face is chosen or varied
  by signature status, verification outcome or signing identity, nor by an identity the file
  claims, the palette tint in `passes-ui-7` apart.
- **Where no signature badge shows, state the status in the kernel's words.** A host
  whose detail or import screen shows a pass without the `PassFront` badge draws the string
  `signatureStatusWords(_:locale:)` returns, whole and as one string, and maps no status to
  words of its own. The same holds for a screen that shows a pass straight after its save. The
  host passes the pass's own stored status (on an import screen, the one parsed from the file)
  and the user's locale, never a locale the pass supplies or one that varies with the status.
  The function returns text and draws nothing, so drawing it is the host's. Further bounds:
  - The words may sit in a collapsed Details section only where the screen draws `PassFront`
    with its badge off. A screen with a face of its own shows them in view at every status;
    on an import screen they show without interaction or scrolling, above the face or where its
    height cannot move them; straight after a save, always above the face.
  - A Details section that holds them sits in the same place on every pass's detail screen, opens
    from a control on that screen, and only the user opens or closes it. The words come first in
    it, or straight after a "Pass type" row. Rows whose label the pass supplies sit under a host
    heading, never above the words, and supplied text is clipped to its row. Outside the face the
    host draws no pass image and writes nothing that reads as verified.
  - They are drawn whole and unjoined, beside no tick, shield, seal or other mark of approval,
    and never appear in a list.
  - Nothing else on the screen varies with status, and no pass is routed by status to a path
    that states none before the save. The first rule has two exceptions, on an import screen
    only, where the words are in view at every status. The control that saves the pass may differ
    by status in its style and its label: the label states no status, nothing on it reads as
    verified, it bears no mark of approval, an unverified pass's never looks more affirming than
    a verified one's, and what it does is the same. A control beside
    the words may open an explanation of them, at every unverified status or at none, and never
    for a verified pass. The words stay whole and are read by VoiceOver on their own. The
    explanation is the same sentence at each status that has it, takes nothing from the file,
    and never says or implies that a pass comes from the organisation it names.
  - A screen that shows a pass straight after its save opens only then, only for the one pass
    that save stored, and leads only to its detail screen or out. "Saved" is said in words, never
    by a tick. An explanation control there shows at every status or not at all.
- **Draw a formatted value as any other issuer text.** A host that lists fields in its own rows
  takes a back field's text and links together from `FieldLinkScanner.scanFieldValue`, and never
  scans `formatFieldValue`'s result. Neither isolates or cuts the text: the host applies `links`
  to `text` first, then puts bidi isolates around the result, clips it to its row and bounds its
  length. It builds a `FieldValueContext` once per screen from the current time and the user's
  locale and time zone, never ones a pass supplies, and does not scan long values again at every
  redraw.
- **The import question vouches for nothing.** The screen that puts
  `DocumentImporter.import`'s question to the user shows a document before it
  is stored, so before any "Pass type" row. Nothing the host draws there reads
  as verified.
- **Show the pass type yourself.** The kernel draws no provenance signal for a user-created card or
  a document on any surface, full screen included: `ScannableCardScreen`, `ScannableCardView`,
  `ScannableCodePanel`, `DocumentView` and `FullScreenDocumentView` carry no caption. The signal is
  the host's "Pass type" row on the detail surface. The row names the artifact class in the host's
  own words ("PDF", "Scanned"), never in words from the user or a file, and never as a kind of
  pass. It may sit in a collapsed Details section on that surface; host chrome may add to it, never
  replace it. Every list the host draws meets the five conditions above, so the user has seen the
  class before that surface opens. The detail surface of a card or document opens only from such a
  list or straight after creation or import, and `FullScreenDocumentView` only from that detail
  surface, never from a deep link, shortcut or widget; any other showing of a stored item's code,
  or of a stored document, a tile under `passes-ui-6` apart, is reached only through its detail
  surface. Nothing the host draws on a document surface or supplies to it reads as verified, the
  `closeButton` slot and the labels and colours of `DocumentSemantics` included, since a document
  can depict anything. The host pins with its own tests the row, the absence of a direct entry, and
  that what it supplies to a document surface, its full-screen chrome and the import question carry
  no verified wording or mark. For documents, D5.T in the passes-android [document
  ADR](https://github.com/tutu-wallet/passes-android/blob/1b11120/docs/adr/0005-pdf-document-support.md)
  is the source of the rule, of the accepted residual risk of a full-screen document and of the
  tests.
- **Isolate a document's display label.** It is a file's name or what was typed for it, and the
  kernel does not filter it. A host that draws it draws it in a text element of its own, joined to
  no other words, wrapped with `isolated(_:)` and clipped to a fixed number of lines, and pins
  this with a test.
- **Where a code shows, draw no payload text of your own.** `ScannableCodePanel` and
  `ScannableCardScreen` read the payload back verbatim, inside bidi isolates. A host that
  shows a code draws no payload text beside it, even with `showReadback` off. This includes the
  photo confirm that offers a code decoded from an image, where the words beside the offer are
  the kernel's (`codeActionWords`). Two surfaces are not meant: a code form, whose text is the
  payload the user edits or checks, and a confirmation that lists a restore's codes, each
  payload inside isolates.
- **An actionable code is in front of the user before it is saved (C4).**
  `QrPayloadKind.requiresCreateConfirmation(format:)` flags the codes and decides alone; a
  pass's own barcode is outside the rule. A flagged code is saved only from a surface that has
  put it in front of the user:
  - a code form, where the whole payload stands as text and has all been on screen;
  - a photo confirm, where the `codeActionWords` of every code read from a picture, flagged or
    not, stand beside a choice the user can turn off;
  - a format change, where the kernel's readback in the new format is on screen;
  - a restore, where one confirmation lists each flagged code with its scheme and isolated
    payload.

  On every surface only the save control saves, it saves the payload and format shown, and
  nothing the host writes says what the code does or vouches for it.
  `BarcodeCreateConfirmSheet` meets C4 through `init(payload:format:...)` only. All the bounds
  in [`docs/adr/passes-ui-8.md`](docs/adr/passes-ui-8.md) apply.
- **Give the code panel, `PassFront`, `PassBack` and `PassImportConfirm` a bounded width and no
  height bound, in a vertical scroll.** A height bound cuts text, a readback or a code. A view
  under the face that takes all the height it is offered, a scroll view or a colour in the same
  column, counts as a height bound. The back's height is an estimate until it has been scrolled
  through, so a host does not measure it or size a sheet by it.
- **Give `PassFront` the current time and the user's time zone.** `nowEpochMillis` decides the
  expired state and relative dates, and the environment's `timeZone` the day dates print as. A host
  never passes either from a pass. It turns `showExpiredOverlay` off only where its own surface
  states that the pass has expired or is void, and never by signature status.
- **A display face is the host's own font, with no colour glyphs.** Its predicate is true to what
  the font draws; the kernel does not check it.

## Reporting a vulnerability

Open a private security advisory via GitHub's "Report a vulnerability"
flow on this repository, or email the project maintainer privately. Please
do **not** file a public issue for security concerns.
