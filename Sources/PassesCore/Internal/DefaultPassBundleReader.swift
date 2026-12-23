import Foundation

/// `PassBundleReader` over `ZipStreamReader`: the allowlist picks delivery, directories are hidden.
internal struct DefaultPassBundleReader: PassBundleReader {
    /// Directory entries are not passes, so they get their own ceiling to bound the names held.
    static let minimumDirectoryAllowance = 1024

    let config: BundleConfig

    func read<Failure: Error>(
        source: PassSource, sink: (BundleEntry) throws(Failure) -> BundleVisit
    ) throws(Failure) -> BundleReadResult {
        let zip = ZipStreamReader(
            limits: ZipStreamLimits(
                maxArchiveBytes: config.maxArchiveBytes,
                maxInflatedBytes: config.maxCumulativeBytes,
                maxEntryBytes: config.maxEntryBytes,
                maxEntries: config.maxEntries,
                maxDirectoryEntries: max(config.maxEntries, Self.minimumDirectoryAllowance)))
        var accepted = 0
        var skipped = 0
        let result = try zip.read(
            zipSource(source),
            handling: { name in
                name.utf8.last != UInt8(ascii: "/") && config.allowlist.accepts(name) ? .deliver() : .drain()
            },
            onEntry: { (entry: ZipStreamEntry) throws(Failure) -> ZipVisit in
                if entry.isDirectory { return .proceed }
                let ordinal = accepted + skipped
                let visit: BundleVisit
                if let bytes = entry.data {
                    accepted += 1
                    visit = try sink(.accepted(name: entry.name, ordinal: ordinal, bytes: bytes))
                } else {
                    skipped += 1
                    visit = try sink(.skipped(name: entry.name, ordinal: ordinal))
                }
                return visit == .stop ? .stop : .proceed
            })
        switch result {
        case .completed: return .completed(accepted: accepted, skipped: skipped)
        case .stopped: return .stopped(accepted: accepted, skipped: skipped)
        case .rejected(let reason, _):
            return .rejected(reason: rejection(reason), accepted: accepted, skipped: skipped)
        }
    }

    private func zipSource(_ source: PassSource) -> ZipSource {
        switch source {
        case .bytes(let data): return .data(data)
        case .stream(let stream, let hint): return .stream(stream, sizeHintBytes: hint)
        }
    }

    private func rejection(_ reason: ZipRejection) -> BundleRejection {
        switch reason {
        case .sourceUnreadable: return .sourceUnreadable
        case .unsafeEntryName: return .unsafeEntryName
        case .duplicateEntryName: return .duplicateEntryName
        case .limitExceeded(.archiveSize): return .limitExceeded(limit: .archiveSize)
        case .limitExceeded(.entryCount), .limitExceeded(.directoryEntryCount):
            return .limitExceeded(limit: .entryCount)
        case .limitExceeded(.entrySize): return .limitExceeded(limit: .entrySize)
        case .limitExceeded(.inflatedSize): return .limitExceeded(limit: .cumulativeSize)
        case .notAZipArchive, .truncated, .undecodableEntryName, .checksumMismatch, .sizeMismatch,
            .centralDirectoryMismatch, .unsupported:
            return .notAZipArchive
        }
    }
}
