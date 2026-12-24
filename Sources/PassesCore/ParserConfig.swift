import Foundation

/// Parse limits, applied before the work they bound, and trust toggles. `strict` rejects anything not
/// Apple-signed. Raise `maxInflatedBytes` along with `maxArchiveBytes`.
public struct ParserConfig: Sendable, Equatable {
    public let maxArchiveBytes: Int64
    public let maxEntries: Int
    public let maxEntryBytes: Int64
    public let maxJsonDepth: Int
    public let maxJsonStringBytes: Int
    public let maxImagePixelCount: Int
    public let maxLocaleCount: Int
    public internal(set) var acceptUnsignedArchives: Bool
    public let acceptSelfSignedCertificates: Bool
    public let maxInflatedBytes: Int64
    /// Text caps count UTF-16 units, as passes-android counts chars. Stored rows load under the defaults
    /// of all the limits, even where a host raised them.
    public let maxNameChars: Int
    public let maxValueChars: Int
    /// Entries in one `.strings` file, a repeated key counting each time.
    public let maxStringsEntries: Int
    /// `.strings` keys and values, summed over every locale.
    public let maxStringsChars: Int
    public let maxCertificates: Int
    /// Object keys in `pass.json`, at any depth.
    public let maxJsonKeys: Int
    /// Fields in all the lists of a pass together.
    public let maxFields: Int
    /// Labels and values of all fields, for the pass's own text and each locale; a line break counts 40.
    public let maxPassTextChars: Int

    public init(
        maxArchiveBytes: Int64 = Self.defaultMaxArchiveBytes,
        maxEntries: Int = Self.defaultMaxEntries,
        maxEntryBytes: Int64 = Self.defaultMaxEntryBytes,
        maxJsonDepth: Int = Self.defaultMaxJsonDepth,
        maxJsonStringBytes: Int = Self.defaultMaxJsonStringBytes,
        maxImagePixelCount: Int = Self.defaultMaxImagePixelCount,
        maxLocaleCount: Int = Self.defaultMaxLocaleCount,
        acceptUnsignedArchives: Bool = true,
        acceptSelfSignedCertificates: Bool = true,
        maxInflatedBytes: Int64 = Self.defaultMaxInflatedBytes,
        maxNameChars: Int = Self.defaultMaxNameChars,
        maxValueChars: Int = Self.defaultMaxValueChars,
        maxStringsEntries: Int = Self.defaultMaxStringsEntries,
        maxStringsChars: Int = Self.defaultMaxStringsChars,
        maxCertificates: Int = Self.defaultMaxCertificates,
        maxJsonKeys: Int = Self.defaultMaxJsonKeys,
        maxFields: Int = Self.defaultMaxFields,
        maxPassTextChars: Int = Self.defaultMaxPassTextChars
    ) {
        self.maxArchiveBytes = maxArchiveBytes
        self.maxEntries = maxEntries
        self.maxEntryBytes = maxEntryBytes
        self.maxJsonDepth = maxJsonDepth
        self.maxJsonStringBytes = maxJsonStringBytes
        self.maxImagePixelCount = maxImagePixelCount
        self.maxLocaleCount = maxLocaleCount
        self.acceptUnsignedArchives = acceptUnsignedArchives
        self.acceptSelfSignedCertificates = acceptSelfSignedCertificates
        self.maxInflatedBytes = maxInflatedBytes
        self.maxNameChars = maxNameChars
        self.maxValueChars = maxValueChars
        self.maxStringsEntries = maxStringsEntries
        self.maxStringsChars = maxStringsChars
        self.maxCertificates = maxCertificates
        self.maxJsonKeys = maxJsonKeys
        self.maxFields = maxFields
        self.maxPassTextChars = maxPassTextChars
    }

    public static let defaultMaxArchiveBytes: Int64 = 10 * 1024 * 1024
    public static let defaultMaxEntries: Int = 256
    public static let defaultMaxEntryBytes: Int64 = 4 * 1024 * 1024
    /// About three times the compressed cap: pass members are mostly PNGs that barely compress.
    public static let defaultMaxInflatedBytes: Int64 = 32 * 1024 * 1024
    public static let defaultMaxJsonDepth: Int = 16
    public static let defaultMaxJsonStringBytes: Int = 1 * 1024 * 1024
    public static let defaultMaxImagePixelCount: Int = 4096 * 4096
    public static let defaultMaxLocaleCount: Int = 64
    public static let defaultMaxNameChars: Int = 256
    public static let defaultMaxValueChars: Int = 8 * 1024
    public static let defaultMaxStringsEntries: Int = 1024
    public static let defaultMaxStringsChars: Int = 1024 * 1024
    public static let defaultMaxCertificates: Int = 8
    public static let defaultMaxJsonKeys: Int = 4096
    public static let defaultMaxFields: Int = 256
    public static let defaultMaxPassTextChars: Int = 64 * 1024

    /// A configuration that rejects unsigned and self-signed archives. Provided for tests
    /// and for an opt-in stricter ingestion mode; not the default per
    /// decision-wlt-0tn-q1.
    public static let strict: ParserConfig = ParserConfig(
        acceptUnsignedArchives: false,
        acceptSelfSignedCertificates: false
    )
}

// `telemetryGuard` field is deferred: `TelemetryGuard` is not part of this port.

extension ResourceLimit {
    /// The configured ceiling for this resource limit, expressed in the unit the parser
    /// actually compares against (bytes for size limits, count for everything else). Returned
    /// as `Int64` so the caller can compare without overflow concerns on archive sizes.
    ///
    /// The exhaustive `switch` is the drift detector: adding a `ResourceLimit` arm without
    /// giving it a `ParserConfig` field is a compile error here, so an enum value can never
    /// silently lack a backing limit.
    // One arm per case.
    // swiftlint:disable:next cyclomatic_complexity
    public func limitFrom(_ config: ParserConfig) -> Int64 {
        switch self {
        case .archiveSize: return config.maxArchiveBytes
        case .entryCount: return Int64(config.maxEntries)
        case .entrySize: return config.maxEntryBytes
        case .jsonDepth: return Int64(config.maxJsonDepth)
        case .jsonStringSize: return Int64(config.maxJsonStringBytes)
        case .imagePixelCount: return Int64(config.maxImagePixelCount)
        case .localeCount: return Int64(config.maxLocaleCount)
        case .inflatedSize: return config.maxInflatedBytes
        case .nameLength: return Int64(config.maxNameChars)
        case .valueLength: return Int64(config.maxValueChars)
        case .stringsEntryCount: return Int64(config.maxStringsEntries)
        case .stringsSize: return Int64(config.maxStringsChars)
        case .certificateCount: return Int64(config.maxCertificates)
        case .jsonKeyCount: return Int64(config.maxJsonKeys)
        case .fieldCount: return Int64(config.maxFields)
        case .passTextLength: return Int64(config.maxPassTextChars)
        }
    }
}
