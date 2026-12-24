import Foundation

/// Encodes a `Pass` as an unsigned `.pkpass` holding only what `Pass` keeps, for a pass whose original
/// archive was not kept. No `signature` is written, so the parser reads it back as `.unsigned`.
public enum PassEncoder {
    /// `.success` bytes read back, unsigned ones accepted, to `pass`, bar a barcode the parser drops
    /// (`pass-model-1`). Compresses and parses the whole archive, so call it off the main thread.
    public static func encode(_ pass: Pass, config: ParserConfig = ParserConfig()) -> PassEncodeResult {
        writePassArchive(pass, config: config)
    }
}

/// What `PassEncoder.encode` produced.
public enum PassEncodeResult: Sendable, Equatable {
    /// The archive. `barcodeIsRead` is false when it holds a barcode that this parser drops: a non-ASCII
    /// message declared in a charset it does not know.
    case success(Data, barcodeIsRead: Bool)
    /// The archive would break this limit of `ParserConfig`.
    case limitExceeded(ResourceLimit)
    /// A locale tag is not written as a `<tag>.lproj/` directory: it cannot name one, repeats another, or
    /// begins with U+FEFF, though the parser accepts such a tag from a folder name that begins with two.
    case invalidLocaleTag
    /// The parser would read something else back: it drops, shortens or normalises part of this pass.
    /// Also the result should the system zlib fail.
    case unrepresentable
}
