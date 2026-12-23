# Wire-order `signedAttrs` and the CMS algorithm pre-pass

Background for `SignatureVerifier.swift`, `WireOrderSignedAttrs.swift` and
`CMSSignatureAlgorithmNormalizer.swift`.

## The bug

RFC 5652 says a CMS signature covers the DER encoding of `SignedAttributes`, and DER requires a
SET's elements sorted by their encodings. Some issuers' tooling signs the elements in the order
it emitted them instead (seen: `contentType`, `messageDigest`, `signingTime`, whose encodings
`0x18` / `0x23` / `0x1c` are not ascending).

swift-asn1's `DER.lazySet` throws `"SET OF fields are not lexicographically ordered"`, and
`CMSSignerInfo` deliberately routes `signedAttrs` through `DER.set`, so such a blob fails at
parse and swift-certificates supplies nothing. Apple Wallet, Google Wallet, FossWallet and
OpenSSL all verify over the bytes as received and accept these passes. Without a fallback, both kernels wrongly
reject these passes, through different arms. BouncyCastle parses the set and re-encodes it sorted
before hashing, so Android reported `Tampered(ManifestSignatureMismatch)`. swift-certificates fails at
parse, so iOS reported `Tampered(SignatureCryptoFailure)`. Each kernel now carries a wire-order fallback.

## Why the fallback is shaped the way it is

swift-certificates parses `SignerInfo.signedAttrs` as OPTIONAL, and when it is absent
`CMS.isValidSignature` verifies the signature directly over the `dataBytes` it is handed. The
fallback strips `[0] signedAttrs` from the blob and passes the attribute bytes, in the order
received, as `dataBytes`. The library still locates the signer certificate, enforces its own
`digestAlgorithmFor(signatureAlgorithm) == digestAlgorithm` cross-check, verifies the signature
under the leaf's public key, and builds the chain through the same `Verifier` and
`ChainPolicy` as the strict path. No second copy of the
`appleVerified` / `selfSigned` / `certChainIncomplete` mapping exists.

Rejected alternatives:

- **Reusing the library's parsed structures.** `CMSContentInfo` / `CMSSignedData` /
  `CMSSignerInfo` are `internal`, not `@_spi(CMS) public`.
- **Letting the library classify the chain on the unmodified blob.** `CMS.isValidSignature`
  checks the signature before the chain, so a blob whose signature it rejects never reaches
  chain validation.
- **Sorting `signedAttrs` into DER order and re-verifying.** The signature is over the unsorted
  bytes, so this reproduces the failure.
- **A full hand-parse.** It would re-implement leaf selection and chain classification.

## The fallback's own digest comparison is load-bearing

Stripping `signedAttrs` also strips the one signed attribute the library validates: it compares
`messageDigest` against the digest of the content, and never looks at `contentType`. Without
redoing that comparison, a tampered `manifest.json` would keep a valid signature over its
untouched attributes and verify. Mutation-tested: removing the comparison makes a tampered
manifest pass. Both halves of the binding are read from one parse, so the digest checked is
lifted out of the very bytes verified.

## Fail-closed floor

The fallback returns nil, leaving the strict path's verdict standing and never relabelling it,
for anything but a blob carrying a single SignerInfo with a present
`[0] signedAttrs` holding exactly one single-valued `messageDigest` whose digest matches.
A BER blob is given definite lengths first (see the pre-pass), so it is judged by the same rule.

The single-signer guard is load-bearing, not defense-in-depth: `reserialized` emits exactly one
SignerInfo, so the library never sees extra signers and its own `"Too many signatures"` check
cannot catch them. Mutation-tested.

## The algorithm pre-pass

Every step reads the same bytes: a blob in BER, with indefinite or padded lengths, is first
re-encoded with minimal definite ones (`withDefiniteLengths`). Without this step the rewrites below
and the fallback find nothing to work on in such a blob, and a correct signature that needs one of
them reads `Tampered`. Signatures are made over minimal definite lengths, and the library restores
them too before it reads the SignedData, so the step cannot make a tampered pass verify.

`normalizeCMSSignatureAlgorithm` then fixes three encodings swift-certificates rejects. The first two
are targeted structurally at the sole SignerInfo, the third moves whole certificates. These rewrites
never touch the bytes of a certificate, whose own signature covers its algorithm identifiers:

1. **Bare `rsaEncryption` `signatureAlgorithm`** -> the implied `shaNNNWithRSAEncryption`. Apple
   PassKit ships the bare OID.
2. **`digestAlgorithm` parameters in the encoding the library does not derive** -> the one it
   does. `AlgorithmIdentifier(digestAlgorithmFor:)` maps `.sha1WithRSAEncryption` to `.sha1`,
   which carries NULL, and every SHA-2 signature algorithm to a `...UsingNil`
   (absent-parameters) variant. The comparison is `==` on a synthesized `Hashable`, so
   parameters must match exactly: an absent-parameters SHA-1 identifier fails, and so does a
   NULL-carrying SHA-2 one. RFC 5754 s2 says generators MUST omit the parameters for SHA-2 but
   receivers MUST accept both, so both shapes are legal on the wire.

On (2), the SHA-2 arm answers an observed failure: Apple PassKit and Tixly encode SHA-256 with
parameters absent, but Tickster (`pass.com.tickster.common`) encodes `SEQUENCE { sha256, NULL }`
at both levels. The `apple-signed-sha256-null/` test fixture is a real Tickster signature. The
SHA-1 arm closes a legal-encoding gap: both real SHA-1 pkpasses inspected already carry NULL at
both levels.

Android cannot exhibit either of these two gaps: BouncyCastle's
`DefaultCMSSignatureAlgorithmNameGenerator.getSignatureName` resolves the algorithm from the two
OIDs alone and never reads `getParameters()` (checked against bcpkix-jdk18on 1.84). The Tickster
pass verifies on Android and would read `Tampered` on iOS without the rewrite, which is why both
arms are carried.

Two levels carry a `digestAlgorithm`: the SignerInfo, and the SignedData-level
`digestAlgorithms` SET. The library checks them separately (`expectedDigestAlgorithm ==
signer.digestAlgorithm` for the first, `digestAlgorithms.contains(signer.digestAlgorithm)` for
the second), so both must end up in the derived encoding. Issuers need not use the same encoding
at both levels and all four combinations are legal, so each is evaluated independently and
whichever side differs is rewritten. Fixing one level alone trades one false `Tampered` for
another.

No digest rewrite is attempted unless the SET is a single identifier for the same digest that can be
kept in step: the library parses it with `DER.set`, which requires lexicographic order, so
re-encoding one member of a larger set risks breaking the ordering, and a larger set cannot be
guaranteed to hold the rewritten identifier the `contains` check looks for. Only
`SEQUENCE { oid }` and `SEQUENCE { oid, NULL }` are rewritten; any other parameters are left
alone.

3. **Embedded certificates out of DER order** -> sorted. The library parses the `[0] certificates`
   set with `DER.set`, which throws when its members are not in ascending order of their encodings,
   so without the sort such a pass reads `Tampered`. The order says nothing about trust: the signer
   is found by its identifier, and the chain is built by issuer and key.

The signature covers none of what the three rewrite, so no rewrite can make a tampered pass verify.
