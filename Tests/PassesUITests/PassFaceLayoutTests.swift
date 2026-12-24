import CoreGraphics
import Foundation
import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// Where the face puts a field, a code and the signed name.
@Suite("Pass face placement")
@MainActor struct PassFacePlacementTests {
    private static let ink: UInt32 = 0x101010

    /// Where a field can stand; a header's has a row of its own at the accessibility sizes alone.
    enum Place: CaseIterable {
        case primary, secondary, header
    }

    private func valueBox(
        _ alignment: PassesCore.TextAlignment, at place: Place, direction: LayoutDirection = .leftToRight
    ) throws -> FaceShot.Box {
        let stated: [PassField] = [PassField(key: "k", value: "MMMM", textAlignment: alignment)]
        var content = FacePass()
        let size: DynamicTypeSize = place == .header ? .accessibility5 : .large
        // Under the logo's slot, the only other thing in the face's ink, however low the type size puts it.
        let top = try face(content, size: size, direction: direction).height - 18
        switch place {
        case .primary: content.primary = stated
        case .secondary: content.secondary = stated
        case .header: content.header = stated
        }
        return try #require(try face(content, size: size, direction: direction).box(of: Self.ink, under: top))
    }

    @Test(arguments: Place.allCases)
    func aFieldSitsWhereItStates(place: Place) throws {
        let natural = try valueBox(.natural, at: place)
        #expect(natural.left < 24, "\(natural)")
        let right = try valueBox(.right, at: place)
        #expect(right.right > 360, "\(right)")
        let centre = try valueBox(.center, at: place)
        #expect(abs(centre.left + centre.right - 389) <= 6, "\(centre)")
    }

    @Test(arguments: Place.allCases)
    func leftStaysLeftRightToLeft(place: Place) throws {
        let natural = try valueBox(.natural, at: place, direction: .rightToLeft)
        #expect(natural.right > 360, "\(natural)")
        let left = try valueBox(.left, at: place, direction: .rightToLeft)
        #expect(left.left < 24, "\(left)")
    }

    /// On a 390 point screen with a host's 16 point margins.
    @Test(arguments: [BarcodeFormat.pdf417, .code128])
    func aWideCodeTakesItsMinimumWidth(format: BarcodeFormat) throws {
        let barcode = Barcode(format: format, message: "NW-18-A12", messageEncoding: "iso-8859-1")
        let raster = try FaceShot(try #require(BarcodeRenderer.cgImage(barcode: barcode)))
        let bars = try #require(raster.box { $0 == FaceShot.Color(0x000000) })
        var content = FacePass(barcode: barcode)
        content.colors = PassColors(foreground: ColorValue(rgb: 0x203060), background: ColorValue(rgb: 0xC0D0F0))
        let shot = try face(content, width: 358)
        let drawn = try #require(shot.box { $0 == FaceShot.Color(0x000000) })
        let expected = 320 * Double(bars.width) / Double(raster.width)
        #expect(Double(drawn.width) > expected - 4, "\(drawn.width) of \(expected)")
    }

    @Test func atTheAccessibilitySizesNoHeaderFieldMovesTheSignedName() throws {
        var content = FacePass()
        content.logoText = "Air"
        // The badge ends where the foot begins on a face with no field.
        let badgeFoot = try face(content, badge: true, size: .accessibility5).height - 18
        content.secondary = [field("s")]
        let bare = try face(content, badge: true, size: .accessibility5)
        let long = String(repeating: "long words ", count: 6)
        content.header = (0..<3).map { _ in field(long, label: long) }
        let full = try face(content, badge: true, size: .accessibility5)
        let differing = (28..<badgeFoot).filter { !full.hasRow($0, of: bare) }
        #expect(differing.isEmpty, "\(differing.count) rows from \(differing.first ?? 0) of \(badgeFoot)")
        #expect(full.height > bare.height)
    }

    @Test func aBlankLabelOrAltTextIsNone() throws {
        let blank = " \u{3000}\t"
        var content = FacePass(
            header: [field("h", label: blank)], primary: [field("p", label: blank)],
            secondary: [field("s", label: blank)])
        content.barcode = Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: blank)
        var none = FacePass(
            header: [field("h", label: nil)], primary: [field("p", label: nil)], secondary: [field("s", label: nil)])
        none.barcode = Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1")
        #expect(try face(content) == face(none))
    }

