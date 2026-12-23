import Foundation

/// The single concrete `PassParser`. Stitches the security-critical slices (`extractSafely`,
/// `verifyManifest`, `verifySignature`, `decodePassJson`) plus `parseStrings` and
/// `readPngDimensions` into a non-throwing pipeline whose every error path lands on a
/// `ParseResult` arm.
///
/// **Pipeline order is load-bearing.** It mirrors the trust hierarchy the public surface
/// partitions along: structural validity (extract) -> integrity binding (manifest hash chain) ->
/// cryptographic provenance (signature) -> semantic content (pass.json, strings, images).
/// Reordering any earlier step past a later one would let a structural attack surface as a
/// tampering / unsupported reason or vice versa, mis-routing the trust UI.
///
/// **Concurrency.** Stateless beyond the immutable `ParserConfig`; every helper takes the
/// work-in-progress entries as parameters, so one instance is safe to call from any number of
/// threads concurrently.
///
/// **Telemetry.** Android brackets `parse` with telemetry; the iOS `ParserConfig` has no
/// telemetry guard, so all telemetry calls are dropped from this port.
internal struct DefaultPassParser: PassParser {
    private let config: ParserConfig

    init(config: ParserConfig) {
        self.config = config
    }

    func parse(source: PassSource) -> ParseResult {
        runPipeline(source)
    }

    private func runPipeline(_ source: PassSource) -> ParseResult {
        let entries: [(name: String, bytes: [UInt8])]
        let archive: [UInt8]
        switch extractSafely(source, config: config) {
        case .failure(let reason): return .malformed(reason: reason)
        case .success(let e, let bytes): (entries, archive) = (e, bytes)
        }

        let manifestBytes: [UInt8]
        switch verifyManifest(entries) {
        case .failed(let failure): return manifestFailureToResult(failure)
        case .ok(let bytes): manifestBytes = bytes
        }

        let signatureStatus: SignatureStatus
        switch resolveSignature(entries, manifestBytes: manifestBytes) {
        case .halt(let result): return result
        case .cont(let status): signatureStatus = status
        }

        let pass: Pass
        switch decodePassJson(entries, config: config) {
        case .failed(let failure): return passJsonFailureToResult(failure)
        case .ok(let p): pass = p
        }

        let imageEntries = imageEntries(entries)
        let locales: [PassLocale: LocalizedStrings]
        switch collectLocales(entries, imageLocales: imageEntries.compactMap(\.locale)) {
        case .halt(let result): return result
        case .cont(let value): locales = value
        }

        // The pass's own text first, which also bounds what each table is asked to look up.
        let tables = [LocalizedStrings.empty] + locales.values
        guard tables.allSatisfy({ pass.textFits(config.maxPassTextChars, in: $0) }) else {
            return limitResult(.passTextLength)
        }

        let images: ParsedImages
        switch collectImages(imageEntries) {
        case .halt(let result): return result
        case .cont(let value): images = value
        }

        let assembled = Pass(
            type: pass.type,
            serialNumber: pass.serialNumber,
            description: pass.description,
            organizationName: pass.organizationName,
            expirationDate: pass.expirationDate,
            voided: pass.voided,
            colors: pass.colors,
            frontFields: pass.frontFields,
            backFields: pass.backFields,
            barcode: pass.barcode,
            images: images.topLevel,
            locales: locales,
            logoText: pass.logoText,
            transitType: pass.transitType,
            localizedImages: images.localized
        )
        return .success(
            ParsedPass(pass: assembled, signatureStatus: signatureStatus, archiveBytes: Data(archive)))
    }

    private func resolveSignature(
        _ entries: [(name: String, bytes: [UInt8])],
        manifestBytes: [UInt8]
    ) -> Phase<SignatureStatus> {
        guard let signatureBytes = entries.first(where: { $0.name == signatureFileName })?.bytes else {
            // No signature blob. Lenient default surfaces `.unsigned`; strict mode treats absence
            // as a security event, routed through `.signatureCryptoFailure` (same category of
            // refusal as "the bytes did not parse as a CMS envelope").
            return config.acceptUnsignedArchives
                ? .cont(.unsigned)
                : .halt(.tampered(reason: .signatureCryptoFailure))
        }
        let verdict = verifySignature(
            signatureBytes: signatureBytes, manifestBytes: manifestBytes, config: config,
            now: currentVerificationTime())
        switch verdict {
        case .ok(let status): return .cont(status)
        case .failed(let reason): return .halt(.tampered(reason: reason))
        case .tooManyCertificates: return .halt(limitResult(.certificateCount))
        }
    }

