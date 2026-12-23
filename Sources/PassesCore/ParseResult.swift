import Foundation

/// What a parse produced. `tampered` is a security event, so never fold it into `malformed`;
/// `unsupported` is a valid archive using a feature the parser does not handle.
public enum ParseResult: Sendable, Equatable {
    case success(ParsedPass)
    case tampered(reason: TamperReason)
    case malformed(reason: MalformedReason)
    case unsupported(reason: UnsupportedReason)
}

public enum TamperReason: Sendable, Equatable {
    /// The PKCS#7 detached signature failed cryptographic verification against `manifest.json`.
    case manifestSignatureMismatch
    /// A file's SHA-1 hash in `manifest.json` did not match the file's actual contents.
    case fileHashMismatch
    /// The signature blob is not a well-formed PKCS#7 envelope, or embeds one subject and key twice
    /// under different alternative names.
    case signatureCryptoFailure
    /// The CMS / PKCS#7 envelope parsed cleanly but the verifier could not pair it
    /// with a signing certificate. Two shapes reach this arm:
    ///
    ///  1. The envelope contains zero SignerInfo entries (a structurally legal but
    ///     vacuous CMS).
    ///  2. The first SignerInfo's identifier (IssuerAndSerialNumber or
    ///     SubjectKeyIdentifier) does not match any certificate in the envelope's
    ///     certificate set.
    ///
    /// Both are folded together because the operational signal is identical: the
    /// envelope is well-formed but unsignable, which a corrupt blob is not.
    /// Distinct from `signatureCryptoFailure` (structural corruption and unexpected
    /// crypto exceptions) so telemetry can distinguish a malformed-but-parseable
    /// envelope from a genuine cryptographic miss. Surfaced as a separate arm
    /// because folding it into `signatureCryptoFailure` hid the wpass-4js
    /// regression: a misclassified signer-ID code path looked identical in logs
    /// to a corrupted blob, which bought the bug months of unflagged production
    /// exposure.
    case signerCertificateMissing
    /// The signature verified, but no chain that meets the rules reaches a bundled Apple anchor, and
    /// `ParserConfig.acceptSelfSignedCertificates` is off.
    case signatureUntrusted
}

public enum MalformedReason: Sendable, Equatable {
    case notAZipArchive
    case missingPassJson
    case missingManifest
    case invalidPassJson
    case invalidManifest
    /// Not returned by the default parser; a bad `.strings` file drops its locale.
    /// Kept for exhaustive switches.
    case invalidStrings
    case resourceLimitExceeded(limit: ResourceLimit)
}

/// Which guard from `ParserConfig` tripped. Surfaced separately from the structural failures
/// so monitoring (via `TelemetryGuard`) can distinguish a misconfiguration from an attack
/// payload.
public enum ResourceLimit: Sendable, CaseIterable {
    case archiveSize
    case entryCount
    case entrySize
    case jsonDepth
    case jsonStringSize
    case imagePixelCount
    case localeCount
    /// The sum of every entry's decompressed bytes passed `ParserConfig.maxInflatedBytes`.
    case inflatedSize
    /// A name over `maxNameChars`, or a JSON key or entry name over the fixed byte or mark limits,
    /// which `limitFrom` does not return.
    case nameLength
    case valueLength
    case stringsEntryCount
    case stringsSize
    case certificateCount
    case jsonKeyCount
    case fieldCount
    case passTextLength
}

public enum UnsupportedReason: Sendable, Equatable {
    case formatVersion(version: Int)
    /// The pass.json declared a top-level pass-style key this parser does not implement.
    case unknownPassStyle(raw: String)
    case encryptedArchive
}

// `toFailureKind()` lives in `ParseFailureKind.swift`. The finer-grained
// `toFailureReason()` flattening is deferred with the `TelemetryGuard` port.
