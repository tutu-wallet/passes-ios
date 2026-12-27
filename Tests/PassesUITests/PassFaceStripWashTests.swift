import CoreGraphics
import Foundation
import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// The first primary field over the strip of an expired or voided pass.
@Suite("Pass face washed strip")
@MainActor struct PassFaceStripWashTests {
    nonisolated enum Strip: CaseIterable {
        case dark, light, white, clear, mixed

        var image: ImageBytes {
            let colours: [[UInt8]]
            switch self {
            case .dark: colours = [[0, 0, 0, 255], [0x50, 0x50, 0x50, 255]]
            case .light: colours = [[0xC8, 0xC8, 0xC8, 255], [0xF0, 0xF0, 0xF0, 255]]
            case .white: colours = [[255, 255, 255, 255]]
            case .clear: colours = [[0, 0, 0, 0]]
            case .mixed: colours = [[255, 255, 0, 255], [0, 0, 255, 255], [255, 255, 255, 128], [0, 0, 0, 0]]
            }
            let rgba = (0..<(375 * 144)).flatMap { colours[($0 % 375) / 25 % colours.count] }
            return ImageBytes(bytes: rgbaPng(375, 144, rgba))
        }
    }

    private static func pass(
        _ strip: ImageBytes, value: String = "The Nutcracker", label: String? = "Show", voided: Bool = false,
        type: PassType = .storeCard
    ) -> FacePass {
        var content = FacePass(type: type, primary: [field(value, label: label)], images: [.strip: strip])
        content.voided = voided
        content.expires = voided ? nil : 1_700_000_000_000
        return content
    }

