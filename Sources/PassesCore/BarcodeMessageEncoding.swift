import Foundation

/// The charsets a non-ASCII pass barcode message may declare; with another it is dropped and not drawn.
/// An ASCII message is kept and drawn whatever it declares.
public enum BarcodeMessageEncoding: Sendable, CaseIterable {
    case utf8
    case iso88591
    case usAscii
    case utf16

    /// The encoding a `messageEncoding` value names, by its name or a common alias, in any case, or nil.
    public static func of(_ messageEncoding: String) -> BarcodeMessageEncoding? {
        TextBounds.lookup(byName, messageEncoding.utf8.count > 32 ? messageEncoding : messageEncoding.lowercased())
    }

    package static func allows(_ message: String, declaredAs messageEncoding: String) -> Bool {
        message.unicodeScalars.allSatisfy(\.isASCII) || of(messageEncoding) != nil
    }

    private static let byName: [String: BarcodeMessageEncoding] = {
        let names: [(BarcodeMessageEncoding, [String])] = [
            (.utf8, ["utf-8", "utf8"]),
            (.iso88591, ["iso-8859-1", "iso8859-1", "iso_8859-1", "iso8859_1", "latin1", "l1", "cp819"]),
            (.usAscii, ["us-ascii", "ascii", "us_ascii", "iso646-us"]),
            (.utf16, ["utf-16", "utf16", "utf_16"]),
        ]
        return Dictionary(uniqueKeysWithValues: names.flatMap { entry in entry.1.map { ($0, entry.0) } })
    }()
}
