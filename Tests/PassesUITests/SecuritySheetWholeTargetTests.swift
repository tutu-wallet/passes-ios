import CoreGraphics
import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

/// The three confirmation sheets draw their target whole, with the buttons on screen.
@MainActor
@Suite("Security sheets draw the whole target")
struct SecuritySheetWholeTargetTests {

    /// A phone's width, and half of it for the same text at twice the size.
    private static let widths: [CGFloat] = [390, 195]
    private static let phoneHeight: CGFloat = 844

    private static let source = SourceField(fieldKey: "k", fieldLabel: "Website", organizationName: "Shop")

    // 2,000 characters; the last one differs.
    private static func link(endingIn end: String) -> String {
        let head = "https://"
        let filler = String(repeating: "&s=0a1b2c3d", count: 200)
        return head + filler.prefix(2000 - head.count - end.count - 1) + "@" + end
    }

    private enum Target {
        case link, phone, email
    }

    private static func sheet(_ target: Target, _ last: String, _ style: B3EmphasisStyle) -> AnyView {
        let telemetry = NoopUiTelemetryGuard()
        switch target {
        case .link:
            return AnyView(
                B3UrlConfirmSheet(
                    intent: B3UrlIntent(url: link(endingIn: "a_b.exampl\(last)"), sourceField: source),
                    passType: .generic, telemetry: telemetry, onConfirm: {}, onDismiss: {}, emphasisStyle: style))
        case .phone:
            return AnyView(
                PhoneConfirmSheet(
                    intent: PhoneIntent(
                        phoneNumber: String(repeating: "1234 ", count: 399) + "123\(last)", sourceField: source),
                    passType: .generic, telemetry: telemetry, onConfirm: {}, onDismiss: {}, emphasisStyle: style))
        case .email:
            return AnyView(
                EmailConfirmSheet(
                    intent: EmailIntent(
                        emailAddress: String(repeating: "a.", count: 990) + "@a.exampl\(last)", sourceField: source),
                    passType: .generic, telemetry: telemetry, onConfirm: {}, onDismiss: {}, emphasisStyle: style))
        }
    }

    private static func pixels(_ view: some View, width: CGFloat, height: CGFloat?) throws -> Pixels {
        let renderer = ImageRenderer(
            content: view.frame(width: width, height: height).environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        return try #require(Pixels(image))
    }

    @Test func theFixtureIsTwoThousandCharacters() {
        #expect(Self.link(endingIn: "a_b.example").count == 2000)
        #expect(Self.link(endingIn: "a_b.example").hasSuffix("@a_b.example"))
    }

    // Targets that differ in the last character alone paint differently only if the end is drawn.
    @Test func theEndOfTheTargetIsDrawn() throws {
        for target in [Target.link, .phone, .email] {
            for style in B3EmphasisStyle.allCases {
                // The headline of a phone or email sheet repeats part of the target's end.
                if style == .domainHero, target != .link { continue }
                for width in Self.widths {
                    let one = try Self.pixels(Self.sheet(target, "1", style), width: width, height: nil)
                    let two = try Self.pixels(Self.sheet(target, "7", style), width: width, height: nil)
                    #expect(one.height == two.height)
                    #expect(!one.matches(two), "\(target) \(style) at \(width): the end is not drawn")
                }
            }
        }
    }

    // In a phone's height the words scroll and the confirm button, painted #202020, stays in view.
    @Test func theButtonsStayOnScreen() throws {
        var overflowed = 0
        for target in [Target.link, .phone, .email] {
            for style in B3EmphasisStyle.allCases {
                for width in Self.widths {
                    let tall = try Self.pixels(Self.sheet(target, "1", style), width: width, height: nil)
                    let framed = try Self.pixels(
                        Self.sheet(target, "1", style), width: width, height: Self.phoneHeight)
                    #expect(framed.height == Int(Self.phoneHeight))
                    if CGFloat(tall.height) <= Self.phoneHeight { continue }
                    overflowed += 1
                    let foot = framed.pixels(
                        inside: CGRect(x: 0, y: Self.phoneHeight - 90, width: width, height: 90))
                    #expect(
                        foot.filter { $0.red == 0x20 && $0.green == 0x20 && $0.blue == 0x20 }.count > 200,
                        "\(target) \(style) at \(width): no confirm button")
                }
            }
        }
        // All six sheets overflow at twice the size, so none passes for being short.
        #expect(overflowed >= 6)
    }

    @Test(arguments: B3EmphasisStyle.allCases)
    func theTargetStandsAboveThePassesOwnText(style: B3EmphasisStyle) throws {
        func top(_ url: String, from name: String) throws -> [[UInt8]] {
            let source = SourceField(fieldKey: "k", fieldLabel: nil, organizationName: name)
            let sheet = B3UrlConfirmSheet(
                intent: B3UrlIntent(url: url, sourceField: source), passType: .generic,
                telemetry: NoopUiTelemetryGuard(), onConfirm: {}, onDismiss: {}, emphasisStyle: style)
            return try Self.pixels(sheet, width: 390, height: nil)
                // Down to the end of a one-line target in either style.
                .pixels(inside: CGRect(x: 0, y: 0, width: 390, height: 94))
                .map { [$0.red, $0.green, $0.blue] }
        }
        let short = try top("https://a.example/1", from: "Shop")
        #expect(try top("https://a.example/1", from: "Shop" + String(repeating: "\n", count: 60)) == short)
        #expect(try top("https://a.example/7", from: "Shop") != short)
    }

    @Test func aLinkWithNoHostHasASentenceForItsHeadline() {
        let unread = B3UrlIntent(url: "https://a_b.example/x", sourceField: Self.source)
        #expect(linkSite(unread) == nil)
        let read = B3UrlIntent(url: "https://www.a.example/x", sourceField: Self.source)
        #expect(linkSite(read) == "a.example")
    }
}
