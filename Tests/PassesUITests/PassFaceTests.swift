import CoreGraphics
import Foundation
import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

/// What `PassFront` draws of a pass, read from its pixels.
@Suite("Pass face")
@MainActor struct PassFaceTests {
    nonisolated private static let drawn: [(PassType, Bool, Set<UInt32>)] = [
        (.boardingPass, true, [RoleColor.logo, RoleColor.footer]),
        (.generic, true, [RoleColor.logo, RoleColor.thumbnail]),
        (.eventTicket, true, [RoleColor.logo, RoleColor.strip]),
        (.eventTicket, false, [RoleColor.logo, RoleColor.thumbnail, RoleColor.background]),
        (.storeCard, true, [RoleColor.logo, RoleColor.strip]),
        (.coupon, true, [RoleColor.logo, RoleColor.strip]),
    ]

    @Test(arguments: drawn.indices)
    func eachStyleDrawsItsImagesAndNoOther(index: Int) throws {
        let (type, hasStrip, expected) = Self.drawn[index]
        var images = everyRole()
        if !hasStrip { images[.strip] = nil }
        let shot = try face(FacePass(type: type, primary: [field("A")], images: images))
        let all = [
            RoleColor.logo, RoleColor.icon, RoleColor.strip, RoleColor.background, RoleColor.thumbnail,
            RoleColor.footer,
        ]
        for color in all {
            #expect(shot.shows(color) == expected.contains(color), "\(type) \(String(color, radix: 16))")
        }
    }

    @Test func theIconStandsInForAMissingOrRefusedLogo() throws {
        let icon = solidPng(RoleColor.icon, 29, 29)
        let missing = try face(FacePass(images: [.icon: icon]))
        #expect(missing.shows(RoleColor.icon))
        let refused = try face(FacePass(images: [.icon: icon, .logo: ImageBytes(bytes: Data([1, 2, 3]))]))
        #expect(refused.shows(RoleColor.icon))
        let both = try face(FacePass(images: everyRole()))
        #expect(!both.shows(RoleColor.icon))
    }

    @Test(arguments: [(PassType.eventTicket, 98), (.storeCard, 144), (.coupon, 144)])
    func theStripRunsFromEdgeToEdge(type: PassType, height: Int) throws {
        let strip = solidPng(RoleColor.strip, 375, 60)
        let shot = try face(FacePass(type: type, images: [.strip: strip]))
        let box = try #require(shot.box(of: RoleColor.strip))
        #expect(box.left == 0 && box.right == shot.width - 1, "\(box)")
        #expect(abs(box.height - height) <= 1, "\(box)")
    }

    @Test(arguments: [(90, 90, 80, 80), (200, 100, 80, 53), (50, 200, 67, 100)])
    func theThumbnailTakesItsImagesShapeInsideItsBox(width: Int, height: Int, wide: Int, tall: Int) throws {
        let image = solidPng(RoleColor.thumbnail, width, height)
        let shot = try face(FacePass(primary: [field("A")], images: [.thumbnail: image]))
        let box = try #require(shot.box(of: RoleColor.thumbnail))
        #expect(abs(box.width - wide) <= 1 && abs(box.height - tall) <= 1, "\(box)")
    }

    @Test(arguments: [PassType.boardingPass, .eventTicket, .storeCard, .generic])
    func aRefusedImageLeavesTheFaceAsTall(type: PassType) throws {
        let whole = FacePass(type: type, primary: [field("A")], images: everyRole())
        var refused = whole
        for role in [ImageRole.strip, .footer, .thumbnail] {
            refused.images[role] = ImageBytes(bytes: Data(whole.images[role]?.bytes.prefix(40) ?? Data()))
        }
        #expect(try face(refused).height == face(whole).height)
    }

    @Test func nothingIsDrawnOutsideTheFacesShape() throws {
        let marks = "a" + String(repeating: "\u{0E49}", count: 80)
        let rows = (0..<8).map { _ in field(marks, label: marks) }
        var content = FacePass(primary: [field(marks)], secondary: rows, images: everyRole())
        content.header = [field(marks, label: marks)]
        content.type = .storeCard
        let front = PassFront(
            pass: content.pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard(),
            imageCache: decodedCache(content.images, type: content.type))
        let shot = try pixels(front.padding(40).background(Color.white), width: 390)
        let page = FaceShot.Color(0xFFFFFF)
        let margin = 40
        let outside = { (x: Int, y: Int) in
            x < margin || x >= shot.width - margin || y < margin || y >= shot.height - margin
        }
        for y in 0..<shot.height {
            for x in 0..<shot.width where outside(x, y) && shot[x, y] != page {
                Issue.record("drawn outside the face at \(x), \(y)")
                return
            }
        }
        #expect(shot[41, 41] == page, "the corner is inside the rounded shape")
    }

