import PassesCore
import PassesUICore
import SwiftUI

/// The front of a pass, by `Pass.type`, in its issuer's colours or, expired or voided, the host's wash. Give it a
/// bounded width, in a vertical scroll, and the current time and zone (`passes-ui-10`, `SECURITY.md`).
public struct PassFront: View {
    let pass: Pass
    let signatureStatus: SignatureStatus
    let telemetry: any UiTelemetryGuard
    let locale: PassLocale
    let userLabel: String?
    let nowEpochMillis: Int64
    let showSignatureBadge: Bool
    let showExpiredOverlay: Bool
    let imageCache: PassImageCache?

    @Environment(\.passesSemantics) private var semantics
    @Environment(\.passesDisplayFace) private var displayFace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.timeZone) private var timeZone

    public init(
        pass: Pass,
        signatureStatus: SignatureStatus,
        telemetry: any UiTelemetryGuard,
        locale: PassLocale = PassLocale("en"),
        userLabel: String? = nil,
        nowEpochMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        showSignatureBadge: Bool = true,
        showExpiredOverlay: Bool = true,
        imageCache: PassImageCache? = nil
    ) {
        self.pass = pass
        self.signatureStatus = signatureStatus
        self.telemetry = telemetry
        self.locale = locale
        self.userLabel = userLabel
        self.nowEpochMillis = nowEpochMillis
        self.showSignatureBadge = showSignatureBadge
        self.showExpiredOverlay = showExpiredOverlay
        self.imageCache = imageCache
    }

    public var body: some View {
        let band = signatureStatus.band
        let expired = expiredLabelWords
        let face = context(washed: expired != nil)
        let shape = RoundedRectangle(cornerRadius: FaceMetrics.radius)
        // Laid out at its own height, so a smaller one from the host cuts it and squeezes no part of it.
        CutBelow {
            VStack(alignment: .leading, spacing: 0) {
                rows(face, band: band, expired: expired)
                if let barcode = pass.barcode {
                    FaceCodePanel(barcode: barcode)
                        .padding(.horizontal, FaceMetrics.padding)
                        .padding(.top, FaceMetrics.codeGap)
                        .padding(.bottom, FaceMetrics.padding)
                } else {
                    Color.clear.frame(height: FaceMetrics.padding)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background { FaceBackground(face: face) }
        // Nothing the face draws, and no tap on it, leaves its shape.
        .clipShape(shape)
        .contentShape(shape)
        .onAppear {
            telemetry.onPassRendered(type: pass.type, signatureBand: band)
        }
    }

    private func rows(_ face: FaceContext, band: SignatureBand, expired: ExpiredWords?) -> some View {
        VStack(alignment: .leading, spacing: FaceMetrics.rowGap) {
            if let expired {
                ExpiredLabel(words: expired, ink: face.colors.ink)
            }
            if !face.largeType {
                FaceHeader(face: face)
            }
            nameLine(face)
            if showSignatureBadge {
                let onImage = !face.colors.washed && face.image(.background) != nil
                SignatureTrustBadge(band: band, ground: face.colors.ground, onImage: onImage)
            }
            // At the accessibility sizes the issuer's header comes after, so that it moves neither of the two.
            if face.largeType {
                FaceHeader(face: face)
                HeaderFieldRows(face: face)
            }
            FacePrimary(face: face)
            FieldRows(fields: face.texts.secondary, face: face)
            FieldRows(fields: face.texts.auxiliary, face: face)
            if face.texts.leftOut {
                // The kernel's mark, in the face's ink, that not every field is drawn.
                Text(verbatim: TextBounds.ellipsis)
                    .font(.subheadline)
                    .foregroundStyle(face.colors.ink)
            }
            FaceFooter(face: face)
        }
        .padding(.horizontal, FaceMetrics.padding)
        .padding(.top, FaceMetrics.topPadding)
    }

    private var expiredLabelWords: ExpiredWords? {
        guard showExpiredOverlay else { return nil }
        let state = ExpiredOverlayState.from(pass: pass, nowEpochMillis: nowEpochMillis)
        return expiredWords(state, locale: locale, timeZone: timeZone)
    }

    private func context(washed: Bool) -> FaceContext {
        let strings = pass.resolveLocalizedStrings(preferred: locale)
        let values = FieldValueContext(locale: locale, timeZone: timeZone, nowEpochMillis: nowEpochMillis)
        let texts = FaceTexts(pass: pass, logoText: logoText(strings), strings: strings, values: values)
        return FaceContext(
            pass: pass, colors: washed ? FaceColors(wash: semantics?.expiredBadge) : passColors, locale: locale,
            strings: strings, texts: texts, cache: imageCache, telemetry: telemetry, displayFace: displayFace,
            scale: displayScale, typeSize: typeSize)
    }

    /// The pass file's colours (ADR 0003 D4), with a stand-in for each it does not state.
    private var passColors: FaceColors {
        let ground = pass.colors.background.swiftUIColorOrDefault(.faceSurface)
        let ink = pass.colors.foreground.swiftUIColorOrDefault(.primary)
        let label = pass.colors.label.swiftUIColorOrDefault(ink.opacity(0.7))
        return FaceColors(ground: ground, ink: ink, label: label)
    }

    /// The `logoText` after `pass.strings`, or nil when it is blank or only repeats the signed name that the
    /// name line leads with (`passes-ui-6`).
    private func logoText(_ strings: LocalizedStrings) -> String? {
        guard let text = strings.lookupName(pass.logoText) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let identity = resolvePassDisplayIdentity(
            organizationName: pass.organizationName, userLabel: userLabel, localizedStrings: strings)
        let name = strings.lookupName(pass.organizationName).trimmingCharacters(in: .whitespacesAndNewlines)
        let repeats = identity.eyebrow == nil && trimmed.caseInsensitiveCompare(name) == .orderedSame
        return repeats ? nil : text
    }

    // The signed name has a line of its own, through the block every surface draws it with.
    @ViewBuilder private func nameLine(_ face: FaceContext) -> some View {
        let identity = resolvePassDisplayIdentity(
            organizationName: pass.organizationName, userLabel: userLabel, localizedStrings: face.strings)
        let drawn = [identity.primary, identity.eyebrow].compactMap { $0 }.joined(separator: "\n")
        Group {
            if let ink = face.colors.washInk, mayDrawInColour(identity.primary + (identity.eyebrow ?? "")) {
                InOneInk(ink: ink, spoken: drawn) {
                    identityBlock(primary: .black, eyebrow: .black)
                }
            } else if face.colors.washed {
                identityBlock(primary: face.colors.ink, eyebrow: face.colors.ink)
            } else {
                identityBlock(primary: face.colors.label, eyebrow: nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func identityBlock(primary: Color, eyebrow: Color?) -> some View {
        PassIdentityBlock(
            pass: pass, userLabel: userLabel, locale: locale, primaryColor: primary, eyebrowColor: eyebrow
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The ground, and on an event ticket with no strip its background over it. A washed face decodes none.
private struct FaceBackground: View {
    let face: FaceContext

    var body: some View {
        ZStack {
            face.colors.ground
            if !face.colors.washed, let bytes = face.image(.background) {
                LoadedPassImage(
                    bytes: bytes, bounds: FaceSlot.backgroundBounds, cache: face.cache, telemetry: face.telemetry
                ) { image in
                    FacePicture(image: image, fill: true)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A boarding pass's footer image, fitted in a strip under the fields. No other style decodes one.
private struct FaceFooter: View {
    let face: FaceContext

    var body: some View {
        if let bytes = face.image(.footer) {
            let bounds = FaceSlot.bounds(FaceSlot.footer.width, FaceSlot.footer.height, scale: face.scale)
            LoadedPassImage(bytes: bytes, bounds: bounds, cache: face.cache, telemetry: face.telemetry) { image in
                FacePicture(image: image, washed: face.colors.washed)
                    .frame(height: FaceSlot.footer.height)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private func isSquare(_ format: ScannableFormat) -> Bool {
    if case .fitSquare = format.renderPolicy { return true }
    return false
}

/// The code on a literally white panel at `BarcodeView`'s minimum size, its `altText` under it.
private struct FaceCodePanel: View {
    let barcode: Barcode

    var body: some View {
        let format = barcode.format.symbology
        let image = BarcodeRenderer.cgImage(barcode: barcode)
        let text = barcode.altText.flatMap { $0.isBlank ? nil : FrontText.cut($0, to: FrontText.altTextUnits) }
        CodePanel(
            codeSize: ScannableCodePanel.slotSize(format: format, image: image), text: text,
            codeDescription: ScannableCodePanel.codeDescription(format: format, encoded: image != nil),
            // A wide code takes the panel's whole width; its quiet zone is in the raster.
            sideInset: isSquare(format) ? nil : 0,
            textInOneInk: true
        ) {
            if let image {
                PolicyRaster(image: image, format: format)
            }
        }
    }
}

private struct SignatureTrustBadge: View {
    let band: SignatureBand
    /// What the pill stands on; `onImage` where an image lies over it, whose colour is not known.
    let ground: Color
    let onImage: Bool
    @Environment(\.passesSemantics) private var semantics
    @Environment(\.self) private var environment

    var body: some View {
        let badge = semantics?.signatureBadge
        let (bg, fg, copy): (Color, Color, String) = {
            switch band {
            case .untrusted:
                return (
                    (badge?.unsignedBackground ?? ArgbColor(argb: 0xFFFFE0E0)).swiftUIColor,
                    (badge?.unsignedForeground ?? ArgbColor(argb: 0xFF101010)).swiftUIColor,
                    "Unsigned"
                )
            case .selfSigned:
                return (
                    (badge?.selfSignedBackground ?? ArgbColor(argb: 0xFFFFF0E0)).swiftUIColor,
                    (badge?.selfSignedForeground ?? ArgbColor(argb: 0xFF101010)).swiftUIColor,
                    "Self-signed"
                )
            case .appleVerified:
                return (
                    (badge?.appleVerifiedBackground ?? ArgbColor(argb: 0xFFE0FFE0)).swiftUIColor,
                    (badge?.appleVerifiedForeground ?? ArgbColor(argb: 0xFF101010)).swiftUIColor,
                    "Verified"
                )
            case .incomplete:
                return (
                    (badge?.certChainIncompleteBackground ?? ArgbColor(argb: 0xFFFFFFE0)).swiftUIColor,
                    (badge?.certChainIncompleteForeground ?? ArgbColor(argb: 0xFF101010)).swiftUIColor,
                    "Signature unknown"
                )
            }
        }()
        Text(copy)
            .font(.caption2)
            .foregroundColor(fg)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Capsule().fill(bg))
            // A file can paint the face in the pill's colour: the outline then keeps its shape.
            .overlay {
                if onImage || tooLike(bg, ground) {
                    Capsule().strokeBorder(fg, lineWidth: 1)
                }
            }
    }
}

extension SignatureTrustBadge {
    private func tooLike(_ pill: Color, _ ground: Color) -> Bool {
        let argb = { (color: Color) -> ArgbColor in
            let resolved = color.resolve(in: environment)
            let byte = { (channel: Float) in UInt32(min(max(channel, 0), 1) * 255 + 0.5) }
            let rgb: UInt32 = byte(resolved.red) << 16 | byte(resolved.green) << 8 | byte(resolved.blue)
            return ArgbColor(argb: 0xFF00_0000 | rgb)
        }
        return wcagContrast(argb(pill), argb(ground)) < 1.5
    }
}

extension Color {
    /// The system's opaque surface, so that nothing of the host shows through a pass that states no ground.
    static var faceSurface: Color {
        #if canImport(UIKit)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

extension Optional where Wrapped == ColorValue {
    func swiftUIColorOrDefault(_ fallback: Color) -> Color {
        guard let v = self else { return fallback }
        let packed = UInt32(bitPattern: v.rgb) & 0xFFFFFF
        let r = Double((packed >> 16) & 0xFF) / 255.0
        let g = Double((packed >> 8) & 0xFF) / 255.0
        let b = Double(packed & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}
