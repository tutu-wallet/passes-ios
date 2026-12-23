import PassesCore
import PassesUICore
import SwiftUI

/// Create-time URI-scheme confirmation gate for an actionable-format `ScannableCard`
/// (QR / PDF417 / Aztec, see `canCarryActionablePayload()`). Inverts
/// the button prominence relative to `B3UrlConfirmSheet`: Cancel is the focused
/// filled action, Confirm is the lower-emphasis text button. A payload
/// classified as auto-acting cannot land in the wallet without an explicit
/// confirm tap.
///
/// `init(payload:format:...)` takes the code's own text and draws the sentence and quoted part that
/// `codeActionWords` returns for it, flagged or not, over both buttons. Telemetry reports only a
/// flagged code. The deprecated initializer has only the kind and draws nothing for `plainText`.
public struct BarcodeCreateConfirmSheet: View {
    let payloadKind: QrPayloadKind
    let code: (payload: String, format: ScannableFormat)?
    let telemetry: any UiTelemetryGuard
    let onConfirm: () -> Void
    let onCancel: () -> Void

    public init(
        payload: String,
        format: ScannableFormat,
        telemetry: any UiTelemetryGuard,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.payloadKind = QrPayloadClassifier.classify(payload)
        self.code = (payload, format)
        self.telemetry = telemetry
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    @available(*, deprecated, message: "Does not meet C4: it cannot show the whole code. Use init(payload:format:...).")
    public init(
        payloadKind: QrPayloadKind,
        telemetry: any UiTelemetryGuard,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.payloadKind = payloadKind
        self.code = nil
        self.telemetry = telemetry
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    /// The family telemetry reports, or nil for a code that is not flagged.
    var gateKind: BarcodeCreateKind? {
        if let code, !payloadKind.requiresCreateConfirmation(format: code.format) { return nil }
        return Self.barcodeCreateKind(of: payloadKind)
    }

    public var body: some View {
        if code == nil, case .plainText = payloadKind {
            EmptyView()
        } else {
            content
        }
    }

    @Environment(\.passesSemantics) private var semantics
    @Environment(\.locale) private var locale

    @ViewBuilder
    private var content: some View {
        let emphasis = semantics?.securitySheet
        let kind = gateKind
        let column = VStack(alignment: .leading, spacing: 12) {
            BarcodeCreateBody(
                payloadKind: payloadKind,
                words: BarcodeCreateBody.words(
                    for: payloadKind, code: code, locale: PassLocale(locale.identifier)),
                emphasis: emphasis)
            HStack(spacing: 12) {
                Spacer()
                Button(Self.confirmText) {
                    if let kind { telemetry.onBarcodeCreateGateConfirmed(kind: kind) }
                    onConfirm()
                }
                .foregroundColor((emphasis?.cancelForeground ?? ArgbColor(argb: 0xFF202020)).swiftUIColor)
                Button(Self.cancelText) {
                    if let kind { telemetry.onBarcodeCreateGateDismissed(kind: kind) }
                    onCancel()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill((emphasis?.confirmContainer ?? ArgbColor(argb: 0xFF202020)).swiftUIColor)
                )
                .foregroundColor((emphasis?.confirmForeground ?? ArgbColor(argb: 0xFFFFFFFF)).swiftUIColor)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Where the words do not fit they scroll, with the buttons after them; none is cut.
        ViewThatFits(in: .vertical) {
            column
            ScrollView { column }
        }
        .background((emphasis?.sheetBackground ?? ArgbColor(argb: 0xFFFFFFFF)).swiftUIColor)
        .onAppear {
            if let kind { telemetry.onBarcodeCreateGateShown(kind: kind) }
        }
    }

    private static let confirmText = "Confirm"
    private static let cancelText = "Cancel"

    /// Maps a `QrPayloadKind` to its coarse `BarcodeCreateKind` family for
    /// telemetry. `plainText` returns `nil` (callers short-circuit before this).
    public nonisolated static func barcodeCreateKind(of payloadKind: QrPayloadKind) -> BarcodeCreateKind? {
        switch payloadKind {
        case .plainText: return nil
        case .url: return .url
        case .phone: return .phone
        case .sms: return .sms
        case .mailto: return .mailto
        case .geo: return .geo
        case .wifi: return .wifi
        case .bitcoin: return .bitcoin
        case .ethereum: return .ethereum
        case .magnet: return .magnet
        case .market: return .market
        case .intent: return .intent
        case .unknownScheme: return .unknownScheme
        }
    }
}

struct BarcodeCreateBody: View {
    let payloadKind: QrPayloadKind
    let words: (sentence: String, quoted: String?)
    let emphasis: SecuritySheetStyle?

    var body: some View {
        let isCryptoAddress: Bool = {
            switch payloadKind {
            case .bitcoin, .ethereum: return true
            default: return false
            }
        }()
        Text("Confirm this code")
            .font(.title2)
            .foregroundColor((emphasis?.bodyForeground ?? ArgbColor(argb: 0xFF202020)).swiftUIColor)
        Text(words.sentence)
            .font(.body)
            .foregroundColor((emphasis?.bodyForeground ?? ArgbColor(argb: 0xFF202020)).swiftUIColor)
            .fixedSize(horizontal: false, vertical: true)
        if let quoted = words.quoted {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: quoted)
                    .font(isCryptoAddress ? .body.monospaced() : .body)
                    .foregroundColor((emphasis?.emphasisForeground ?? ArgbColor(argb: 0xFF000000)).swiftUIColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill((emphasis?.emphasisBackground ?? ArgbColor(argb: 0xFFEFEFEF)).swiftUIColor)
            )
            // Marks stacked on a letter are drawn past its line.
            .clipped()
        }
    }

    /// Per-arm dispatcher for the warning sentence shown above the verbatim
    /// payload. Every `QrPayloadKind` arm is enumerated so adding a new arm in
    /// `passes-core` surfaces as a missing-case compile error.
    nonisolated static func message(for kind: QrPayloadKind) -> String {
        switch kind {
        case .plainText: return ""
        case .url: return "When scanned, this code will open a website:"
        case .phone: return "When scanned, this code will dial:"
        case .sms: return "When scanned, this code will start a text message to:"
        case .mailto: return "When scanned, this code will start an email to:"
        case .geo: return "When scanned, this code will open a map location:"
        case .wifi(let ssid):
            return ssid.map(isBlankToTheEye) == false
                ? "When scanned, this code will offer to join a wifi network:"
                : "When scanned, this code will offer to join a wifi network with no clear name."
        case .bitcoin: return "When scanned, this code will request a Bitcoin payment to:"
        case .ethereum: return "When scanned, this code will request an Ethereum payment to:"
        case .magnet: return "When scanned, this code will open a torrent magnet link."
        case .market: return "When scanned, this code will open the Play Store:"
        case .intent: return "When scanned, this code will launch an Android app intent:"
        case .unknownScheme: return "When scanned, this code uses an unrecognized scheme:"
        }
    }

    /// The sentence and the panel's text. With `code` they are the kernel's words for it.
    nonisolated static func words(
        for kind: QrPayloadKind, code: (payload: String, format: ScannableFormat)?, locale: PassLocale
    ) -> (sentence: String, quoted: String?) {
        guard let code else { return (message(for: kind), shown(for: kind)) }
        let words = codeActionWords(code.payload, format: code.format, locale: locale)
        return (words.sentence, words.quoted)
    }

    /// What the panel draws from the kind alone. A code read from a picture has met no validator, so
    /// hidden characters are written out, and the isolate keeps the rest from reordering the sheet.
    nonisolated static func shown(for kind: QrPayloadKind) -> String? {
        guard let target = verbatim(for: kind) else { return nil }
        if isBlankToTheEye(target) { return partNotShown }
        return isolated(FieldLinkScanner.spellOutHazards(target, hidden: isHidden))
    }

    nonisolated static let partNotShown = "Part of this code is not shown."

    /// Per-arm dispatcher for the part of the payload the panel draws.
    nonisolated static func verbatim(for kind: QrPayloadKind) -> String? {
        switch kind {
        case .plainText: return nil
        case .url(_, let host, let raw): return host ?? raw
        case .phone(let number): return number
        case .sms(let number): return number
        case .mailto(let address): return address
        case .geo(let coords): return coords
        case .wifi(let ssid): return ssid
        case .bitcoin(let address): return address
        case .ethereum(let address): return address
        case .magnet: return nil
        case .market(let productId): return productId
        case .intent(let raw): return raw
        case .unknownScheme(_, let raw): return raw
        }
    }
}

extension QrPayloadKind {
    /// Whether `BarcodeCreateConfirmSheet` should be invoked for this payload in
    /// `format`: false for `plainText` and for formats that cannot carry an actionable
    /// payload (rationale on `canCarryActionablePayload()`). A host calls this,
    /// never carries a copy.
    public func requiresCreateConfirmation(format: ScannableFormat) -> Bool {
        guard format.canCarryActionablePayload() else { return false }
        if case .plainText = self { return false }
        return true
    }
}
