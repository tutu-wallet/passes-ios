import Foundation

/// A parsed PKPASS pass. All security-critical normalization (signature verification, hash
/// checks, resource-limit enforcement) has already happened by the time a `Pass` exists; the
/// surrounding `SignatureStatus` tells the caller what level of provenance the underlying
/// archive carried.
///
/// Field-level content (label/value strings, organization name, etc.) is sourced from the
/// default locale variant of the archive. Localized variants are retained verbatim in `locales`
/// so the renderer can re-bind on locale change without re-parsing.
public struct Pass: Sendable, Equatable {
    public let type: PassType
    public let serialNumber: String
    public let description: String
    public let organizationName: String
    public let expirationDate: PassInstant?
    public let voided: Bool
    public let colors: PassColors
    public let frontFields: PassFields
    public let backFields: [PassField]
    public let barcode: Barcode?
    public let images: [ImageRole: ImageBytes]
    public let locales: [PassLocale: LocalizedStrings]
    /// The `logoText` as the file states it; look it up with `lookupName`, which holds a translation to the limit.
    public let logoText: String?
    /// Set on a boarding pass only, where a missing or unknown value reads as `generic`.
    public let transitType: TransitType?
    /// The images under `<locale>.lproj/`; `pickImage` chooses among these and `images`.
    public let localizedImages: [PassLocale: [ImageRole: ImageBytes]]

    public init(
        type: PassType,
        serialNumber: String,
        description: String,
        organizationName: String,
        expirationDate: PassInstant? = nil,
        voided: Bool = false,
        colors: PassColors,
        frontFields: PassFields,
        backFields: [PassField],
        barcode: Barcode? = nil,
        images: [ImageRole: ImageBytes] = [:],
        locales: [PassLocale: LocalizedStrings] = [:],
        logoText: String? = nil,
        transitType: TransitType? = nil,
        localizedImages: [PassLocale: [ImageRole: ImageBytes]] = [:]
    ) {
        self.type = type
        self.serialNumber = serialNumber
        self.description = description
        self.organizationName = organizationName
        self.expirationDate = expirationDate
        self.voided = voided
        self.colors = colors
        self.frontFields = frontFields
        self.backFields = backFields
        self.barcode = barcode
        self.images = images
        self.locales = locales
        self.logoText = logoText
        self.transitType = transitType
        self.localizedImages = localizedImages
    }
}

/// What a boarding pass is for. `generic` also stands for a missing or unknown value.
public enum TransitType: Sendable, CaseIterable {
    case air
    case boat
    case bus
    case train
    case generic
}

/// Wrapper around the raw bytes of a single pass image. Exists so the surrounding `Pass`
/// gets a sane `Equatable`: `Data` already supports value equality in Swift, but wrapping
/// it preserves the Android contract (where the wrapper exists because `ByteArray` has
/// reference equality) and gives callers an opaque handle that signals "image bytes, do
/// not do arithmetic on this."
/// A document's list thumbnail is wrapped in one too, to be drawn the same way.
public struct ImageBytes: Sendable, Equatable {
    public let bytes: Data

    public init(bytes: Data) {
        self.bytes = bytes
    }
}

/// RGB color triplet sourced from the pass.json `foregroundColor` / `backgroundColor` /
/// `labelColor` fields. The parser normalizes both `rgb(R,G,B)` and `#RRGGBB` forms into a
/// single 24-bit packed integer before producing this value.
public struct ColorValue: Sendable, Equatable, Hashable {
    public let rgb: Int32

    public init(rgb: Int32) {
        self.rgb = rgb
    }
}

public struct PassColors: Sendable, Equatable {
    public let foreground: ColorValue?
    public let background: ColorValue?
    public let label: ColorValue?

    public init(
        foreground: ColorValue? = nil,
        background: ColorValue? = nil,
        label: ColorValue? = nil
    ) {
        self.foreground = foreground
        self.background = background
        self.label = label
    }
}

