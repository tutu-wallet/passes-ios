# `apple-signed/` fixture

Real Apple-signed pkpass artifacts from a Tixly Chroniques ticket. `manifest.json` and `signature`
are copied verbatim from the Android kernel's `apple-signed` fixture. Used by
`SignatureVerifierTests.realAppleSignedPkpassIsAppleVerified` to run the full production verifier
path against a wire shape Apple ships, on top of the bundled Apple Root CA anchor set.

## Why this fixture matters

The `SignerInfo` uses the bare `rsaEncryption` OID (`1.2.840.113549.1.1.1`, parameters absent)
for `signatureAlgorithm` and conveys the hash separately in `digestAlgorithm` (`sha256`).
swift-certificates 1.19.x does not recognize the bare OID, so without the
`normalizeCMSSignatureAlgorithm` pre-pass the verifier reports this valid pass as
`.tampered(.manifestSignatureMismatch)`. This fixture is the regression guard for that fix.

## What's here

- `manifest.json`: file digests, no PII. `sha256(manifest.json)` equals the signed
  `messageDigest` attribute, proving the content is untampered.
- `signature`: detached PKCS#7 / CMS blob. Embeds the Apple WWDR **G4** intermediate and the
  Tixly leaf certificate (CN `Pass Type ID: pass.com.tixly`, an issuer identity, not user data).
  Chain: leaf -> WWDR G4 (embedded) -> Apple Root CA (bundled anchor).

- `signature-without-intermediate`: the same blob with the embedded G4 certificate removed and the
  enclosing DER lengths shortened. Certificates are not signed content, so the signature still
  verifies; the chain only reaches the bundled Apple Root CA through the bundled G4 intermediate.

`pass.json` and the localized `*.lproj/pass.strings` files are deliberately not included: they
hold the passenger, event and ticket-number content, and the manifest digest comparison does not
need them.

## Shelf life

The leaf's `notAfter` is **2027-02-04T10:18:41 UTC**. The parser checks chains at the current
time, so this fixture stops being `.appleVerified` once that passes. Tests therefore verify it at
`AppleSignedFixture.pinnedTime`, 2026-06-01 UTC, which is inside the leaf's and the bundled WWDR
intermediates' validity periods. Do not move the pin past the earliest `notAfter` in the chain, and
re-check it when a fixture is renewed. `SignatureVerifierTests` also pins that both fixtures are not
`.appleVerified` after their leaves expire.
`signature-without-intermediate` also needs the bundled WWDR G4 intermediate.

## Renewal procedure

1. Obtain any current Apple-signed pkpass (any vendor; Apple Wallet sample passes work).
2. Unzip it and copy `manifest.json` and `signature` here, replacing the existing files. Do not
   copy `pass.json`, `*.lproj/` or image assets: they carry PII and the verifier does not need
   them.
3. Keep the Android and iOS copies of `manifest.json` and `signature` byte-identical
   (`shasum -a 256`). `signature-without-intermediate` exists only here.
4. Regenerate `signature-without-intermediate` from the new `signature`:
   - Find the one embedded intermediate certificate, the one that issued the leaf, inside the
     `[0]` certificates field of the SignedData. Its DER bytes must occur exactly once in the blob.
   - Delete those bytes. Subtract their length from the DER length of every enclosing element:
     the outer ContentInfo SEQUENCE, its `[0]` wrapper, the SignedData SEQUENCE and the
     certificates `[0]` field. Rewrite each length field in its original width.
   - Check that the result parses (`openssl cms -cmsout -inform DER -print`), that the removed
     bytes equal the bundled intermediate (`shasum -a 256`), and that only the leaf remains.
   - If the new pass was issued through a different intermediate, bundle that one first.
5. Run `swift test --filter PassesCoreTests`. The test
   `realAppleSignedPkpassWithoutEmbeddedIntermediateIsAppleVerified` checks that the regenerated
   blob still verifies through the bundled intermediate.
