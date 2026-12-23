# Bundled Apple Trust Anchors

This directory holds the certificates `verifySignature` (in `Internal/SignatureVerifier.swift`)
consults when classifying a PKCS#7 signature blob's chain. They load once as a static set
(`AppleTrustAnchors.swift`); the parser never fetches certificates over the network. A valid
signature whose chain extends beyond what is bundled here, or fails the chain rules (every issuer
allowed to issue, every certificate but the root valid when the pass is parsed), surfaces as
`SignatureStatus.certChainIncomplete` under the default lenient config. With
`acceptSelfSignedCertificates: false` (`ParserConfig.strict`) the result is
`tampered(.signatureUntrusted)` (test `wireOrderSignedAttrsRejectedUnderStrictConfig`).

## Trust anchors (root CAs)

These are the trust roots for chain validation. A chain that terminates at any of them
yields `SignatureStatus.appleVerified`.

| File | Subject | SHA-256 fingerprint | Validity |
|------|---------|---------------------|----------|
| `apple-root-ca.cer` | CN=Apple Root CA, OU=Apple Certification Authority, O=Apple Inc., C=US | `B0:B1:73:0E:CB:C7:FF:45:05:14:2C:49:F1:29:5E:6E:DA:6B:CA:ED:7E:2C:68:C5:BE:91:B5:A1:10:01:F0:24` | 2006-04-25 to 2035-02-09 |
| `apple-root-ca-g2.cer` | CN=Apple Root CA - G2, OU=Apple Certification Authority, O=Apple Inc., C=US | `C2:B9:B0:42:DD:57:83:0E:7D:11:7D:AC:55:AC:8A:E1:94:07:D3:8E:41:D8:8F:32:15:BC:3A:89:04:44:A0:50` | 2014-04-30 to 2039-04-30 |
| `apple-root-ca-g3.cer` | CN=Apple Root CA - G3, OU=Apple Certification Authority, O=Apple Inc., C=US | `63:34:3A:BF:B8:9A:6A:03:EB:B5:7E:9B:3F:5F:A7:BE:7C:4F:5C:75:6F:30:17:B3:A8:C4:88:C3:65:3E:91:79` | 2014-04-30 to 2039-04-30 |

## Known intermediates (WWDR)

These are added as additional intermediates so a signature blob that omits its
intermediate can still chain to a bundled root. They are not trust anchors on their
own: a chain that stops at one of these without reaching a root above is
`certChainIncomplete`, not `appleVerified`.

| File | Subject | SHA-256 fingerprint | Validity |
|------|---------|---------------------|----------|
| `apple-wwdr-g3.cer` | CN=Apple Worldwide Developer Relations Certification Authority, OU=G3, O=Apple Inc., C=US | `DC:F2:18:78:C7:7F:41:98:E4:B4:61:4F:03:D6:96:D8:9C:66:C6:60:08:D4:24:4E:1B:99:16:1A:AC:91:60:1F` | 2020-02-19 to 2030-02-20 |
| `apple-wwdr-g4.cer` | CN=Apple Worldwide Developer Relations Certification Authority, OU=G4, O=Apple Inc., C=US | `EA:47:57:88:55:38:DD:8C:B5:9F:F4:55:6F:67:60:87:D8:3C:85:E7:09:02:C1:22:E4:2C:08:08:B5:BC:E1:4C` | 2020-12-16 to 2030-12-10 |
| `apple-wwdr-g6.cer` | CN=Apple Worldwide Developer Relations Certification Authority, OU=G6, O=Apple Inc., C=US | `BD:D4:ED:6E:74:69:1F:0C:2B:FD:01:BE:02:96:19:7A:F1:37:9E:04:18:E2:D3:00:EF:A9:C3:BE:F6:42:CA:30` | 2021-03-17 to 2036-03-19 |

The legacy WWDR CA (G1, expired 2023-02-07) is intentionally not bundled: any signature chaining
to it predates 2023, and bundling an expired anchor would muddy the trust posture without buying
coverage.

## Sources

On 2026-05-05 all certificates except `apple-wwdr-g4.cer` were exported from the macOS system keychain and cross-checked against
the copies inside `Xcode.app`'s `DVTFoundation.framework`. Their fingerprints match the values
Apple publishes at
<https://www.apple.com/certificateauthority/>.

`apple-wwdr-g4.cer` was downloaded on 2026-12-14 from
<https://www.apple.com/certificateauthority/AppleWWDRCAG4.cer>. Apple's page lists no
fingerprint for it, so it was checked three ways. Its SHA-256 matches the copy the Android
kernel bundles. It is byte-identical to the G4 certificate embedded in the real Apple-signed
fixture under `Tests/PassesCoreTests/Fixtures/apple-signed`. `openssl verify -x509_strict`
against the bundled `apple-root-ca.cer` succeeds, and the certificate is issued by Apple Root CA.

A reviewer can re-derive any of these locally with:

```sh
openssl x509 -in <file>.cer -inform DER -noout -subject -fingerprint -sha256
```

## Updating

Adding or removing a root or intermediate (for example a future G7 WWDR) is a deliberate trust
decision. A root changes the set of signers considered Apple-issued; an intermediate changes only
which signatures may leave it out. The change must:

1. Update this file (table row, source, SHA-256 fingerprint).
2. Update `bundledTrustAnchorFilenames` and `bundledIntermediateFilenames` in
   `AppleTrustAnchors.swift`.
3. Update the expected counts and the pinned SHA-256 table in `AppleTrustAnchorsTests` and pass
   `swift test`. The test checks that the bundled files load, the counts match, root subjects are
   distinct and every listed file hashes to its pinned value. Re-derive each changed fingerprint with the
   `openssl` command and compare it with Apple's published value or another independent source.