    /// `imageLocales` are the tags of locales that hold an image: the caps count them with the strings locales.
    private func collectLocales(
        _ entries: [(name: String, bytes: [UInt8])], imageLocales: [String]
    ) -> Phase<[PassLocale: LocalizedStrings]> {
        // Two-pass: identify locale-bearing names so the cap fires before any .strings parsing.
        let stringsEntries = entries.compactMap { entry -> (locale: String, bytes: [UInt8])? in
            guard let locale = lprojStringsLocale(entry.name) else { return nil }
            return (locale, entry.bytes)
        }
        if stringsEntries.count > config.maxLocaleCount {
            return .halt(limitResult(.localeCount))
        }
        // Lengths before the tags are hashed.
        let tags = stringsEntries.map(\.locale) + imageLocales
        if tags.contains(where: { $0.utf16.count > config.maxNameChars }) {
            return .halt(limitResult(.nameLength))
        }
        if Set(tags.map(PassLocale.init)).count > config.maxLocaleCount {
            return .halt(limitResult(.localeCount))
        }
        // A locale whose .strings does not parse is dropped, not fatal: its bytes already passed
        // the manifest and signature checks, so only its text is lost.
        var map: [PassLocale: LocalizedStrings] = [:]
        var read = 0
        for entry in stringsEntries {
            switch parseStrings(entry.bytes, config: config, read: &read) {
            case .ok(let strings): map[PassLocale(entry.locale)] = strings
            case .failed(let failure):
                if let halt = stringsFailureHaltOrNil(failure) { return .halt(halt) }
            }
        }
        return .cont(map)
    }

    /// An entry under an image name that is not a PNG is left out, not fatal: its bytes already passed the
    /// manifest check. A PNG over the pixel cap fails the pass.
    private func collectImages(_ candidates: [ImageEntry]) -> Phase<ParsedImages> {
        var images = ParsedImages()
        for entry in candidates {
            guard let dimensions = readPngDimensions(entry.bytes) else { continue }
            if dimensions.exceeds(pixelCount: config.maxImagePixelCount) {
                return .halt(limitResult(.imagePixelCount))
            }
            let bytes = ImageBytes(bytes: Data(entry.bytes))
            if let locale = entry.locale {
                images.localized[PassLocale(locale), default: [:]][entry.role] = bytes
            } else {
                images.topLevel[entry.role] = bytes
            }
        }
        return .cont(images)
    }
}

/// An archive entry under a pass image name; `locale` is nil for one at the root.
private struct ImageEntry {
    let locale: String?
    let role: ImageRole
    let bytes: [UInt8]
}

/// Kept images, top-level and per locale.
private struct ParsedImages {
    var topLevel: [ImageRole: ImageBytes] = [:]
    var localized: [PassLocale: [ImageRole: ImageBytes]] = [:]
}

/// The entries named `<role>.png` at the root or `<locale>.lproj/<role>.png` one directory down, the basename
/// in any ASCII case, so U+212A does not pass for `k`. Every other name is ignored.
private func imageEntries(_ entries: [(name: String, bytes: [UInt8])]) -> [ImageEntry] {
    entries.compactMap { entry in
        let parts = entry.name.utf8.split(separator: slash, omittingEmptySubsequences: false)
        guard parts.count <= 2, let basename = parts.last,
            let role = TextBounds.lookup(roleByBasename, asciiLowercased(basename))
        else { return nil }
        if parts.count == 1 { return ImageEntry(locale: nil, role: role, bytes: entry.bytes) }
        guard let locale = droppingSuffix(lprojDirectorySuffix, from: parts[0]) else { return nil }
        return ImageEntry(locale: locale, role: role, bytes: entry.bytes)
    }
}