    /// The strip's rows: what is not the ground down the card's left side, clear of the rounded corners and the foot.
    private func slot(_ shot: FaceShot, ground: UInt32 = WashColor.ground) throws -> ClosedRange<Int> {
        let bare = FaceShot.Color(ground)
        let rows = (30..<(shot.height - 18)).filter { shot[1, $0] != bare }
        let (top, bottom) = (try #require(rows.first), try #require(rows.last))
        return top...bottom
    }

    /// Without the outermost columns, where the card's rounded edge blends into what is past it.
    private func count(_ shot: FaceShot, _ rows: ClosedRange<Int>, where matches: (FaceShot.Color) -> Bool) -> Int {
        rows.reduce(0) { total, y in total + (1..<(shot.width - 1)).count { matches(shot[$0, y]) } }
    }

    private func readsOnWhite(_ color: FaceShot.Color) -> Bool {
        let argb = 0xFF00_0000 | UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
        return wcagContrast(ArgbColor(argb: argb), ArgbColor(argb: 0xFFFF_FFFF)) >= 4.5
    }

    private func isWhite(_ color: FaceShot.Color) -> Bool { color == FaceShot.Color(0xFFFFFF) }

    private func isInk(_ color: FaceShot.Color) -> Bool { color == FaceShot.Color(WashColor.ink) }

    @Test(arguments: Strip.allCases, [false, true])
    func theTitleIsWhiteAndReadableOverAnyStrip(strip: Strip, voided: Bool) throws {
        // A braille blank: text that caps the strip and draws nothing.
        let bare = try face(Self.pass(strip.image, value: "\u{2800}", label: nil, voided: voided))
        let rows = try slot(bare)
        #expect(rows.count == 144)
        #expect(count(bare, rows) { !readsOnWhite($0) } == 0)
        for (value, label) in [("The Nutcracker", nil), ("", "Show")] as [(String, String?)] {
            let titled = try face(Self.pass(strip.image, value: value, label: label, voided: voided))
            let drawn = try slot(titled)
            try #require(drawn == rows)
            // Thin small type has hardly a pixel of its full colour, so its light is what is counted.
            #expect(changed(titled, from: bare, rows) { $0 > 60 } > 20, "\(value)\(label ?? "")")
            #expect(changed(titled, from: bare, rows) { $0 < -2 } == 0, "\(value)\(label ?? "")")
        }
    }

    /// How many pixels of `rows` the text made lighter or darker by what `by` takes; a white text darkens none.
    private func changed(
        _ titled: FaceShot, from bare: FaceShot, _ rows: ClosedRange<Int>, by: (Int) -> Bool
    ) -> Int {
        rows.reduce(0) { total, y in
            total + (1..<(titled.width - 1)).count { by(Int(titled[$0, y].green) - Int(bare[$0, y].green)) }
        }
    }

    @Test func aFieldThatDrawsNoTextLeavesTheStripAsItWas() throws {
        let shot = try face(Self.pass(solidPng(0xF0F0F0, 375, 144), value: "  ", label: nil))
        #expect(shot[shot.width - 20, try slot(shot).lowerBound + 20] == FaceShot.Color(0xF0F0F0))
    }

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft], [DynamicTypeSize.large, .accessibility3])
    func theRecolouredTextMarksWhatTheInkMarked(direction: LayoutDirection, size: DynamicTypeSize) throws {
        let value = Array(repeating: "Central", count: 6).joined(separator: "\n")
        let grey: UInt32 = 0x404040
        let content = Self.pass(solidPng(grey, 375, 98), value: value, type: .eventTicket)
        let drawn = try face(content, size: size, direction: direction)
        let plain = try face(content, cached: false, size: size, direction: direction)
        try #require(drawn.height == plain.height)
        let slotRows = try slot(drawn)
        try #require(slotRows.count == 98)
        // How much of each pixel the text covers, from what it stands on and what it is drawn in.
        let coverage = { (pixel: FaceShot.Color, on: UInt32, text: UInt32) in
            (Double(pixel.green) - Double(on & 0xFF)) / (Double(text & 0xFF) - Double(on & 0xFF))
        }
        var (marked, misplaced, inkLeft) = (0, 0, 0)
        for y in slotRows.lowerBound..<(drawn.height - 18) {
            let inside = slotRows.contains(y)
            for x in 1..<(drawn.width - 1) {
                let ink = coverage(plain[x, y], WashColor.ground, WashColor.ink)
                let shown = coverage(
                    drawn[x, y], inside ? grey : WashColor.ground, inside ? 0xFFFFFF : WashColor.ink)
                if ink > 0.7 { marked += 1 }
                if (ink > 0.7 && shown < 0.3) || (shown > 0.7 && ink < 0.3) { misplaced += 1 }
                if inside && Int(drawn[x, y].green) < Int(grey & 0xFF) - 2 { inkLeft += 1 }
            }
        }
        #expect(marked > 200 && misplaced == 0 && inkLeft == 0, "\(marked) \(misplaced) \(inkLeft)")
    }

    @Test(arguments: [UInt32(0x404040), 0x757575])
    func aDarkStripIsNotDarkened(grey: UInt32) throws {
        let shot = try face(Self.pass(solidPng(grey, 375, 144)))
        let stated = FaceShot.Color(grey)
        let pixel = shot[shot.width - 20, try slot(shot).lowerBound + 20]
        #expect(abs(Int(pixel.red) - Int(stated.red)) <= 1, "\(pixel)")
    }

    @Test(arguments: [false, true])
    func theTitleStaysInTheInkUntilThereIsAPicture(refused: Bool) throws {
        let strip = refused ? ImageBytes(bytes: Data([1, 2, 3])) : Strip.dark.image
        let shot = try face(Self.pass(strip), cached: refused)
        #expect(shot.count(of: WashColor.ink, rows: 30..<shot.height) > 50)
        #expect(count(shot, 0...(shot.height - 1), where: isWhite) == 0)
    }

    @Test func aValueLongerThanTheSlotRunsOnInTheInk() throws {
        let value = Array(repeating: "Central", count: 6).joined(separator: "\n")
        let content = Self.pass(Strip.dark.image, value: value, type: .eventTicket)
        let shot = try face(content)
        // The strip is dark to the right of the text, and ends where the ground shows there.
        let ground = FaceShot.Color(WashColor.ground)
        let top = try slot(face(Self.pass(Strip.dark.image, value: "", label: nil, type: .eventTicket))).lowerBound
        let end = try #require((top..<shot.height).first { shot[shot.width - 1, $0] == ground })
        try #require(end - top == 98 && shot.height - end > 60)
        #expect(count(shot, top...(end - 1), where: isWhite) > 50)
        #expect(count(shot, end...(shot.height - 1), where: isWhite) == 0)
        #expect(shot.count(of: WashColor.ink, rows: end..<shot.height) > 50)
        // The layout is that of the face with its text in one colour.
        #expect(try face(content, cached: false).height == shot.height)
    }

    @Test func anEmojiOverTheStripIsDrawnInWhite() throws {
        let content = Self.pass(Strip.dark.image, value: "\u{2B1B}\u{2B1B}\u{2B1B}", label: nil)
        let shot = try face(content)
        #expect(count(shot, try slot(shot), where: isWhite) > 200)
    }

    @Test func aLightInkOnADarkGroundRunsOnUnderAWhiteTitle() throws {
        let dark = PassesSemantics(
            signatureBadge: faceTheme.signatureBadge,
            expiredBadge: ExpiredBadgeStyle(
                pillBackground: ArgbColor(argb: 0xFF00_0000), pillForeground: ArgbColor(argb: 0xFFFF_FFFF),
                scrimAlpha: 96, washGround: ArgbColor(argb: 0xFF10_1010), washInk: ArgbColor(argb: 0xFFE0_E0E0)),
            securitySheet: faceTheme.securitySheet)
        let value = Array(repeating: "Central", count: 6).joined(separator: "\n")
        let content = Self.pass(Strip.light.image, value: value, type: .eventTicket)
        let shot = try face(content, theme: dark)
        let top = try slot(shot, ground: 0x101010).lowerBound
        let end = top + 98
        #expect(count(shot, top...(end - 1), where: isWhite) > 50)
        #expect(count(shot, end...(shot.height - 2), where: isWhite) == 0)
        #expect(shot.count(of: 0xE0E0E0, rows: end..<shot.height) > 50)
    }

    @Test func aCurrentPassKeepsItsStripAndColours() throws {
        var content = Self.pass(solidPng(0xF0F0F0, 375, 144))
        content.expires = nil
        let shot = try face(content)
        let rows = try slot(shot, ground: 0xC0D0F0)
        #expect(shot[shot.width - 20, rows.lowerBound + 20] == FaceShot.Color(0xF0F0F0))
        #expect(shot.count(of: 0x101010, rows: rows.lowerBound..<(rows.upperBound + 1)) > 50)
        #expect(count(shot, rows, where: isWhite) == 0)
    }
}
