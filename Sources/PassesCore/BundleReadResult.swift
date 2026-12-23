/// Outcome of one `PassBundleReader.read`. Each arm counts the entries that reached the sink:
/// `accepted` with bytes, `skipped` without. It holds no name and no bytes.
public enum BundleReadResult: Sendable, Equatable {
    /// Every file entry was delivered and the central directory agreed with them.
    case completed(accepted: Int, skipped: Int)
    /// The sink returned `.stop`; nothing after that entry was read.
    case stopped(accepted: Int, skipped: Int)
    /// The bundle was refused. Entries delivered before stay delivered; the failing one was not.
    case rejected(reason: BundleRejection, accepted: Int, skipped: Int)

    public var accepted: Int {
        switch self {
        case .completed(let accepted, _), .stopped(let accepted, _), .rejected(_, let accepted, _): return accepted
        }
    }

    public var skipped: Int {
        switch self {
        case .completed(_, let skipped), .stopped(_, let skipped), .rejected(_, _, let skipped): return skipped
        }
    }
}

public enum BundleRejection: Sendable, Equatable {
    /// Not a readable ZIP: bad, truncated, unsupported or inconsistent with its central directory.
    case notAZipArchive
    /// The caller's stream failed; nothing is known about the bytes.
    case sourceUnreadable
    /// An entry name is a zip-slip shape or over `ZipStreamReader.maxNameBytes`.
    case unsafeEntryName
    /// Two entries share a name.
    case duplicateEntryName
    case limitExceeded(limit: BundleLimit)

    /// The flat form, one value per arm and per limit.
    public func toFailureReason() -> BundleFailureReason {
        switch self {
        case .notAZipArchive: return .notAZipArchive
        case .sourceUnreadable: return .sourceUnreadable
        case .unsafeEntryName: return .unsafeEntryName
        case .duplicateEntryName: return .duplicateEntryName
        case .limitExceeded(.archiveSize): return .archiveSizeLimit
        case .limitExceeded(.entryCount): return .entryCountLimit
        case .limitExceeded(.entrySize): return .entrySizeLimit
        case .limitExceeded(.cumulativeSize): return .cumulativeSizeLimit
        }
    }
}

/// `BundleRejection` as a single enum, for counting failures without strings.
public enum BundleFailureReason: Sendable, Equatable, CaseIterable {
    case notAZipArchive
    case sourceUnreadable
    case unsafeEntryName
    case duplicateEntryName
    case archiveSizeLimit
    case entryCountLimit
    case entrySizeLimit
    case cumulativeSizeLimit
}
