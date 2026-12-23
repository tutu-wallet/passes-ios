import Foundation

/// Outcome of running `decodePassJson` over the entries map produced by `extractSafely`.
/// Internal only; the parser-glue layer lifts a `failed` into the right `ParseResult` arm. The
/// `Ok.pass` is built with `images = [:]` and `locales = [:]` - those come from other archive
/// entries and are wired in by the glue layer.
internal enum PassJsonDecodeResult: Equatable {
    case ok(Pass)
    case failed(PassJsonFailure)
}

/// Why `decodePassJson` rejected a `pass.json` payload. Arms are finer-grained than the public
/// `MalformedReason` / `UnsupportedReason` surface so the glue layer routes each independently.
internal enum PassJsonFailure: Equatable {
    case missing
    case invalidJson
    case invalidShape
    case jsonDepthExceeded
    case jsonStringTooLong
    /// A JSON key, the key count, or a string the decoded `Pass` would keep is over its cap.
    case textTooLong(limit: ResourceLimit)
    case unknownFormatVersion(version: Int)
    case unknownPassStyle(raw: String)
}

/// `pass.json` as the part of `Pass` it owns: strict decode, limits over the UTF-8 form, then the
/// parse of that same form. Keys with no `Pass` field are parsed and dropped.
internal func decodePassJson(
    _ entries: [(name: String, bytes: [UInt8])],
    config: ParserConfig
) -> PassJsonDecodeResult {
    let byName = Dictionary(entries.map { ($0.name, $0.bytes) }, uniquingKeysWith: { first, _ in first })
    guard let bytes = byName[passJsonFileName] else {
        return .failed(.missing)
    }
    guard let text = decodeText(bytes), let utf8 = jsonUtf8(text) else {
        return .failed(.invalidJson)
    }
    if let limitFailure = enforceJsonLimits(utf8, config: config) {
        return .failed(limitFailure)
    }
    let decoded = parseAndMap(utf8)
    guard case .ok(let pass) = decoded else { return decoded }
    if let limit = passTextLimit(pass, config: config) { return .failed(.textTooLong(limit: limit)) }
    return .ok(pass.shorteningRuns())
}

/// The first text cap that a string from `pass.json` kept in `pass` breaks, names before values.
private func passTextLimit(_ pass: Pass, config: ParserConfig) -> ResourceLimit? {
    let front = pass.frontFields
    let fields = [front.header, front.primary, front.secondary, front.auxiliary, pass.backFields].joined()
    if fields.count > config.maxFields { return .fieldCount }
    let identifying = [pass.serialNumber, pass.organizationName] + fields.map(\.key)
    let names =
        [pass.serialNumber, pass.description, pass.organizationName, pass.barcode?.altText].compactMap { $0 }
        + fields.map(\.key) + fields.compactMap(\.label)
    if names.contains(where: { $0.utf16.count > config.maxNameChars }) { return .nameLength }
    if !identifying.allSatisfy(TextBounds.hasBoundedRuns) { return .nameLength }
    let values = fields.map(\.value) + [pass.barcode?.message].compactMap { $0 }
    return values.contains(where: { $0.utf16.count > config.maxValueChars }) ? .valueLength : nil
}

private func parseAndMap(_ utf8: [UInt8]) -> PassJsonDecodeResult {
    guard let root = try? JSONSerialization.jsonObject(with: Data(utf8)) as? [String: Any] else {
        return .failed(.invalidJson)
    }
    if let versionFailure = checkVersion(root) {
        return .failed(versionFailure)
    }
    return resolveAndAssemble(root, utf8: utf8)
}

private func checkVersion(_ root: [String: Any]) -> PassJsonFailure? {
    let version = (root[fieldFormatVersion] as? NSNumber).flatMap { intExact($0) }
    return version == pkpassFormatVersion ? nil : .unknownFormatVersion(version: version ?? 0)
}

private func resolveAndAssemble(_ root: [String: Any], utf8: [UInt8]) -> PassJsonDecodeResult {
    switch resolveStyle(root, utf8: utf8) {
    case .multiple:
        return .failed(.invalidShape)
    case .unknown(let raw):
        return .failed(.unknownPassStyle(raw: raw))
    case .found(let type, let node):
        if let pass = assemblePass(root, type: type, node: node) {
            return .ok(pass)
        }
        return .failed(.invalidShape)
    }
}