private func asciiLowercased(_ bytes: some Collection<UInt8>) -> String {
    utf8String(bytes.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 })
}

/// `bytes` without `suffix`, if it ends with it byte for byte and something is left.
private func droppingSuffix(_ suffix: String, from bytes: some BidirectionalCollection<UInt8>) -> String? {
    let length = bytes.count - suffix.utf8.count
    guard length > 0, bytes.suffix(suffix.utf8.count).elementsEqual(suffix.utf8) else { return nil }
    return utf8String(bytes.prefix(length))
}

/// Continuation outcome of a pipeline stage that can short-circuit with a pre-baked `ParseResult`.
private enum Phase<T> {
    case cont(T)
    case halt(ParseResult)
}

/// The hash-mismatch arm is the only manifest failure that constitutes tampering. Every other
/// arm collapses onto `missingManifest` / `invalidManifest`, mirroring Android.
private func manifestFailureToResult(_ failure: ManifestFailure) -> ParseResult {
    switch failure {
    case .missing: return .malformed(reason: .missingManifest)
    case .hashMismatch: return .tampered(reason: .fileHashMismatch)
    case .invalidJson, .invalidShape, .invalidHashFormat, .selfReferentialEntry, .extraEntry, .missingEntry:
        return .malformed(reason: .invalidManifest)
    }
}

private func passJsonFailureToResult(_ failure: PassJsonFailure) -> ParseResult {
    switch failure {
    case .missing: return .malformed(reason: .missingPassJson)
    case .invalidJson, .invalidShape: return .malformed(reason: .invalidPassJson)
    case .jsonDepthExceeded: return limitResult(.jsonDepth)
    case .jsonStringTooLong: return limitResult(.jsonStringSize)
    case .textTooLong(let limit): return limitResult(limit)
    case .unknownFormatVersion(let version): return .unsupported(reason: .formatVersion(version: version))
    case .unknownPassStyle(let raw): return .unsupported(reason: .unknownPassStyle(raw: raw))
    }
}

private func limitResult(_ limit: ResourceLimit) -> ParseResult {
    .malformed(reason: .resourceLimitExceeded(limit: limit))
}

/// The resource-limit trip still fails the pass; a structural failure only drops the locale.
private func stringsFailureHaltOrNil(_ failure: StringsFailure) -> ParseResult? {
    switch failure {
    case .valueTooLong: return limitResult(.jsonStringSize)
    case .textTooLong: return limitResult(.valueLength)
    case .tooManyEntries: return limitResult(.stringsEntryCount)
    case .tooMuchText: return limitResult(.stringsSize)
    case .invalidEncoding, .unterminatedString, .unterminatedComment, .badStructure, .badEscape:
        return nil
    }
}

private func lprojStringsLocale(_ name: String) -> String? {
    // A valid PKPASS keeps locale dirs at the archive root, so the locale segment must be
    // non-empty and slash-free. Path traversal is already rejected upstream.
    guard let locale = droppingSuffix(lprojStringsSuffix, from: name.utf8), !locale.utf8.contains(slash)
    else { return nil }
    return locale
}

private let roleByBasename: [String: ImageRole] = [
    "logo.png": .logo,
    "logo@2x.png": .logoRetina,
    "logo@3x.png": .logoSuperRetina,
    "icon.png": .icon,
    "icon@2x.png": .iconRetina,
    "icon@3x.png": .iconSuperRetina,
    "strip.png": .strip,
    "strip@2x.png": .stripRetina,
    "strip@3x.png": .stripSuperRetina,
    "background.png": .background,
    "background@2x.png": .backgroundRetina,
    "background@3x.png": .backgroundSuperRetina,
    "thumbnail.png": .thumbnail,
    "thumbnail@2x.png": .thumbnailRetina,
    "thumbnail@3x.png": .thumbnailSuperRetina,
    "footer.png": .footer,
    "footer@2x.png": .footerRetina,
    "footer@3x.png": .footerSuperRetina,
]

private let slash = UInt8(ascii: "/")
private let lprojDirectorySuffix = ".lproj"
private let lprojStringsSuffix = ".lproj/pass.strings"
