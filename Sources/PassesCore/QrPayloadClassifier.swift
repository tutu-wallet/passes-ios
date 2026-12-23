import Foundation

/// Names what a phone would do with a payload, by its URI scheme in any letter case; every string
/// maps to some arm. Leading characters that draw nothing are skipped to find the scheme and kept
/// in `raw`; one inside it is not found. Mirror of Android's `QrPayloadClassifier`.
public enum QrPayloadClassifier {

    // All scanning is by unicode scalar.
    private typealias Scalars = Substring.UnicodeScalarView

    public static func classify(_ payload: String) -> QrPayloadKind {
        var native = payload
        native.makeContiguousUTF8()
        let text = native[...].unicodeScalars.drop(while: drawsNothing)
        guard let colon = schemeEnd(text) else { return .plainText }
        let scheme = string(text[..<colon]).lowercased()
        let afterScheme = text[text.index(after: colon)...]

        switch scheme.utf8.count <= longestKnownScheme ? scheme : "" {
        case "http", "https":
            return .url(scheme: scheme, host: UriHost.of(link: text), raw: payload)
        case "tel":
            return .phone(number: string(afterScheme))
        case "sms", "smsto":
            return .sms(number: beforeQuery(afterScheme))
        case "mailto":
            return .mailto(address: beforeQuery(afterScheme))
        case "geo":
            return .geo(coords: string(afterScheme))
        case "wifi":
            return classifyWifi(Array(afterScheme))
        case "bitcoin":
            return .bitcoin(address: beforeQuery(afterScheme))
        case "ethereum":
            return .ethereum(address: beforeQuery(afterScheme))
        case "magnet":
            return .magnet
        case "market":
            let slashes = afterScheme.starts(with: "//".unicodeScalars)
            return .market(productId: string(afterScheme.dropFirst(slashes ? 2 : 0)))
        case "intent":
            return .intent(raw: payload)
        default:
            return .unknownScheme(scheme: scheme, raw: payload)
        }
    }

    /// Whether `scalar` leaves no ink: a control, format or separator character, or one that is
    /// blank by design.
    package static func drawsNothing(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return invisibleRanges.contains { $0.contains(scalar.value) }
        }
    }

    // Unicode's Default_Ignorable_Code_Point outside those types, and characters blank by design.
    private static let invisibleRanges: [ClosedRange<UInt32>] = [
        0x034F...0x034F,
        0x115F...0x1160,
        0x17B4...0x17B5,
        0x180B...0x180F,
        0x2065...0x2065,
        0x2800...0x2800,
        0x3164...0x3164,
        0xFE00...0xFE0F,
        0xFFA0...0xFFA0,
        0xFFF0...0xFFF8,
        0xFFFC...0xFFFC,
        0x13441...0x13442,
        0x16FE4...0x16FE4,
        0x1D159...0x1D159,
        0xE0000...0xE0FFF,
    ]

    private static let longestKnownScheme = "ethereum".utf8.count

    /// The index of the `:` that ends an RFC 3986 scheme at the start of `text`, else nil.
    private static func schemeEnd(_ text: Scalars) -> Scalars.Index? {
        guard let first = text.first, isAsciiLetter(first) else { return nil }
        for index in text.indices {
            let scalar = text[index]
            if scalar == ":" { return index }
            let allowed =
                isAsciiLetter(scalar) || ("0"..."9").contains(scalar) || scalar == "+" || scalar == "-"
                || scalar == "."
            if !allowed { return nil }
        }
        return nil
    }

    private static func isAsciiLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func beforeQuery(_ value: Scalars) -> String {
        string(value.prefix { $0 != "?" })
    }

    // WIFI:T:<auth>;S:<ssid>;P:<password>;H:<hidden>;; with `\` escaping `;`, `,`, `:`, `\` and `"`.
    // Scanners disagree on which of several `S:` is the name, so one is read only where it is alone.
    private static func classifyWifi(_ body: [Unicode.Scalar]) -> QrPayloadKind {
        var keys: [Int] = []
        for index in body.indices.dropLast() where body[index + 1] == ":" && isSsidKey(body[index]) {
            keys.append(index)
            if keys.count > 1 { break }
        }
        guard keys.count == 1, let key = keys.first, isFieldStart(body, key) else {
            return .wifi(ssid: nil)
        }
        let ssid = readUntilUnescapedSemicolon(body, from: key + 2)
        // A name that ends in a `\` its generator did not escape runs on into the password.
        return .wifi(ssid: holdsPasswordKey(ssid) ? nil : string(ssid))
    }

    // U+017F folds to `S` under Android's case-insensitive match.
    private static func isSsidKey(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "S" || scalar == "s" || scalar == "\u{017F}"
    }

    // An escaped `;` ends no field: in `P:my\;S:secret` the `S:` is part of the password.
    private static func isFieldStart(_ body: [Unicode.Scalar], _ index: Int) -> Bool {
        if index == 0 { return true }
        let escapes = body[..<(index - 1)].reversed().prefix { $0 == "\\" }.count
        return body[index - 1] == ";" && escapes % 2 == 0
    }

    private static func readUntilUnescapedSemicolon(
        _ body: [Unicode.Scalar], from start: Int
    ) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        var index = start
        while index < body.count {
            let scalar = body[index]
            if scalar == "\\" && index + 1 < body.count {
                out.append(body[index + 1])
                index += 2
                continue
            }
            if scalar == ";" { break }
            out.append(scalar)
            index += 1
        }
        return out
    }

    /// Android's `;[^a-z]*P:`, ignoring case, in one pass.
    private static func holdsPasswordKey(_ ssid: [Unicode.Scalar]) -> Bool {
        var afterSemicolon = false
        for (index, scalar) in ssid.enumerated() {
            if afterSemicolon, scalar == "P" || scalar == "p", index + 1 < ssid.count, ssid[index + 1] == ":" {
                return true
            }
            // The last four are the non-ASCII scalars that case-fold into a-z.
            let isLetter =
                isAsciiLetter(scalar) || ["\u{0130}", "\u{0131}", "\u{017F}", "\u{212A}"].contains(scalar)
            if scalar == ";" {
                afterSemicolon = true
            } else if isLetter {
                afterSemicolon = false
            }
        }
        return false
    }
}
