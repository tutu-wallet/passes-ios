import Foundation
import PassesCore

/// JSON codec for `passes.pass_json` and `pass_locales.strings_json`. The pass blob holds every `Pass` field
/// but `images`, `localizedImages` and `locales`, which have tables of their own.
enum PassBlob {
    static func encode(_ pass: Pass) throws -> Data {
        try JSONEncoder().encode(DTO(pass))
    }

    /// Decodes the blob into a `Pass` with no images or locales; the caller adds them from their tables.
    static func decode(_ data: Data) throws -> Pass {
        try JSONDecoder().decode(DTO.self, from: data).toPass()
    }

    static func encodeStrings(_ strings: LocalizedStrings) throws -> Data {
        try JSONEncoder().encode(strings.entries)
    }

    /// Nil for a table with more entries than the cap; see `StoredTextBounds.strings`.
    static func decodeStrings(_ data: Data) throws -> LocalizedStrings? {
        try StoredTextBounds.strings(fromJSON: data).map(LocalizedStrings.init(entries:))
    }

    /// What a pass's text takes on disk: pass JSON, strings tables and the locale tag of each locale or image row.
    static func encodedTextBytes(_ pass: Pass) throws -> Int {
        let imageTags = pass.localizedImages.reduce(0) { $0 + $1.key.tag.utf8.count * $1.value.count }
        return try pass.locales.reduce(try encode(pass).count + imageTags) {
            try $0 + $1.key.tag.utf8.count + encodeStrings($1.value).count
        }
    }

    // MARK: - DTO

    private struct DTO: Codable {
        var type: String
        var serialNumber: String
        var description: String
        var organizationName: String
        var expirationEpochMs: Int64?
        var voided: Bool
        var foreground: Int32?
        var background: Int32?
        var label: Int32?
        var header: [FieldDTO]
        var primary: [FieldDTO]
        var secondary: [FieldDTO]
        var auxiliary: [FieldDTO]
        var backFields: [FieldDTO]
        var barcode: BarcodeDTO?
        // Optional: a row stored before the kernel read these holds neither.
        var logoText: String?
        var transitType: String?

        init(_ pass: Pass) {
            type = pass.type.dbValue
            serialNumber = pass.serialNumber
            description = pass.description
            organizationName = pass.organizationName
            expirationEpochMs = pass.expirationDate?.epochMillis
            voided = pass.voided
            foreground = pass.colors.foreground?.rgb
            background = pass.colors.background?.rgb
            label = pass.colors.label?.rgb
            header = pass.frontFields.header.map(FieldDTO.init)
            primary = pass.frontFields.primary.map(FieldDTO.init)
            secondary = pass.frontFields.secondary.map(FieldDTO.init)
            auxiliary = pass.frontFields.auxiliary.map(FieldDTO.init)
            backFields = pass.backFields.map(FieldDTO.init)
            barcode = pass.barcode.map(BarcodeDTO.init)
            logoText = pass.logoText
            transitType = pass.type == .boardingPass ? pass.transitType?.dbValue : nil
        }

        /// Nil for a value outside 24 bits, which the parser never gives.
        private func color(_ rgb: Int32?) -> ColorValue? {
            rgb.flatMap { (0...0xFF_FFFF).contains($0) ? ColorValue(rgb: $0) : nil }
        }

        func toPass() -> Pass {
            var room = ParserConfig.defaultMaxFields
            func kept(_ fields: [FieldDTO]) -> [PassField] {
                let taken = fields.prefix(room).map(\.toField)
                room -= taken.count
                return taken
            }
            let passType = PassType(dbValue: type) ?? .generic
            // As the parser gives it: none off a boarding pass, generic on one with no known value stored.
            let transit = transitType.flatMap(TransitType.init(dbValue:)) ?? .generic
            return Pass(
                type: passType,
                serialNumber: StoredTextBounds.name(serialNumber),
                description: StoredTextBounds.name(description),
                organizationName: StoredTextBounds.name(organizationName),
                expirationDate: expirationEpochMs.map(PassInstant.init(epochMillis:)),
                voided: voided,
                colors: PassColors(
                    foreground: color(foreground),
                    background: color(background),
                    label: color(label)
                ),
                frontFields: PassFields(
                    header: kept(header),
                    primary: kept(primary),
                    secondary: kept(secondary),
                    auxiliary: kept(auxiliary)
                ),
                backFields: kept(backFields),
                barcode: barcode?.toBarcode,
                logoText: logoText.map(StoredTextBounds.label),
                transitType: passType == .boardingPass ? transit : nil
            ).boundingCurrencyCodes()
        }
    }

    private struct FieldDTO: Codable {
        var key: String
        var label: String?
        var value: String
        var textAlignment: String
        var valueStyle: StyleDTO?

        init(_ field: PassField) {
            key = field.key
            label = field.label
            value = field.value
            textAlignment = field.textAlignment.dbValue
            valueStyle = field.valueStyle == .none ? nil : StyleDTO(field.valueStyle)
        }

        var toField: PassField {
            PassField(
                key: StoredTextBounds.name(key),
                label: label.map(StoredTextBounds.label),
                value: StoredTextBounds.value(value),
                textAlignment: TextAlignment(dbValue: textAlignment) ?? .natural,
                valueStyle: valueStyle?.toStyle ?? .none
            )
        }
    }

    /// A name this version does not know reads as absent.
    private struct StyleDTO: Codable {
        var dateStyle: String?
        var timeStyle: String?
        var isRelative: Bool?
        var ignoresTimeZone: Bool?
        var numberStyle: String?
        var currencyCode: String?

