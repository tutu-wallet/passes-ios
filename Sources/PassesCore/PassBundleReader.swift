import Foundation

/// Reader for the outer layer of a `.pkpasses` bundle, a ZIP of `.pkpass` files.
///
/// It caps the sum across inner archives, which `ParserConfig` cannot, and never opens one: the
/// caller runs `PassParser` on each accepted entry, so per-pass limits and signature checks apply
/// unchanged. Entries arrive one at a time, in archive order. Directory entries are passed over and
/// take no ordinal, though their payload still counts against the byte caps. They have their own
/// ceiling, `maxEntries` or 1,024, whichever is larger, and passing it reports `.entryCount`.
/// Only NUL and white space may follow the end record.
public protocol PassBundleReader: Sendable {
    /// Streams `source` once on the calling thread; a caller's stream is not closed.
    ///
    /// A rejection stops delivery at the failing entry. Entries already delivered stay delivered, so
    /// a caller that needs all or nothing stages them until `.completed`. Never throws for anything
    /// the input does; an error thrown by `sink` propagates unchanged.
    func read<Failure: Error>(
        source: PassSource, sink: (BundleEntry) throws(Failure) -> BundleVisit
    ) throws(Failure) -> BundleReadResult
}

/// The way to obtain a `PassBundleReader`, and the names of the format.
public enum PassBundleReaderFactory {
    /// Apple's registered MIME type for a bundle.
    public static let mimeType = "application/vnd.apple.pkpasses"
    /// File extension of a bundle, without the dot.
    public static let fileExtension = "pkpasses"
    /// Extension of the inner pass entries, without the dot.
    public static let passEntryExtension = "pkpass"

    public static func create(config: BundleConfig = BundleConfig()) -> any PassBundleReader {
        DefaultPassBundleReader(config: config)
    }
}

/// Whether to read on after an entry.
public typealias BundleVisit = ZipVisit

/// One file entry of a bundle. `ordinal` is its 0-based position among file entries, accepted and
/// skipped alike.
///
/// `name` is untrusted text: never log it, send it to telemetry, or use it as a path or display
/// string unsanitised. Descriptions leave it out.
public enum BundleEntry: Sendable, Equatable {
    /// An allowlisted entry with its inflated bytes.
    case accepted(name: String, ordinal: Int, bytes: Data)
    /// An entry the allowlist declined; its bytes were only counted and checked.
    case skipped(name: String, ordinal: Int)

    public var name: String {
        switch self {
        case .accepted(let name, _, _), .skipped(let name, _): return name
        }
    }

    public var ordinal: Int {
        switch self {
        case .accepted(_, let ordinal, _), .skipped(_, let ordinal): return ordinal
        }
    }
}

extension BundleEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .accepted(_, let ordinal, let bytes): return "accepted(ordinal: \(ordinal), bytes: \(bytes.count))"
        case .skipped(_, let ordinal): return "skipped(ordinal: \(ordinal))"
        }
    }

    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["ordinal": ordinal]) }
}

/// Outcome of `sniffPassBundle`. A dispatch hint, never a trust decision.
public enum PassBundleSniff: Sendable, Equatable {
    /// The first entry is a root-level `.pkpass`.
    case bundle
    /// The first entry is some other file: a single pass or another ZIP.
    case notBundle
    /// Not a local file header, a directory first, or too few bytes to hold the first name.
    case undetermined

    /// Enough header to decide for any first name up to 255 bytes.
    public static let recommendedHeaderBytes = 285
}

/// Judges a file by the name in its first local file header, using `BundleEntryAllowlist.pkpassOnly`.
/// Pass at least `PassBundleSniff.recommendedHeaderBytes` of the start of the file.
public func sniffPassBundle(_ header: Data) -> PassBundleSniff {
    let fixed = 30
    let bytes = [UInt8](header.prefix(fixed + Int(UInt16.max)))
    guard bytes.count >= fixed, bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { return .undetermined }
    let length = Int(bytes[26]) | Int(bytes[27]) << 8
    guard length > 0, bytes.count >= fixed + length else { return .undetermined }
    // Latin-1 keeps every byte and cannot fail; only the ASCII suffix and `/` matter.
    let name = String(String.UnicodeScalarView(bytes[fixed..<fixed + length].map { Unicode.Scalar($0) }))
    if name.utf8.last == UInt8(ascii: "/") { return .undetermined }
    return BundleEntryAllowlist.pkpassOnly.accepts(name) ? .bundle : .notBundle
}
