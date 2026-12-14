# Security Policy

`passes-iOS` is a security-sensitive component of Walt: parsed PDF passes,
their encrypted storage, and rendering go through this package. The
trust-claim surface mirrors `passes-android`.

## Trust-claim surface

Implementations of the public protocols in this package MUST uphold:

- **Untrusted input.** Every byte that arrives at `PassParser` /
  `PDFImporter` is treated as fully untrusted. No MIME or file-extension
  branching may relax validation.
- **Bounded work.** PDF decode, image decode, and parser CPU time are
  bounded. The format-level threats are enumerated once for both platforms
  in the passes-android
  [PDF threat model](https://github.com/tutu-wallet/passes-android/blob/main/docs/PDF_THREAT_MODEL.md);
  where the iOS controls differ, the decision is recorded in `docs/adr/`.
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
  Opening a database written by an earlier version overwrites its free pages
  once for content deleted before (an attempt: if it fails the open still
  succeeds and the next open tries again); a page already reused can keep a fragment,
  under a page in size, of older content, and SQLite can rarely keep a
  fragment in a page it has reorganised. The rollback journal is truncated, not
  overwritten, after each change, and has the same protection class and backup
  exclusion as the database. Flash storage may keep earlier versions of a
  block. All of it stays under iOS Data Protection.
- **Confirmation gating.** Outbound URL / phone / email actions parsed out
  of a pass require explicit user confirmation before launch.

## Reporting a vulnerability

Open a private security advisory via GitHub's "Report a vulnerability"
flow on this repository, or email the project maintainer privately. Please
do **not** file a public issue for security concerns.