        init(_ style: FieldValueStyle) {
            dateStyle = style.dateStyle == .none ? nil : style.dateStyle.dbValue
            timeStyle = style.timeStyle == .none ? nil : style.timeStyle.dbValue
            isRelative = style.isRelative ? true : nil
            ignoresTimeZone = style.ignoresTimeZone ? true : nil
            numberStyle = style.numberStyle?.dbValue
            currencyCode = style.currencyCode
        }

        var toStyle: FieldValueStyle {
            FieldValueStyle(
                dateStyle: dateStyle.flatMap(DateStyle.init(dbValue:)) ?? .none,
                timeStyle: timeStyle.flatMap(DateStyle.init(dbValue:)) ?? .none,
                isRelative: isRelative ?? false,
                ignoresTimeZone: ignoresTimeZone ?? false,
                numberStyle: numberStyle.flatMap(NumberStyle.init(dbValue:)),
                currencyCode: FieldValueStyle.currencyCode(from: currencyCode)
            )
        }
    }

    private struct BarcodeDTO: Codable {
        var format: String
        var message: String
        var messageEncoding: String
        var altText: String?

        init(_ barcode: Barcode) {
            format = barcode.format.dbValue
            message = barcode.message
            messageEncoding = barcode.messageEncoding
            altText = barcode.altText
        }

        var toBarcode: Barcode {
            Barcode(
                format: BarcodeFormat(dbValue: format) ?? .qr,
                message: StoredTextBounds.message(message),
                messageEncoding: StoredTextBounds.name(messageEncoding),
                altText: altText.map(StoredTextBounds.label)
            )
        }
    }
}

// MARK: - Stable string encodings for the enums that hit indexed columns / the blob.

extension PassType {
    /// Stored in the indexed `passes.type` column and the blob. Explicit switch (not
    /// `String(describing:)`) so a future case rename is a compile error, not silent
    /// on-disk drift.
    var dbValue: String {
        switch self {
        case .boardingPass: return "boardingPass"
        case .eventTicket: return "eventTicket"
        case .coupon: return "coupon"
        case .storeCard: return "storeCard"
        case .generic: return "generic"
        }
    }

    init?(dbValue: String) {
        switch dbValue {
        case "boardingPass": self = .boardingPass
        case "eventTicket": self = .eventTicket
        case "coupon": self = .coupon
        case "storeCard": self = .storeCard
        case "generic": self = .generic
        default: return nil
        }
    }
}

extension SignatureStatusKind {
    /// Stored in the `passes.signature_status_kind` column.
    var dbValue: String {
        switch self {
        case .unsigned: return "unsigned"
        case .selfSigned: return "selfSigned"
        case .appleVerified: return "appleVerified"
        case .certChainIncomplete: return "certChainIncomplete"
        }
    }

    init?(dbValue: String) {
        switch dbValue {
        case "unsigned": self = .unsigned
        case "selfSigned": self = .selfSigned
        case "appleVerified": self = .appleVerified
        case "certChainIncomplete": self = .certChainIncomplete
        default: return nil
        }
    }
}

extension SignatureStatus {
    /// Rebuilds a `SignatureStatus` from the stored kind. The kind enum has no associated
    /// values, so this is total.
    init(kind: SignatureStatusKind) {
        switch kind {
        case .unsigned: self = .unsigned
        case .selfSigned: self = .selfSigned
        case .appleVerified: self = .appleVerified
        case .certChainIncomplete: self = .certChainIncomplete
        }
    }
}

extension TextAlignment {
    var dbValue: String {
        switch self {
        case .left: return "left"
        case .center: return "center"
        case .right: return "right"
        case .natural: return "natural"
        }
    }

    init?(dbValue: String) {
        switch dbValue {
        case "left": self = .left
        case "center": self = .center
        case "right": self = .right
        case "natural": self = .natural
        default: return nil
        }
    }
}

extension BarcodeFormat {
    var dbValue: String {
        switch self {
        case .qr: return "qr"
        case .pdf417: return "pdf417"
        case .aztec: return "aztec"
        case .code128: return "code128"
        }
    }

    init?(dbValue: String) {
        switch dbValue {
        case "qr": self = .qr
        case "pdf417": self = .pdf417
        case "aztec": self = .aztec
        case "code128": self = .code128
        default: return nil
        }
    }
}

extension TransitType {
    var dbValue: String {
        switch self {
        case .air: return "air"
        case .boat: return "boat"
        case .bus: return "bus"
        case .train: return "train"
        case .generic: return "generic"
        }
    }

    init?(dbValue: String) {
        guard let match = TransitType.allCases.first(where: { $0.dbValue == dbValue }) else { return nil }
        self = match
    }
}

extension DateStyle {
    var dbValue: String {
        switch self {
        case .none: return "none"
        case .short: return "short"
        case .medium: return "medium"
        case .long: return "long"
        case .full: return "full"
        }
    }

    init?(dbValue: String) {
        guard let match = DateStyle.allCases.first(where: { $0.dbValue == dbValue }) else { return nil }
        self = match
    }
}

extension NumberStyle {
    var dbValue: String {
        switch self {
        case .decimal: return "decimal"
        case .percent: return "percent"
        case .scientific: return "scientific"
        case .spellOut: return "spellOut"
        }
    }

    init?(dbValue: String) {
        guard let match = NumberStyle.allCases.first(where: { $0.dbValue == dbValue }) else { return nil }
        self = match
    }
}