/// The four field rows that appear on the front of a pass. PKPASS does not require any
/// particular row to be populated; renderers must tolerate empty lists.
public struct PassFields: Sendable, Equatable {
    public let header: [PassField]
    public let primary: [PassField]
    public let secondary: [PassField]
    public let auxiliary: [PassField]

    public init(
        header: [PassField] = [],
        primary: [PassField] = [],
        secondary: [PassField] = [],
        auxiliary: [PassField] = []
    ) {
        self.header = header
        self.primary = primary
        self.secondary = secondary
        self.auxiliary = auxiliary
    }
}

/// One field as the file states it. A JSON number's `value` is its text as written: `12.50` stays `12.50`.
public struct PassField: Sendable, Equatable {
    public let key: String
    public let label: String?
    public let value: String
    public let textAlignment: TextAlignment
    public let valueStyle: FieldValueStyle

    public init(
        key: String,
        label: String? = nil,
        value: String,
        textAlignment: TextAlignment = .natural,
        valueStyle: FieldValueStyle = .none
    ) {
        self.key = key
        self.label = label
        self.value = value
        self.textAlignment = textAlignment
        self.valueStyle = valueStyle
    }
}

public enum TextAlignment: Sendable, CaseIterable {
    case left
    case center
    case right
    case natural
}

public struct Barcode: Sendable, Equatable {
    public let format: BarcodeFormat
    public let message: String
    public let messageEncoding: String
    public let altText: String?

    public init(
        format: BarcodeFormat,
        message: String,
        messageEncoding: String,
        altText: String? = nil
    ) {
        self.format = format
        self.message = message
        self.messageEncoding = messageEncoding
        self.altText = altText
    }
}

/// The PKPASS-pass barcode enum. Deliberately distinct from `ScannableFormat` — a verified
/// PKPASS barcode and a user-typed card barcode are different trust artifacts that happen to
/// share a rendering technology.
public enum BarcodeFormat: Sendable, CaseIterable {
    case qr
    case pdf417
    case aztec
    case code128
}

/// The six pictures a pass can carry. Each comes in up to three resolutions, one `ImageRole` apiece.
public enum ImageKind: Sendable, Hashable, CaseIterable {
    case logo
    case icon
    case strip
    case background
    case thumbnail
    case footer
}

/// The asset roles PKPASS recognises. `retina` and `superRetina` are the @2x / @3x variants;
/// the parser preserves whichever variants the archive provides without upscaling.
public enum ImageRole: Sendable, Hashable, CaseIterable {
    case logo
    case logoRetina
    case logoSuperRetina
    case icon
    case iconRetina
    case iconSuperRetina
    case strip
    case stripRetina
    case stripSuperRetina
    case background
    case backgroundRetina
    case backgroundSuperRetina
    case thumbnail
    case thumbnailRetina
    case thumbnailSuperRetina
    case footer
    case footerRetina
    case footerSuperRetina

    public var kind: ImageKind {
        switch self {
        case .logo, .logoRetina, .logoSuperRetina: return .logo
        case .icon, .iconRetina, .iconSuperRetina: return .icon
        case .strip, .stripRetina, .stripSuperRetina: return .strip
        case .background, .backgroundRetina, .backgroundSuperRetina: return .background
        case .thumbnail, .thumbnailRetina, .thumbnailSuperRetina: return .thumbnail
        case .footer, .footerRetina, .footerSuperRetina: return .footer
        }
    }

    /// 1, 2 (`Retina`, `@2x`) or 3 (`SuperRetina`, `@3x`).
    public var scale: Int {
        switch self {
        case .logo, .icon, .strip, .background, .thumbnail, .footer: return 1
        case .logoRetina, .iconRetina, .stripRetina, .backgroundRetina, .thumbnailRetina, .footerRetina: return 2
        case .logoSuperRetina, .iconSuperRetina, .stripSuperRetina, .backgroundSuperRetina, .thumbnailSuperRetina,
            .footerSuperRetina:
            return 3
        }
    }
}