    @Test func aRouteWithoutLabelsHasNoLabelRow() throws {
        let height = { (label: String?) in
            let route: [PassField] = [field("SFO", label: label), field("JFK", label: label)]
            return try face(FacePass(type: .boardingPass, primary: route)).height
        }
        let (named, unnamed) = (try height("City"), try height(nil))
        #expect(named > unnamed + 8)
        #expect(try height(" ") == unnamed)
    }

    @Test func aPassWithNoBackgroundColourShowsNothingOfThePage() throws {
        var content = FacePass()
        content.colors = PassColors()
        let front = PassFront(pass: content.pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard())
        let onRed = try pixels(front.background(Color.red))
        let onWhite = try pixels(front.background(Color.white))
        let differing = (28..<(onRed.height - 28)).filter { !onRed.hasRow($0, of: onWhite) }
        #expect(differing.isEmpty)
    }
}

/// What a pass cannot do to the badge, the code panel or a host's rows, and how much of its text is drawn.
@Suite("Pass face bounds")
@MainActor struct PassFaceBoundsTests {
    private static let badge: UInt32 = 0xFFE0E0

    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility5])
    func theBadgeDoesNotMoveWithTheHeader(size: DynamicTypeSize) throws {
        let long = String(repeating: "Long header words ", count: 8)
        let top = { (header: [PassField], logo: String) in
            var content = FacePass(header: header)
            content.logoText = logo
            return try #require(try face(content, badge: true, size: size).box(of: Self.badge)).top
        }
        let short = try top([field("B", label: "A")], "Air")
        let many: [PassField] = (0..<3).map { _ in field(long, label: long) }
        #expect(try top(many, long) == short)
    }

    @Test func atTheAccessibilitySizesTheBadgeStandsOverTheHeader() throws {
        let images: [ImageRole: ImageBytes] = [.logo: solidPng(RoleColor.logo, 100, 34)]
        let shot = try face(FacePass(images: images), badge: true, size: .accessibility5)
        let pill = try #require(shot.box(of: Self.badge))
        let logo = try #require(shot.box(of: RoleColor.logo))
        #expect(pill.bottom < logo.top)
    }

    @Test func aFaceDrawsNoMoreTextThanItsAllowance() throws {
        let value = String(repeating: "word ", count: 25)
        let height = { (count: Int) in
            let fields: [PassField] = (0..<count).map { _ in field(value) }
            return try face(FacePass(secondary: fields)).height
        }
        let some = try height(8)
        let past = try height(40)
        #expect(past > some)
        #expect(try height(80) == past)
    }

    @Test func theAllowanceCutsNeitherTheNameNorTheCode() throws {
        var content = FacePass()
        content.voided = true
        content.barcode = Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: "M 1")
        let bare = try face(content, badge: true)
        let value = String(repeating: "word ", count: 25)
        content.secondary = (0..<60).map { _ in field(value) }
        let full = try face(content, badge: true)
        // The label, header, name and badge as they were, and the panel as tall under the fields.
        let above = try #require(bare.box { $0 == FaceShot.Color(0xFFFFFF) }).top - 16
        #expect((28..<above).allSatisfy { full.hasRow($0, of: bare) })
        let panel = bare.height - above
        let shift = full.height - bare.height
        #expect((above..<(above + panel - 28)).allSatisfy { full.hasRow($0, of: bare, movedBy: shift) })
    }

    @Test func noColourGlyphStandsOnTheCodePanel() throws {
        var content = FacePass()
        content.barcode = Barcode(
            format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: "\u{2705} 12 \u{1F34E}")
        content.colors = PassColors(foreground: ColorValue(rgb: 0x101010), background: ColorValue(rgb: 0x808080))
        let shot = try face(content)
        #expect(shot.box { !$0.isGrey } == nil)
    }

    @Test(arguments: [(UInt32(0xFFE0E0), true), (0x203060, false)])
    func thePillIsOutlinedOnAGroundTooLikeIt(ground: UInt32, outlined: Bool) throws {
        var content = FacePass()
        content.colors = PassColors(
            foreground: ColorValue(rgb: 0x101010), background: ColorValue(rgb: Int32(ground)),
            label: ColorValue(rgb: Int32(ground)))
        // The name is in the ground's colour, so only the pill shows at its left edge.
        let shot = try face(content, badge: true)
        let text = FaceShot.Color(0x101010)
        let ring = (56..<shot.height).contains { y in (18...19).contains { shot[$0, y].isNear(text) } }
        #expect(ring == outlined)
    }

    @Test func marksOnABackFieldStayOffTheRowsAroundIt() throws {
        let marks = "a" + String(repeating: "\u{0E49}", count: 80)
        let white = FaceShot.Color(0xFFFFFF)
        let render = { (fields: [PassField]) in
            let back = PassBack(
                pass: FacePass(back: fields).pass, onUrlIntent: { _ in }, onPhoneIntent: { _ in },
                onEmailIntent: { _ in }, telemetry: NoopUiTelemetryGuard())
            return try pixels(back.padding(40).background(Color.white))
        }
        let shot = try render([field(marks, label: marks), field("plain")])
        #expect((0..<40).allSatisfy { y in (0..<shot.width).allSatisfy { shot[$0, y] == white } })
        #expect(shot.box { $0 != white } != nil, "nothing was drawn")
        // A field over the marked one: the padding, then its label and value.
        let under = try render([field("plain"), field(marks)])
        let without = try render([field("plain"), field("a")])
        let row = 0..<(40 + 20 + 32)
        #expect(without.box { $0 != white }.map { $0.top < row.upperBound } == true)
        #expect(row.allSatisfy { under.hasRow($0, of: without) }, "marks are drawn over the row above")
    }
}

