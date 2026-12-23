import Foundation
import PassesCore

/// One language's words for what a code does. What a sentence quotes follows it, so none ends in a
/// full stop.
struct CodeWords: Equatable {
    let url: String
    let phone: String
    let sms: String
    let mailto: String
    let geo: String
    let wifiNamed: String
    let wifiUnnamed: String
    let bitcoin: String
    let ethereum: String
    let magnet: String
    let market: String
    let intent: String
    let unknownScheme: String
    let qr: String
    let aztec: String
    let pdf417: String
    let code128: String
    let code39: String
    let ean13: String
    let upcA: String

    // `plainText` never gets here: a code with no known action is named by its format.
    func action(of kind: QrPayloadKind) -> String {
        switch kind {
        case .url: return url
        case .phone: return phone
        case .sms: return sms
        case .mailto: return mailto
        case .geo: return geo
        case .wifi(let ssid): return isNamed(ssid) ? wifiNamed : wifiUnnamed
        case .bitcoin: return bitcoin
        case .ethereum: return ethereum
        case .magnet: return magnet
        case .market: return market
        case .intent: return intent
        case .unknownScheme, .plainText: return unknownScheme
        }
    }

    func name(of format: ScannableFormat) -> String {
        switch format {
        case .qr: return qr
        case .aztec: return aztec
        case .pdf417: return pdf417
        case .code128: return code128
        case .code39: return code39
        case .ean13: return ean13
        case .upcA: return upcA
        }
    }
}

/// Every locale's fallback.
let englishCodeWords = CodeWords(
    url: "It opens",
    phone: "It calls",
    sms: "It texts",
    mailto: "It emails",
    geo: "It opens a map at",
    wifiNamed: "It joins the Wi-Fi network",
    wifiUnnamed: "It joins a Wi-Fi network with no clear name",
    bitcoin: "It starts a Bitcoin payment to",
    ethereum: "It starts an Ethereum payment to",
    magnet: "It starts a torrent download",
    market: "It opens the Play Store at",
    intent: "It starts an action in an app:",
    unknownScheme: "What it does is not recognized:",
    qr: "QR code",
    aztec: "Aztec code",
    pdf417: "PDF417",
    code128: "Code 128",
    code39: "Code 39",
    ean13: "EAN-13",
    upcA: "UPC-A"
)

// Compiled in, not a string resource, so no host resource can replace a word.
let codeWordsByLanguage: [String: CodeWords] = ["en": englishCodeWords]

func codeWords(
    for locale: PassLocale, in table: [String: CodeWords] = codeWordsByLanguage
) -> CodeWords {
    table[locale.language] ?? englishCodeWords
}

/// What `kind`'s sentence quotes, hidden characters written out, or nil where the sentence stands
/// alone.
func quotedPart(of kind: QrPayloadKind, payload: String) -> String? {
    guard let part = part(of: kind, payload: payload) else { return nil }
    // A sentence that waits for a name never gets a blank one.
    return FieldLinkScanner.spellOutHazards(isBlankToTheEye(part) ? payload : part, hidden: isHidden)
}

/// What tells the reader where the code leads, whole; the whole payload where more of it than that
/// may decide.
private func part(of kind: QrPayloadKind, payload: String) -> String? {
    switch kind {
    case .url(_, let host, _): return host.map(hostAsQuoted) ?? payload
    case .phone(let number): return number
    case .sms(let number): return unlessRedirected(number, payload, harmless: ["body"])
    case .mailto(let address):
        return unlessRedirected(address, payload, harmless: ["subject", "body"])
    case .geo(let coords): return coords
    case .wifi(let ssid): return isNamed(ssid) ? ssid : nil
    case .bitcoin(let address):
        return unlessRedirected(address, payload, harmless: ["amount", "label", "message"])
    case .ethereum(let address):
        // A path calls a contract, and names the one paid in its query.
        if address.utf8.contains(UInt8(ascii: "/")) { return payload }
        return unlessRedirected(address, payload, harmless: ["value", "gas", "gaslimit", "gasprice"])
    case .magnet, .plainText: return nil
    case .market(let productId): return productId
    case .intent(let raw): return raw
    case .unknownScheme(_, let raw): return shortened(raw)
    }
}

// A host the classifier returns is ASCII.
private func hostAsQuoted(_ host: String) -> String {
    let lower = host.lowercased()
    return lower.utf8.last == UInt8(ascii: ".") ? String(lower.dropLast()) : lower
}

private func isNamed(_ ssid: String?) -> Bool {
    ssid.map { !isBlankToTheEye($0) } ?? false
}

/// `part`, or `payload` when its query holds a key past `harmless`: a second recipient, or another
/// way to pay.
private func unlessRedirected(_ part: String, _ payload: String, harmless: Set<String>) -> String {
    let query = payload.utf8.drop { $0 != UInt8(ascii: "?") }.dropFirst()
    let longest = harmless.map(\.utf8.count).max() ?? 0
    let known = query.split(separator: UInt8(ascii: "&")).allSatisfy { pair in
        // Capped before it is compared: a key past `longest` bytes is none of these.
        let key = pair.prefix { $0 != UInt8(ascii: "=") }.prefix(longest + 1)
        if key.count > longest { return false }
        // A key that is cut inside a scalar does not decode, and is none of these.
        return key.isEmpty || harmless.contains(String(bytes: key, encoding: .utf8)?.lowercased() ?? "")
    }
    // Some apps decode a query before they split it, so an escaped `&` can start a key too.
    return known && !query.contains("%26".utf8) ? part : payload
}

/// Whole words up to `quoteLength` UTF-16 units and an ellipsis, so no number, address or link
/// without a space is shortened.
private func shortened(_ raw: String) -> String {
    let bySpaces = raw.unicodeScalars.drop { $0 == " " }
    let trailing = bySpaces.reversed().prefix { $0 == " " }.count
    var view = String.UnicodeScalarView()
    view.append(contentsOf: bySpaces.dropLast(trailing))
    let text = String(view)
    let units = text.utf16
    if units.count <= quoteLength || text.utf8.contains("://".utf8) { return text }
    let space = UInt16(UInt8(ascii: " "))
    let head = Array(units.prefix(quoteLength + 1))
    guard var end = head.lastIndex(of: space) ?? units.enumerated().first(where: { $0.element == space })?.offset
    else { return text }
    let kept = Array(units.prefix(end))
    while end > 0, kept[end - 1] == space { end -= 1 }
    return String(decoding: kept[..<end], as: UTF16.self) + "\u{2026}"
}

func isBlankToTheEye(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy(QrPayloadClassifier.drawsNothing)
}

/// Whether a character draws nothing, but for the space and what gives an emoji its colours.
func isHidden(_ scalar: Unicode.Scalar) -> Bool {
    QrPayloadClassifier.drawsNothing(scalar) && scalar != " " && !(0xFE00...0xFE0F).contains(scalar.value)
}

private let quoteLength = 48
