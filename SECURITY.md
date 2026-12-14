# Security Policy

`passes-iOS` is a security-sensitive component of Walt: parsed PDF passes,
their encrypted storage, and rendering go through this package. The
trust-claim surface mirrors `passes-android`.

## Trust-claim surface

Implementations of the public protocols in this package MUST uphold:

- **Untrusted input.** Every byte that arrives at `PassParser` /
  `PDFImporter` is treated as fully untrusted. No MIME or file-extension
  branching may relax validation.
- **Bounded work.** PDF decode and image decode are bounded. The parser caps
  archive size, entry count, entry size, nesting depth, string length and
  manifest names before the expensive steps: a manifest string over 1,024
  bytes, or more manifest keys than the archive has entries, is refused before
  the JSON parse. The format-level threats are enumerated once for both
  platforms in the passes-android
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
  Hashes and the signature are over each entry's bytes as shipped. An archive
  read from a stream stops being read once it passes the size cap, whatever
  size the source declares.
- **No content in logs.** Telemetry uses enum-only signatures; pass content
  and PII are never logged or sent to a network.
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
- **Deletion overwrites.** A delete or a replacement overwrites the old content
  in the database file with zeros (`secure_delete`), in the same transaction.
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

## What a host must do

The kernel draws what it is asked to; these obligations stay with the host, because the
kernel cannot see what a host draws around it. The reasoning is in the passes-android
[scannable card threat model](https://github.com/tutu-wallet/passes-android/blob/e5248a9/docs/SCANNABLE_CARD_THREAT_MODEL.md)
(C1, C2, Threat 4, and the signature status concession). What follows summarises it; the
bounds set there apply in full.

- **Where no signature badge shows, state the status in the kernel's words.** A host
  whose detail or import screen shows a pass without the `PassFront` badge draws the string
  `signatureStatusWords(_:locale:)` returns, whole and as one string, and maps no status to
  words of its own. It passes the pass's own stored status (on an import screen, the one
  parsed from the file) and the user's locale, never a locale the pass supplies or one that
  varies with the status. The function returns text and draws nothing, so drawing it is the
  host's. Further bounds:
  - The words may sit in a collapsed Details section only where the screen draws `PassFront`
    with its badge off. A screen with a face of its own shows them in view at every status;
    on an import screen they show without any interaction.
  - They are drawn whole and unjoined, beside no tick, shield, seal or other mark of approval,
    and never appear in a list.
  - Nothing else on the screen varies with status, and no pass is routed by status to a path
    that states none.
- **Show the pass type yourself.** The code panel carries no "Created by you" caption. The
  host shows its own "Pass type" row on a detail or scan screen. Every list of its own, an
  archive of the same items included, names each item's class, so the user has seen it before
  the detail screen opens. That screen opens only from such a list or straight after creation
  or import, never from a deep link, shortcut or widget, and any other showing of the code is
  reached only through it. `ScannableCardView` and `ScannableCardScreen` with `.hostedTypeRow`
  show no caption either, so the same applies beside them.
- **Where a code shows, draw no payload text of your own.** `ScannableCodePanel` and
  `ScannableCardScreen` read the payload back verbatim, inside bidi isolates. A host that
  shows a code draws no payload text beside it, even with `showReadback` off. This includes the
  confirmation that shows a code decoded from an image. The two exceptions are the edit form
  and the kernel's `BarcodeCreateConfirmSheet`, which isolates what it shows.
- **Give the code panel a bounded width and no height bound, in a vertical scroll.** A height
  bound cuts the readback, and a tighter one shrinks the code.
- **Known residual: `PassFront` does not clip its content to its shape.** Marks stacked in a
  pass field can be drawn over a host's row beside it. The host clips `PassFront` to its shape.

## Reporting a vulnerability

Open a private security advisory via GitHub's "Report a vulnerability"
flow on this repository, or email the project maintainer privately. Please
do **not** file a public issue for security concerns.