/// Contents of a single `<locale>.lproj/pass.strings` file.
public struct LocalizedStrings: Sendable, Equatable {
    public let entries: [String: String]

    public init(entries: [String: String]) {
        self.entries = entries
    }

    /// Empty strings table. Used as the no-op fallback when a pass carries no locales.
    public static let empty = LocalizedStrings(entries: [:])

    /// The entry for `raw`, a label or value, else `raw` itself, as PKPASS substitutes.
    /// A `raw` with too long a run of combining marks is returned without a lookup.
    public func lookupOrSelf(_ raw: String) -> String {
        TextBounds.hasBoundedMarkRuns(raw) ? entries[raw] ?? raw : raw
    }

    /// Nullable overload of `lookupOrSelf`. Returns `nil` only when `raw` is `nil`; for
    /// present values, behaves exactly like the non-nullable form. Exists so callers
    /// holding an optional `PassField.label` do not have to lift the nil-check themselves.
    public func lookupOrSelf(_ raw: String?) -> String? {
        raw.map { lookupOrSelf($0) }
    }

    /// `lookupOrSelf` for text shown as a name, such as the organisation's. An entry over the default name
    /// limit, or holding a line break, is not used.
    public func lookupName(_ raw: String) -> String {
        let found = lookupOrSelf(raw)
        let fits = found.utf16.count <= ParserConfig.defaultMaxNameChars
        return fits && !found.unicodeScalars.contains(where: TextBounds.isLineBreak) ? found : raw
    }

    public func lookupName(_ raw: String?) -> String? {
        raw.map { lookupName($0) }
    }
}

/// BCP-47 language tag, e.g. `en-US`, `de`, `zh-Hant`. Parsing of the tag itself is left to
/// the consumer module that knows the platform's locale APIs; PassesCore is pure Swift and
/// does not depend on `Foundation.Locale` for KMP/Android-parity reasons.
public struct PassLocale: Sendable, Equatable, Hashable {
    public let tag: String

    public init(_ tag: String) {
        self.tag = tag
    }

    /// Tags match scalar for scalar, not by canonical equivalence, as on Android.
    public static func == (lhs: PassLocale, rhs: PassLocale) -> Bool {
        lhs.tag.utf8.elementsEqual(rhs.tag.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(Array(tag.utf8))
    }

    /// The `resolveLocalizedStrings` chain over `available`; nil when it is empty.
    static func pick(from available: some Collection<PassLocale>, preferred: PassLocale) -> PassLocale? {
        // Split on `-` first, then `_`, scalar by scalar.
        let language = String(
            String.UnicodeScalarView(preferred.tag.unicodeScalars.prefix { $0 != "-" }.prefix { $0 != "_" }))
        let chain = [preferred] + (language.isEmpty ? [] : [PassLocale(language)]) + [PassLocale("en")]
        return chain.first { available.contains($0) }
            ?? available.min { $0.tag.utf16.lexicographicallyPrecedes($1.tag.utf16) }
    }
}

extension Pass {
    /// The strings for `preferred`: the exact tag, its language (split at `-` or `_`), `en`, then the smallest
    /// tag, so the pick never rests on map order; `empty` when the pass has none.
    public func resolveLocalizedStrings(preferred: PassLocale) -> LocalizedStrings {
        PassLocale.pick(from: locales.keys, preferred: preferred).flatMap { locales[$0] } ?? .empty
    }
}

/// Epoch-millisecond timestamp. Avoids depending on `Foundation.Date` directly so the type
/// matches Android's `PassInstant` shape verbatim, keeping cross-platform diffs syntactic
/// rather than semantic.
public struct PassInstant: Sendable, Equatable, Hashable {
    /// Can be `Int64.min` or `Int64.max`, so never subtract it unchecked.
    public let epochMillis: Int64

    public init(epochMillis: Int64) {
        self.epochMillis = epochMillis
    }
}