/// The public initialisers of the face's surfaces, at their exact arity: a parameter added, even a defaulted
/// one, fails to compile.
@Suite("Pass face surface lock")
@MainActor struct PassFaceSurfaceLockTests {
    @Test func passFrontTakesNineParameters() {
        let locked:
            (
                Pass, SignatureStatus, any UiTelemetryGuard, PassLocale, String?, Int64, Bool, Bool, PassImageCache?
            ) -> PassFront =
                PassFront.init(
                    pass:signatureStatus:telemetry:locale:userLabel:nowEpochMillis:showSignatureBadge:
                    showExpiredOverlay:imageCache:)
        _ = locked
    }

    @Test func passBackTakesSevenParameters() {
        let locked:
            (
                Pass, @escaping (B3UrlIntent) -> Void, @escaping (PhoneIntent) -> Void,
                @escaping (EmailIntent) -> Void, any UiTelemetryGuard, PassLocale, Int64
            ) -> PassBack =
                PassBack.init(pass:onUrlIntent:onPhoneIntent:onEmailIntent:telemetry:locale:nowEpochMillis:)
        _ = locked
    }

    @Test func theThemeTakesTheSemanticsAndADisplayFace() {
        let locked: (PassesSemantics, DisplayFace?) -> _ = Color.clear.passesTheme(_:displayFace:)
        _ = locked
    }

    @Test func aDisplayFaceIsAFontNameItsSpacingAndAPredicate() {
        let locked: (String, Double, @escaping @Sendable (Unicode.Scalar) -> Bool) -> DisplayFace =
            DisplayFace.init(fontName:letterSpacing:draws:)
        _ = locked
    }

    @Test func theExpiredStyleTakesThePillTheScrimAndTheWash() {
        let locked: (ArgbColor, ArgbColor, Int, ArgbColor, ArgbColor) -> ExpiredBadgeStyle =
            ExpiredBadgeStyle.init(pillBackground:pillForeground:scrimAlpha:washGround:washInk:)
        _ = locked
    }

    @Test func theOverlayTakesAStateAndALocale() {
        let locked: (ExpiredOverlayState, PassLocale) -> ExpiredOverlay = ExpiredOverlay.init(state:locale:)
        _ = locked
    }
}