    @Test func theHeaderDrawsThreeFields() throws {
        let three = (1...3).map { field("\($0)") }
        let four: [PassField] = three + [field("4")]
        let two: [PassField] = Array(three.prefix(2))
        let shown = try face(FacePass(header: three))
        let withFour = try face(FacePass(header: four))
        #expect(withFour == shown)
        let withTwo = try face(FacePass(header: two))
        #expect(withTwo != shown)
    }

    @Test func headerTextOfAnyLengthLeavesTheFaceAsTall() throws {
        let long = String(repeating: "long words ", count: 700)
        var short = FacePass(header: [field("1")])
        short.logoText = "x\ny"
        var tall = FacePass(header: [field(long, label: long)])
        tall.logoText = long
        #expect(try face(tall).height == face(short).height)
    }

    @Test func aRowHoldsFourFields() throws {
        let one = try rowsHeight(1)
        let four = try rowsHeight(4)
        #expect(four == one)
        let five = try rowsHeight(5)
        #expect(five > four)
    }

    private func rowsHeight(_ count: Int) throws -> Int {
        let fields: [PassField] = (0..<count).map { _ in field("v") }
        return try face(FacePass(secondary: fields)).height
    }

    @Test(arguments: [false, true])
    func lineBreaksCannotMakeAFieldAnyHeight(primary: Bool) throws {
        let many = try brokenHeight(100, primary: primary)
        let some = try brokenHeight(30, primary: primary)
        #expect(many == some)
    }

    private func brokenHeight(_ count: Int, primary: Bool) throws -> Int {
        let broken: String = "a" + String(repeating: "\n", count: count) + "b"
        let fields: [PassField] = [field(broken)]
        let content = primary ? FacePass(primary: fields) : FacePass(secondary: fields)
        return try face(content).height
    }

    @Test func aLogoTextThatRepeatsTheSignedNameIsDrawnOnce() throws {
        var content = FacePass()
        let plain = try face(content)
        content.logoText = " northwind "
        #expect(try face(content) == plain)
        #expect(try face(content, userLabel: "Mine") != face(FacePass(), userLabel: "Mine"))
    }

    @Test func aBoardingPassDrawsItsFirstTwoPrimaryFields() throws {
        var content = FacePass(type: .boardingPass, primary: [field("SFO"), field("JFK")])
        let two = try face(content)
        content.primary.append(field("LHR"))
        let three = try face(content)
        #expect(three == two)
        content.primary = [field("SFO")]
        #expect(try face(content) != two)
    }

    @Test(arguments: [PassType.generic, .eventTicket])
    func aPrimaryValueOfManyLinesRunsOnAndIsNotCut(type: PassType) throws {
        let height = { (lines: Int) in
            let value = Array(repeating: "Central", count: lines).joined(separator: "\n")
            return try face(FacePass(type: type, primary: [field(value)], images: everyRole())).height
        }
        let four = try height(4)
        let six = try height(6)
        #expect(six > four)
    }