private func assemblePass(_ root: [String: Any], type: PassType, node: [String: Any]) -> Pass? {
    let expiration = parseExpiration(root[fieldExpirationDate])
    guard let requireds = readRequiredFields(root), expiration != .malformed else { return nil }
    let instant: PassInstant?
    if case .ok(let value) = expiration { instant = value } else { instant = nil }
    return Pass(
        type: type,
        serialNumber: requireds.serial,
        description: requireds.description,
        organizationName: requireds.organization,
        expirationDate: instant,
        voided: (root[fieldVoided] as? NSNumber)?.boolValue ?? false,
        colors: PassColors(
            foreground: parseColor(stringField(root, fieldForegroundColor)),
            background: parseColor(stringField(root, fieldBackgroundColor)),
            label: parseColor(stringField(root, fieldLabelColor))
        ),
        frontFields: PassFields(
            header: parseFieldList(node[fieldHeaderFields]),
            primary: parseFieldList(node[fieldPrimaryFields]),
            secondary: parseFieldList(node[fieldSecondaryFields]),
            auxiliary: parseFieldList(node[fieldAuxiliaryFields])
        ),
        backFields: parseFieldList(node[fieldBackFields]),
        barcode: parseBarcode(root),
        images: [:],
        locales: [:]
    )
}

private struct RequiredFields {
    let serial: String
    let description: String
    let organization: String
}

private func readRequiredFields(_ root: [String: Any]) -> RequiredFields? {
    guard let serial = stringField(root, fieldSerialNumber),
        let description = stringField(root, fieldDescription),
        let organization = stringField(root, fieldOrganizationName)
    else { return nil }
    return RequiredFields(serial: serial, description: description, organization: organization)
}

private enum StyleResolution {
    case found(type: PassType, node: [String: Any])
    case unknown(raw: String)
    case multiple
}

/// Resolves the declared style with its sub-object, or a reason it could not. In the no-style
/// branch the first object-valued top-level key not on the known-style or known-non-style
/// allowlist is the unknown-style hint, in source-key order for stable reporting.
private func resolveStyle(_ root: [String: Any], utf8: [UInt8]) -> StyleResolution {
    let present = styleKeysInOrder.compactMap { entry in
        (root[entry.key] as? [String: Any]).map { (descriptor: entry, node: $0) }
    }
    if present.count == 1 {
        return .found(type: present[0].descriptor.value, node: present[0].node)
    }
    if present.count > 1 {
        return .multiple
    }
    for key in topLevelJsonKeys(utf8) {
        let isStyleCandidate =
            root[key] is [String: Any]
            && styleKeyToType[key] == nil
            && !knownNonStyleObjectKeys.contains(key)
        if isStyleCandidate { return .unknown(raw: key) }
    }
    return .unknown(raw: "")
}

private enum ExpirationParse: Equatable {
    case absent
    case malformed
    case ok(PassInstant)
}

/// Three-state expiration parse: distinguishes "absent" from "present-but-malformed" so
/// `assemblePass` can fail an unparseable `expirationDate` as `invalidShape` rather than silently
/// dropping a security-relevant validity window.
private func parseExpiration(_ probe: Any?) -> ExpirationParse {
    guard let probe, !(probe is NSNull) else { return .absent }
    guard let text = probe as? String else { return .malformed }
    if let millis = parseIso8601Millis(text) {
        return .ok(PassInstant(epochMillis: millis))
    }
    return .malformed
}

/// Parses an ISO-8601 timestamp to epoch millis. Mirrors Android's `OffsetDateTime.parse`: tries
/// with and without fractional seconds. Returns `nil` on any unparseable input.
private func parseIso8601Millis(_ text: String) -> Int64? {
    // Formatters are constructed per call rather than cached: ISO8601DateFormatter is not
    // Sendable, and parse is documented to run off-main on any thread.
    let withFractional = ISO8601DateFormatter()
    withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    for formatter in [withFractional, plain] {
        if let date = formatter.date(from: text) {
            return Int64((date.timeIntervalSince1970 * 1000).rounded())
        }
    }
    return nil
}

/// Accepts both `rgb(R,G,B)` and `#RRGGBB`. Returns `nil` for `nil` input or any unrecognized
/// form so callers default to "no color set" without try/catch.
private func parseColor(_ text: String?) -> ColorValue? {
    guard let trimmed = text?.trimmingCharacters(in: .whitespaces) else { return nil }
    if let rgb = matchRgb(trimmed) { return rgb }
    return matchHex(trimmed)
}

private func matchRgb(_ text: String) -> ColorValue? {
    guard let match = rgbRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
        match.range.length == text.utf16.count
    else { return nil }
    func component(_ i: Int) -> Int? {
        guard let range = Range(match.range(at: i), in: text) else { return nil }
        return Int(text[range]).flatMap { (0...maxColorComponent).contains($0) ? $0 : nil }
    }
    guard let r = component(1), let g = component(2), let b = component(3) else { return nil }
    return ColorValue(rgb: Int32((r << redShift) | (g << greenShift) | b))
}

private func matchHex(_ text: String) -> ColorValue? {
    guard let match = hexRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
        match.range.length == text.utf16.count,
        let range = Range(match.range(at: 1), in: text),
        let value = Int(text[range], radix: hexRadix)
    else { return nil }
    return ColorValue(rgb: Int32(value))
}

