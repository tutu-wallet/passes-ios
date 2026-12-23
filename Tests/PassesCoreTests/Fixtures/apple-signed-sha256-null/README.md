# `apple-signed-sha256-null/` fixture

Real Apple-signed pkpass artifacts from a Tickster event ticket, reduced to the two files the
verifier needs. Used by `SignatureVerifierTests.realTicksterSignedPkpassIsAppleVerified`.

## Why this fixture matters

The `SignerInfo` uses bare `rsaEncryption` for `signatureAlgorithm`, like `apple-signed/`. What
differs is the SHA-256 digest `AlgorithmIdentifier`: Tickster encodes it as
`SEQUENCE { sha256, NULL }` at both `SignedData.digestAlgorithms` and `SignerInfo.digestAlgorithm`,
where Apple PassKit and Tixly leave the parameters absent. RFC 5754 s2 requires receivers to
accept both. swift-certificates 1.19.x derives an absent-parameters identifier from the signature
algorithm and compares with `==`, so without the SHA-2 arm of the digest-parameter rewrite in
`normalizeCMSSignatureAlgorithm` this genuine pass reads `.tampered(.manifestSignatureMismatch)`.
The fixture is the regression guard for that fix, and
`ticksterFixtureCarriesNullSHA256ParametersAtBothLevels` pins the shape so a renewal cannot
silently swap in a pass that no longer exercises it.

## What's here

- `manifest.json`: file digests only, no PII. `sha256(manifest.json)` equals the signed
  `messageDigest` attribute (`1b536f81...`), proving the content is untampered.
- `signature`: detached PKCS#7 / CMS blob. Embeds the Apple WWDR **G4** intermediate and the
  Tickster leaf (CN `Pass Type ID: pass.com.tickster.common`, O `Tickster AB`, an issuer
  identity, not user data). Chain: leaf -> WWDR G4 (embedded) -> Apple Root CA (bundled anchor).

`pass.json` and the image assets are deliberately not included: `pass.json` is the only entry
with event and ticket content, and the manifest digest comparison does not need it.

## Android

No Android counterpart: BouncyCastle resolves the digest from the OID alone and never reads the
parameters, so this shape verifies there without a fix.

## Shelf life

The leaf's `notAfter` is **2026-12-26T22:03:51 UTC**. The parser checks chains at the current
time, so this fixture stops being `.appleVerified` once that passes. Tests therefore verify it at
`AppleSignedFixture.pinnedTime`, 2026-06-01 UTC, which is inside the leaf's and the bundled WWDR
intermediates' validity periods. Do not move the pin past the earliest `notAfter` in the chain, and
re-check it when a fixture is renewed. `SignatureVerifierTests` also pins that both fixtures are not
`.appleVerified` after their leaves expire.

## Renewal procedure

Steps 1, 2 and 4 of `apple-signed/README.md`, plus one requirement: the replacement pass must
keep the explicit-NULL SHA-2 encoding at both levels. `openssl asn1parse -inform DER -in
signature` must show `sha256` immediately followed by `NULL` inside the `digestAlgorithms` SET
and again inside the `SignerInfo`; the pinning test fails otherwise.