    // Only iOS scales type with the size asked for.
    #if os(iOS)
    @Test(arguments: [PassType.generic, .eventTicket, .storeCard])
    func atTheLargestSizeAPrimaryValueWraps(type: PassType) throws {
        let height = { (value: String) in
            var content = FacePass(type: type, primary: [field(value)], images: everyRole())
            content.barcode = Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: "M 1")
            content.secondary = [field("Ada Lovelace"), field("Economy")]
            return try face(content, size: .accessibility5).height
        }
        let word = try height("Night")
        let words = try height("The Long Night Tour")
        #expect(words > word + 40)
    }

    // A face that measures taller than it draws leaves bands bare, and its rows then stand on one another.
    @Test(arguments: [PassType.eventTicket, .storeCard, .coupon])
    func atTheLargestSizeAStripsFieldTakesItsOwnRoom(type: PassType) throws {
        var content = FacePass(type: type, primary: [field("The Long Night Tour")], images: everyRole())
        content.header = [field("18 Jun"), field("A12")]
        content.secondary = (0..<6).map { _ in field("Ada Lovelace") }
        content.barcode = Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: "M 1")
        let shot = try face(content, badge: true, size: .accessibility5)
        let ground = FaceShot.Color(0xC0D0F0)
        #expect(shot[shot.width / 2, 1] == ground && shot[shot.width / 2, shot.height - 2] == ground)
    }
    #endif

    @Test(arguments: [PassType.generic, .eventTicket])
    func aHeightBoundCutsTheFaceAndReflowsNothing(type: PassType) throws {
        let value = String(repeating: "Central Station ", count: 8)
        var content = FacePass(type: type, primary: [field(value)], secondary: [field(value)])
        content.barcode = Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: "M 1")
        let front = PassFront(pass: content.pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard())
        let whole = try pixels(front)
        let bound = 400
        #expect(whole.height > bound + 100)
        let page = front.frame(height: CGFloat(bound), alignment: .top).padding(.bottom, 200).background(Color.white)
        let cut = try pixels(page)
        #expect(cut.height == bound + 200)
        let white = FaceShot.Color(0xFFFFFF)
        let below = (bound..<cut.height).allSatisfy { y in (0..<cut.width).allSatisfy { cut[$0, y] == white } }
        #expect(below, "the face is drawn past its bound")
        // Clear of the corners, which the shape rounds at whatever height it has.
        let differing = (28..<(bound - 28)).filter { !cut.hasRow($0, of: whole) }
        #expect(differing.isEmpty, "\(differing.count) rows from \(differing.first ?? 0)")
    }

    @Test func theCodeSitsOnAWhitePanelUnderAnyPass() throws {
        var content = FacePass(
            barcode: Barcode(format: .qr, message: "M", messageEncoding: "iso-8859-1", altText: "M 1"))
        content.colors = PassColors(foreground: ColorValue(rgb: 0xFFFFFF), background: ColorValue(rgb: 0x000000))
        let shot = try face(content)
        let white = try #require(shot.box { $0 == FaceShot.Color(0xFFFFFF) })
        #expect(white.width >= 260 && white.height >= 260, "\(white)")
        // The white round the symbol.
        #expect(shot[white.left + 14, white.top + white.height / 2] == FaceShot.Color(0xFFFFFF))
    }

    @Test func aStyledValuePrintsAsTheFormatterGivesIt() throws {
        let stated = "2026-03-05T23:30:00+00:00"
        let style = FieldValueStyle(dateStyle: .medium)
        let context = FieldValueContext(
            locale: PassLocale("en"), timeZone: try #require(TimeZone(secondsFromGMT: 0)), nowEpochMillis: 0)
        let styled = PassField(key: "k", label: "Label", value: stated, valueStyle: style)
        let printed = formatFieldValue(styled, strings: .empty, context: context)
        #expect(printed != stated)
        for type in [PassType.generic, .boardingPass] {
            let styledPass = FacePass(type: type, header: [styled], primary: [styled], auxiliary: [styled])
            let plain: [PassField] = [field(printed)]
            let plainPass = FacePass(type: type, header: plain, primary: plain, auxiliary: plain)
            let first = try face(styledPass)
            let second = try face(plainPass)
            #expect(first == second, "\(type)")
        }
    }

    @Test func theDisplayFaceDrawsAWholeStringOrNoneOfIt() throws {
        var content = FacePass(primary: [field("Gate")], secondary: [field("value")])
        content.logoText = "Air"
        let regular = try face(content)
        let all = DisplayFace(fontName: "Courier-Bold") { _ in true }
        #expect(try face(content, displayFace: all) != regular)
        let none = DisplayFace(fontName: "Courier-Bold") { $0 != "i" && $0 != "t" }
        #expect(try face(content, displayFace: none) == regular)
    }

    @Test func theDisplayFaceDrawsAStackedPrimaryValue() throws {
        let content = FacePass(primary: [field("x1"), field("Gate")])
        let second = DisplayFace(fontName: "Courier-Bold") { "Gate".unicodeScalars.contains($0) }
        let with = try face(content, displayFace: second)
        let without = try face(content)
        #expect(with != without)
    }

    @Test func theDisplayFaceReachesNoOtherText() throws {
        let content = FacePass(
            header: [field("h")], secondary: [field("s")], auxiliary: [field("a")])
        let all = DisplayFace(fontName: "Courier-Bold") { _ in true }
        let with = try face(content, badge: true, userLabel: "Mine", displayFace: all)
        let without = try face(content, badge: true, userLabel: "Mine")
        #expect(with == without)
    }

    @Test(arguments: [PassType.boardingPass, .eventTicket, .storeCard, .generic])
    func everyStyleMirrorsItsLogoRightToLeft(type: PassType) throws {
        let content = FacePass(type: type, primary: [field("SFO"), field("JFK")], images: everyRole())
        let left = try #require(face(content).box(of: RoleColor.logo))
        let right = try #require(face(content, direction: .rightToLeft).box(of: RoleColor.logo))
        #expect(abs(right.left - (389 - left.right)) <= 1 && abs(right.right - (389 - left.left)) <= 1)
    }

    @Test(arguments: [PassType.boardingPass, .eventTicket, .storeCard, .generic])
    func atTheAccessibilitySizesEachFieldHasARow(type: PassType) throws {
        let height = { (count: Int, size: DynamicTypeSize) in
            let fields: [PassField] = (0..<count).map { _ in field("s") }
            return try face(FacePass(type: type, secondary: fields), size: size).height
        }
        let (one, two) = (try height(1, .large), try height(2, .large))
        #expect(one == two)
        let (first, second) = (try height(1, .accessibility5), try height(2, .accessibility5))
        #expect(second > first + 12)
    }
}