private func parseFieldList(_ node: Any?) -> [PassField] {
    guard let array = node as? [Any] else { return [] }
    return array.compactMap { element -> PassField? in
        guard let obj = element as? [String: Any],
            let key = stringField(obj, fieldKey),
            let value = primitiveString(obj[fieldValue])
        else { return nil }
        let alignment = stringField(obj, fieldTextAlignment)
            .flatMap { TextBounds.lookup(textAlignmentMap, $0) }
        return PassField(
            key: key, label: stringField(obj, fieldLabel), value: value, textAlignment: alignment ?? .natural)
    }
}

/// The first of `barcodes`, then `barcode`, that a code can be drawn for, else the first kept, so
/// its alt text stays.
private func parseBarcode(_ root: [String: Any]) -> Barcode? {
    let nodes = (root[fieldBarcodes] as? [Any] ?? []) + [root[fieldBarcode]].compactMap { $0 }
    let kept = nodes.lazy.compactMap { ($0 as? [String: Any]).flatMap(parseBarcodeNode) }
    return kept.first { PassBarcodeBytes.bytes(for: $0) != nil } ?? kept.first
}

private func parseBarcodeNode(_ node: [String: Any]) -> Barcode? {
    guard let format = stringField(node, fieldFormat).flatMap({ TextBounds.lookup(barcodeFormatMap, $0) }),
        let message = stringField(node, fieldMessage),
        let encoding = stringField(node, fieldMessageEncoding),
        encoding.utf16.count <= ParserConfig.defaultMaxNameChars,
        BarcodeMessageEncoding.allows(message, declaredAs: encoding)
    else { return nil }
    return Barcode(
        format: format, message: message, messageEncoding: encoding, altText: stringField(node, fieldAltText))
}

/// String-valued field, `nil` if absent or non-string. JSONSerialization decodes a JSON bool as
/// an NSNumber, so `as? String` correctly rejects it.
private func stringField(_ obj: [String: Any], _ name: String) -> String? {
    obj[name] as? String
}

/// A field `value` may be a string or a number in real passes; mirror Android's `JsonPrimitive
/// .content`, which stringifies either. A bool / object / array / null yields `nil`.
private func primitiveString(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    if let n = value as? NSNumber {
        // Reject booleans (NSNumber bridges them); only true numbers stringify.
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        return n.stringValue
    }
    return nil
}

private func intExact(_ number: NSNumber) -> Int? {
    if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
    let d = number.doubleValue
    return d == d.rounded() ? number.intValue : nil
}

private let styleKeyToType: [String: PassType] = [
    "boardingPass": .boardingPass,
    "eventTicket": .eventTicket,
    "coupon": .coupon,
    "storeCard": .storeCard,
    "generic": .generic,
]

private let styleKeysInOrder: [(key: String, value: PassType)] = [
    ("boardingPass", .boardingPass),
    ("eventTicket", .eventTicket),
    ("coupon", .coupon),
    ("storeCard", .storeCard),
    ("generic", .generic),
]

private let knownNonStyleObjectKeys: Set<String> = [
    "nfc", "personalization", "personalizationToken", "userInfo", "semantics", "barcode",
]

private let barcodeFormatMap: [String: BarcodeFormat] = [
    "PKBarcodeFormatQR": .qr,
    "PKBarcodeFormatPDF417": .pdf417,
    "PKBarcodeFormatAztec": .aztec,
    "PKBarcodeFormatCode128": .code128,
]

private let textAlignmentMap: [String: TextAlignment] = [
    "PKTextAlignmentLeft": .left,
    "PKTextAlignmentCenter": .center,
    "PKTextAlignmentRight": .right,
    "PKTextAlignmentNatural": .natural,
]

// swiftlint:disable:next force_try
private let rgbRegex = try! NSRegularExpression(pattern: #"rgb\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)"#)
// swiftlint:disable:next force_try
private let hexRegex = try! NSRegularExpression(pattern: "#([0-9a-fA-F]{6})")

private let pkpassFormatVersion = 1
private let maxColorComponent = 255
private let redShift = 16
private let greenShift = 8
private let hexRadix = 16

private let fieldFormatVersion = "formatVersion"
private let fieldSerialNumber = "serialNumber"
private let fieldDescription = "description"
private let fieldOrganizationName = "organizationName"
private let fieldExpirationDate = "expirationDate"
private let fieldVoided = "voided"
private let fieldForegroundColor = "foregroundColor"
private let fieldBackgroundColor = "backgroundColor"
private let fieldLabelColor = "labelColor"
private let fieldHeaderFields = "headerFields"
private let fieldPrimaryFields = "primaryFields"
private let fieldSecondaryFields = "secondaryFields"
private let fieldAuxiliaryFields = "auxiliaryFields"
private let fieldBackFields = "backFields"
private let fieldKey = "key"
private let fieldValue = "value"
private let fieldLabel = "label"
private let fieldTextAlignment = "textAlignment"
private let fieldBarcode = "barcode"
private let fieldBarcodes = "barcodes"
private let fieldFormat = "format"
private let fieldMessage = "message"
private let fieldMessageEncoding = "messageEncoding"
private let fieldAltText = "altText"
