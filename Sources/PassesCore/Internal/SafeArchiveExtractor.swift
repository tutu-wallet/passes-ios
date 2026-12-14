import Foundation

/// Outcome of running `extractSafely` over a `PassSource`. Internal only: the parser-glue layer
/// lifts a `failure` into `ParseResult.malformed`.
internal enum ExtractResult {
    /// Entries in central-directory order, so later steps iterate deterministically, and the
    /// whole archive as read from the source.
    case success(entries: [(name: String, bytes: [UInt8])], archive: [UInt8])
    case failure(reason: MalformedReason)
}

/// The one hardened ZIP-extraction entry point: size, count, name and extension guards, in memory only.
/// Limit hits are `ResourceLimitExceeded`; structural rejections are `notAZipArchive`.
internal func extractSafely(_ source: PassSource, config: ParserConfig) -> ExtractResult {
    let declaredSize: Int64?
    switch source {
    case .bytes(let data): declaredSize = Int64(data.count)
    case .stream(_, let hint): declaredSize = hint
    }
    if let declaredSize, declaredSize > config.maxArchiveBytes {
        return .failure(reason: .resourceLimitExceeded(limit: .archiveSize))
    }
    let bytes: [UInt8]
    switch materialize(source, maxBytes: config.maxArchiveBytes) {
    case .bytes(let read): bytes = read
    case .tooLarge: return .failure(reason: .resourceLimitExceeded(limit: .archiveSize))
    case .unreadable: return .failure(reason: .notAZipArchive)
    }
    if let magicFailure = magicByteFailure(bytes) {
        return .failure(reason: magicFailure)
    }
    return runZipPipeline(bytes, config: config)
}

private enum Materialized {
    case bytes([UInt8])
    case tooLarge
    case unreadable
}

/// Reads a stream only until it passes `maxBytes`; the caller owns it, and it is opened here but
/// never closed.
private func materialize(_ source: PassSource, maxBytes: Int64) -> Materialized {
    switch source {
    case .bytes(let data):
        return .bytes([UInt8](data))
    case .stream(let stream, _):
        if stream.streamStatus == .notOpen { stream.open() }
        var out = [UInt8]()
        let bufferSize = 16 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read < 0 { return .unreadable }
            if read == 0 { break }
            out.append(contentsOf: buffer[0..<read])
            if Int64(out.count) > maxBytes { return .tooLarge }
        }
        return .bytes(out)
    }
}

/// Returns `notAZipArchive` if the leading 4 bytes are neither a local-file-header nor an
/// end-of-central-directory signature.
private func magicByteFailure(_ bytes: [UInt8]) -> MalformedReason? {
    guard bytes.count >= magicPrefixLength else { return .notAZipArchive }
    let head = Array(bytes[0..<magicPrefixLength])
    let matches = head == localFileHeaderMagic || head == endOfCentralDirMagic
    return matches ? nil : .notAZipArchive
}

private func runZipPipeline(_ bytes: [UInt8], config: ParserConfig) -> ExtractResult {
    let rawEntries: [ZipReader.Entry]
    do {
        rawEntries = try ZipReader.read(
            bytes,
            perEntryByteLimit: config.maxEntryBytes,
            totalByteLimit: config.maxInflatedBytes
        )
    } catch ZipReader.ReadError.entryTooLarge {
        return .failure(reason: .resourceLimitExceeded(limit: .entrySize))
    } catch ZipReader.ReadError.totalTooLarge {
        return .failure(reason: .resourceLimitExceeded(limit: .inflatedSize))
    } catch {
        return .failure(reason: .notAZipArchive)
    }
    return assembleEntries(rawEntries, config: config, archive: bytes)
}

private func assembleEntries(
    _ rawEntries: [ZipReader.Entry],
    config: ParserConfig,
    archive: [UInt8]
) -> ExtractResult {
    var entries: [(name: String, bytes: [UInt8])] = []
    var seen = Set<String>()
    for entry in rawEntries {
        // Validate the name unconditionally, even for directory entries skipped afterward, so a
        // future change that acts on them cannot bypass the path-traversal guard.
        if pathTraversalReason(entry.name) != nil {
            return .failure(reason: .notAZipArchive)
        }
        if entry.name.hasSuffix("/") { continue }  // directory entry
        if !hasAllowedName(entry.name) {
            return .failure(reason: .notAZipArchive)
        }
        if seen.contains(entry.name) {
            return .failure(reason: .notAZipArchive)
        }
        if entries.count >= config.maxEntries {
            return .failure(reason: .resourceLimitExceeded(limit: .entryCount))
        }
        seen.insert(entry.name)
        entries.append((name: entry.name, bytes: entry.bytes))
    }
    return .success(entries: entries, archive: archive)
}

private func pathTraversalReason(_ name: String) -> MalformedReason? {
    let chars = Array(name)
    let isWindowsAbsolute = chars.count >= 2 && chars[1] == ":"
    // Strip a single trailing `/` so a directory entry like "en.lproj/" doesn't trip the
    // empty-segment check on the trailing slot. Empty intermediate segments ("foo//bar") and a
    // bare "/" still fail.
    let canonical = String(name.reversed().drop(while: { $0 == "/" }).reversed())
    let segmentsUnsafe = canonical.split(separator: "/", omittingEmptySubsequences: false)
        .contains { $0 == ".." || $0 == "." || $0.isEmpty }
    let unsafe =
        name.isEmpty
        || canonical.hasPrefix("/")
        || canonical.contains("\\")
        || isWindowsAbsolute
        || (canonical != "" && segmentsUnsafe)
    return unsafe ? .notAZipArchive : nil
}

private func hasAllowedName(_ name: String) -> Bool {
    // The PKCS#7 signature file ("signature") is the only PKPASS member with no extension. Allow
    // it only at the archive root; a nested `nested/signature` is a disallowed-extension entry.
    if name == signatureFileName { return true }
    let baseName = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? name
    guard let lastDot = baseName.lastIndex(of: ".") else { return false }
    let ext = baseName[baseName.index(after: lastDot)...].lowercased()
    return allowedExtensions.contains(ext)
}

private let magicPrefixLength = 4
private let localFileHeaderMagic: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
private let endOfCentralDirMagic: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
private let allowedExtensions: Set<String> = ["json", "png", "strings"]