/// An expired or voided pass's face.
@Suite("Pass face wash")
@MainActor struct PassFaceWashTests {
    private static func colourful(_ type: PassType) -> FacePass {
        var content = FacePass(
            type: type, header: [field("h \u{1F34E}")], primary: [field("\u{1F34E}\u{1F600}"), field("B")],
            secondary: [field("s \u{1F7E5}")], images: everyRole())
        content.logoText = "\u{1F7E6} Air"
        content.colors = PassColors(
            foreground: ColorValue(rgb: 0xC00000), background: ColorValue(rgb: 0x0000C0),
            label: ColorValue(rgb: 0x00C000))
        content.organizationName = "Northwind \u{1F7E9}"
        content.expires = 1_700_000_000_000
        return content
    }

    @Test(arguments: [PassType.boardingPass, .eventTicket, .storeCard, .generic])
    func noColourOfTheFilesIsLeft(type: PassType) throws {
        let shot = try face(Self.colourful(type))
        let coloured = shot.box { !$0.isGrey }
        #expect(coloured == nil, "\(String(describing: coloured))")
        #expect(shot.shows(WashColor.ground))
    }

    @Test func theSwitchAloneDrawsItAsACurrentPass() throws {
        var current = Self.colourful(.generic)
        current.expires = nil
        #expect(try face(Self.colourful(.generic), expiredShown: false) == face(current))
    }

    @Test func theLabelHasARowOfItsOwnAboveTheHeader() throws {
        var content = FacePass(header: [field("h")], secondary: [field("s")])
        // In the wash's own colours, so that only the label and its row tell the two faces apart.
        content.colors = PassColors(
            foreground: ColorValue(rgb: Int32(WashColor.ink)), background: ColorValue(rgb: Int32(WashColor.ground)),
            label: ColorValue(rgb: Int32(WashColor.ink)))
        let current = try face(content)
        content.voided = true
        let voided = try face(content)
        let row = voided.height - current.height
        try #require(row > 12)
        let differing = (28..<(current.height - 28)).filter { !voided.hasRow($0, of: current, movedBy: row) }
        #expect(differing.isEmpty, "\(differing.count) rows from \(differing.first ?? 0), moved \(row)")
        #expect(voided.count(of: WashColor.ink, rows: 16..<(16 + row)) > 20)
    }

    @Test func aVoidedPassReadsVoidedWhateverItsDate() throws {
        var content = FacePass()
        content.voided = true
        let voided = try face(content)
        content.expires = 1_700_000_000_000
        #expect(try face(content) == voided)
        content.voided = false
        #expect(try face(content) != voided)
    }

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func textThatMayHoldColourIsStillDrawnInTheInk(direction: LayoutDirection) throws {
        var content = FacePass(organizationName: "Northwind \u{1F7E9} Lines")
        content.voided = true
        let shot = try face(content, direction: direction)
        // The name line is the lowest thing on a face with no fields: it stands over an 18 point foot.
        let rows = (shot.height - 18 - 24)..<(shot.height - 18)
        #expect(shot.count(of: WashColor.ink, rows: rows) > 40)
        let ink = try #require(shot.box(of: WashColor.ink, under: rows.lowerBound))
        if direction == .leftToRight {
            #expect(ink.left < 24 && ink.right < shot.width / 2, "\(ink)")
        } else {
            #expect(ink.right > shot.width - 24 && ink.left > shot.width / 2, "\(ink)")
        }
        let value = field("\u{1F600} seat", label: nil)
        content.secondary = [value]
        let fields = try face(content, direction: direction)
        #expect(fields.count(of: WashColor.ink, rows: (fields.height - 18 - 24)..<(fields.height - 18)) > 15)
    }

    @Test func aPassThatExpiredIsWashedAndOneThatHasNotIsNot() throws {
        var content = FacePass()
        content.expires = 1_900_000_000_000
        #expect(try face(content) == face(FacePass()))
        content.expires = 1_800_000_000_000
        #expect(try face(content).shows(WashColor.ground))
    }
}
