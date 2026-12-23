import CoreGraphics
import PassesUICore
import SwiftUI
import Testing
import Vision

@testable import PassesCore
@testable import PassesUI

/// `ScannableCodePanel`: the white panel, what it says to VoiceOver, and the pixels
/// no host paint or stacked mark may change.
@MainActor
@Suite("Scannable code panel")
struct ScannableCodePanelTests {

    private static let payload = "WALT-MEMBER-12345"
    private static let label = "Gym membership card"

    private static func card(
        _ payload: String = payload, format: ScannableFormat = .qr, label: String = label
    ) throws -> ScannableCard {
        let result = ScannableCardInputValidator.validate(
            input: ScannableCardCreateInput(payload: payload, format: format, label: label),
            id: ScannableCardId("card-1"), createdAt: PassInstant(epochMillis: 0))
        guard case .success(let card) = result else {
            throw PanelTestError.rejectedFixture(payload, format)
        }
        return card
    }

    /// Built past the validator through the memberwise initialiser: the only way to the encoder-failure branch.
    private static func encoderRejectedEan13Card() -> ScannableCard {
        ScannableCard(
            id: ScannableCardId("card-2"), payload: "12345678901", format: .ean13, label: label,
            createdAt: PassInstant(epochMillis: 0))
    }

    // -- The shape ----------------------------------------------------------------------------

    @Test func readbackIsOnUnlessTheHostTurnsItOff() throws {
        #expect(try ScannableCodePanel(card: Self.card()).showReadback)
    }

    // -- What it says -------------------------------------------------------------------------

    @Test func everyFormatsCodeIsDescribedByWhatItIs() {
        let expected: [ScannableFormat: String] = [
            .qr: "QR code", .aztec: "Aztec code", .pdf417: "Barcode", .code128: "Barcode",
            .ean13: "Barcode", .upcA: "Barcode", .code39: "Barcode",
        ]
        for format in ScannableFormat.allCases {
            #expect(ScannableCodePanel.spokenName(format) == expected[format], "\(format)")
        }
        #expect(expected.count == ScannableFormat.allCases.count)
    }

    @Test func voiceOverHearsWhatTheCodeIsThenThePayload() {
        let shown = CodePanelStyle.speech(codeDescription: "QR code", text: Self.payload)
        #expect(shown.label == "QR code")
        #expect(shown.value == isolated(Self.payload))

        let hidden = CodePanelStyle.speech(codeDescription: "QR code", text: nil)
        #expect(hidden.label == "QR code")
        #expect(hidden.value == nil)
    }

    @Test func thePanelNeverReadsTheCardsLabel() throws {
        for file in ["ScannableCodePanel.swift", "CodePanel.swift"] {
            let source = try Self.source(file)
            #expect(!source.contains("card.label"), "\(file) reads a label")
        }
    }

    @Test func aCodeThatCannotBeEncodedHasNoImageAndIsDescribed() throws {
        // The detail surfaces' grey placeholder must not stand in for a failed 1D code here.
        let card = Self.encoderRejectedEan13Card()
        #expect(CompactCodeView.renderImage(payload: card.payload, format: card.format) == nil)
        #expect(
            ScannableCodePanel.codeDescription(format: .ean13, encoded: false) == "Barcode failed to render")
        #expect(ScannableCodePanel.codeDescription(format: .ean13, encoded: true) == "Barcode")
    }

    // -- Pixels -------------------------------------------------------------------------------

    @Test func theCodeAndPanelAreWhiteWithBlackInkInDarkModeUnderAHostsPaint() throws {
        let panel = try Self.render(
            ScannableCodePanel(card: Self.card())
                .foregroundStyle(.red).tint(.red).environment(\.colorScheme, .dark)
                .textSelection(.enabled),
            width: 320)
        // This payload's pixels are all grey.
        #expect(panel.pixels(inside: panel.panelRect).allSatisfy { $0.isGrey || $0.alpha < 255 })
        #expect(panel.pixel(x: 160, y: 4).isWhite)
        #expect(panel.pixels(inside: panel.panelRect).contains { $0.isBlack }, "no black ink")
        let foot = try Self.codeFoot(width: 320)
        #expect(panel.darkPixels(fromRow: foot) > 0, "the readback draws no ink")
    }

    @Test func theReadbackInkIsBlackWhateverTheHostPaints() throws {
        let panel = try Self.render(
            ScannableCodePanel(card: Self.card()).foregroundStyle(.red).tint(.red)
                .environment(\.colorScheme, .dark),
            width: 320)
        let readback = panel.pixels(inside: panel.band(from: try Self.codeFoot(width: 320)))
        #expect(readback.contains { $0.isBlack }, "no black ink")
        #expect(readback.allSatisfy { $0.isGrey || $0.alpha < 255 })
    }

    @Test func theReadbackStyleAHostSetsDoesNotReachTheReadback() throws {
        let payload = String(repeating: "AbCdEfGh0123", count: 14)
        let plain = try Self.render(ScannableCodePanel(card: Self.card(payload)), width: 320)
        let styled = try Self.render(
            ScannableCodePanel(card: Self.card(payload)).bold().italic().underline().strikethrough()
                .kerning(8).tracking(6).lineLimit(1).textCase(.uppercase).font(.largeTitle)
                .fontWeight(.black).fontDesign(.serif).multilineTextAlignment(.leading)
                .lineSpacing(20).minimumScaleFactor(0.1),
            width: 320)
        #expect(styled.matches(plain))
    }

    @Test func aHostsTrackingAndFontDesignDoNotReachTheReadback() throws {
        let payload = "WALT-MEMBER-12345 and a longer line of words"
        let plain = try Self.render(ScannableCodePanel(card: Self.card(payload)), width: 320)
        let tracked = try Self.render(ScannableCodePanel(card: Self.card(payload)).tracking(9), width: 320)
        #expect(tracked.matches(plain), "tracking reached the readback")
        for design in [Font.Design.serif, .rounded, .default] {
            let designed = try Self.render(
                ScannableCodePanel(card: Self.card(payload)).fontDesign(design), width: 320)
            #expect(designed.matches(plain), "font design \(design) reached the readback")
        }
    }

    @Test func aMixedCasePayloadWrapsAndKeepsItsCase() throws {
        let payload = String(repeating: "AbCdEfGh0123", count: 14)
        let plain = try Self.render(ScannableCodePanel(card: Self.card(payload)), width: 320)
        let short = try Self.render(ScannableCodePanel(card: Self.card()), width: 320)
        #expect(plain.height > short.height + 20, "the readback did not wrap onto more lines")
        for transform in [Text.Case.uppercase, .lowercase] {
            let cased = try Self.render(
                ScannableCodePanel(card: Self.card(payload)).textCase(transform), width: 320)
            #expect(cased.matches(plain), "\(transform) changed the readback")
        }
    }

    @Test func theCodeIsDrawnWhereEachFormatPutsIt() throws {
        // Dark-pixel box (x, y, width, height) in a 400 wide panel with the readback off.
        let expected: [ScannableFormat: CGRect] = [
            .qr: CGRect(x: 113, y: 49, width: 174, height: 174),
            .aztec: CGRect(x: 105, y: 41, width: 190, height: 190),
            .pdf417: CGRect(x: 46, y: 22, width: 308, height: 99),
            .code128: CGRect(x: 66, y: 34, width: 268, height: 60),
            .ean13: CGRect(x: 70, y: 16, width: 260, height: 96),
            .upcA: CGRect(x: 65, y: 16, width: 270, height: 96),
            .code39: CGRect(x: 66, y: 16, width: 268, height: 96),
        ]
        for format in ScannableFormat.allCases {
            let panel = try Self.render(
                ScannableCodePanel(card: Self.card(Self.payloads[format] ?? "", format: format), showReadback: false),
                width: 400)
            #expect(Self.near(panel.darkBox, expected[format]), "\(format) \(String(describing: panel.darkBox))")
        }
        #expect(expected.count == ScannableFormat.allCases.count)
    }

    @Test func aPanelNarrowerThanTheCodeKeepsItsShape() throws {
        let qr = try Self.render(ScannableCodePanel(card: Self.card(), showReadback: false), width: 152)
        #expect(qr.height == 152)
        #expect(Self.near(qr.darkBox, CGRect(x: 33, y: 33, width: 86, height: 86)))
        let bars = try Self.render(
            ScannableCodePanel(card: Self.card("WALT-1", format: .code128), showReadback: false), width: 192)
        #expect(bars.height == 80)
    }

    @Test func aPanelWithNoWidthToOfferIsTheCodesSizeAndItsQuietZone() throws {
        let qr = try Self.renderIdeal(ScannableCodePanel(card: Self.card(), showReadback: false))
        #expect(qr.width == 272)
        #expect(qr.height == 272)
    }

    @Test func sixteenPointsSurroundTheCodesSlotOnAllFourSides() throws {
        // A 272 wide panel is the 240 slot plus 16 each side; the raster holds four modules more.
        let panel = try Self.render(ScannableCodePanel(card: Self.card(), showReadback: false), width: 272)
        #expect(panel.height == 272)
        let box = try #require(panel.darkBox)
        #expect(Self.near(box, CGRect(x: 49, y: 49, width: 174, height: 174)))
        for band in [
            CGRect(x: 0, y: 0, width: 272, height: 16), CGRect(x: 0, y: 256, width: 272, height: 16),
            CGRect(x: 0, y: 0, width: 16, height: 272), CGRect(x: 256, y: 0, width: 16, height: 272),
        ] {
            #expect(panel.pixels(inside: band).allSatisfy { $0.isWhite || $0.alpha < 255 }, "\(band)")
        }
    }

    @Test func aMarkStackedOnTheReadbackAddsNoInkToTheCodeItsQuietZoneOrOutsideThePanel() throws {
        // A base letter under 60 stacked marks: it must encode, or the test would prove nothing.
        let stacked = "\u{0628}" + String(repeating: "\u{0651}\u{064E}", count: 60)
        #expect(CompactCodeView.renderImage(payload: stacked, format: .qr) != nil, "the fixture draws no code")
        let margin: CGFloat = 40
        func render(readback: Bool) throws -> Pixels {
            try Self.render(
                ScannableCodePanel(card: Self.card(stacked), showReadback: readback).padding(margin),
                width: 320 + 2 * margin)
        }
        let marked = try render(readback: true)
        let quiet = try render(readback: false)
        let foot = Int(try #require(quiet.darkBox).maxY)
        // The code is where it is without any readback, and the 16 pt under it holds no ink.
        #expect(marked.darkBox(inRows: 0..<foot) == quiet.darkBox)
        #expect(
            marked.pixels(inside: marked.band(from: foot, to: foot + 16)).allSatisfy { $0.isWhite || $0.alpha < 255 })
        #expect(marked.darkPixels(fromRow: foot + 16) > 0, "the readback draws no ink")
        // The transparent margin around the panel stays clear.
        #expect(marked.pixelsOutside(marked.panelRect(inset: Int(margin))).allSatisfy { $0.alpha == 0 })
    }

    @Test func marksStackedFarAboveTheReadbackDrawNothingOutsideThePanel() throws {
        let stacked = "A" + String(repeating: "\u{0300}\u{0315}\u{035B}\u{0316}\u{0323}", count: 200)
        let margin = 40
        let panel = try Self.render(
            ScannableCodePanel(card: Self.card(stacked)).padding(CGFloat(margin)),
            width: 320 + 2 * CGFloat(margin))
        #expect(panel.pixelsOutside(panel.panelRect(inset: margin)).allSatisfy { $0.alpha == 0 })
        // The panel's rounded corner is cut, not a square of white.
        #expect(panel.pixel(x: margin, y: margin).alpha < 255)
        #expect(panel.pixel(x: margin, y: panel.height - margin - 1).alpha < 255)
        #expect(panel.darkPixels(fromRow: margin + 16) > 0, "the readback draws no ink")
    }

    @Test func aLongUnbrokenPayloadWrapsInsideThePanel() throws {
        let long = String(repeating: "ABCDEFGH0123456789", count: 12)
        let margin = 40
        let image = try Self.render(
            ScannableCodePanel(card: Self.card(long, format: .qr)).padding(CGFloat(margin)),
            width: 320 + 2 * CGFloat(margin))
        #expect(image.pixelsOutside(image.panelRect(inset: margin)).allSatisfy { $0.alpha == 0 })
        let short = try Self.render(ScannableCodePanel(card: Self.card()), width: 320)
        #expect(image.height - 2 * margin > short.height, "the readback did not wrap onto more lines")
    }

    @Test func aBoundedHeightCutsTheReadbackBeforeTheCode() throws {
        let long = String(repeating: "ABCDEFGH0123456789", count: 12)
        let card = try Self.card(long)
        let free = try Self.render(ScannableCodePanel(card: card, showReadback: false), width: 320)
        let codeEnd = Int(try #require(free.darkBox).maxY) + 16
        for height: CGFloat in [300, 380] {
            let bound = try Self.render(ScannableCodePanel(card: card), width: 320, height: height)
            #expect(
                bound.darkBox(inRows: 0..<codeEnd) == free.darkBox, "the code changed at height \(height)")
            #if !targetEnvironment(simulator)
            #expect(Self.decode(bound) == [long], "the code does not scan at height \(height)")
            #endif
        }
    }

    #if !targetEnvironment(simulator)
    @Test func everyFormatsCodeScansUnderItsReadback() throws {
        for format in ScannableFormat.allCases {
            let payload = Self.payloads[format] ?? ""
            do {
                let panel = try Self.render(
                    ScannableCodePanel(card: Self.card(payload, format: format)), width: 400)
                // Vision reports a UPC-A symbol as its 13 digit EAN form.
                let decoded = Self.decode(panel)
                #expect(decoded.contains(payload) || decoded.contains("0" + payload), "\(format)")
            }
        }
    }

    #endif

    @Test func accessibilityTextSizesKeepTheCodeAndTheReadbackInsideThePanel() throws {
        let long = String(repeating: "ABCDEFGH0123456789", count: 6)
        let card = try Self.card(long)
        let free = try Self.render(ScannableCodePanel(card: card, showReadback: false), width: 320)
        let foot = Int(try #require(free.darkBox).maxY) + 16
        var heights: [Int] = []
        for size in [DynamicTypeSize.large, .accessibility5] {
            let panel = try Self.render(
                ScannableCodePanel(card: card).environment(\.dynamicTypeSize, size), width: 320)
            heights.append(panel.height)
            #expect(panel.darkBox(inRows: 0..<foot) == free.darkBox, "\(size)")
            let rows = panel.band(from: foot)
            // The text keeps clear of the panel's sides (12 pt of inset each).
            let sides = [
                CGRect(x: 0, y: rows.minY, width: 11, height: rows.height),
                CGRect(x: 309, y: rows.minY, width: 11, height: rows.height),
            ]
            for side in sides {
                #expect(panel.pixels(inside: side).allSatisfy { $0.isWhite || $0.alpha < 255 }, "\(size)")
            }
            #if !targetEnvironment(simulator)
            if size == .accessibility5 {
                #expect(Self.decode(panel) == [long], "\(size)")
            }
            #endif
        }
        #if os(iOS)
        #expect(heights[1] > heights[0])
        #endif
    }

    @Test func aCodeThatCannotBeEncodedLeavesABlankOfTheSameSize() throws {
        let blank = try Self.render(
            ScannableCodePanel(card: Self.encoderRejectedEan13Card(), showReadback: false),
            width: 400)
        let real = try Self.render(
            ScannableCodePanel(card: Self.card("4006381333931", format: .ean13), showReadback: false),
            width: 400)
        #expect(blank.height == real.height)
        #expect(blank.darkBox == nil)
        #expect(blank.pixels(inside: blank.panelRect).allSatisfy { $0.isWhite || $0.alpha < 255 })
    }

    @Test func thePanelIsTheSameWhiteInLightAndDark() throws {
        let light = try Self.render(
            ScannableCodePanel(card: Self.card()).environment(\.colorScheme, .light), width: 320)
        let dark = try Self.render(ScannableCodePanel(card: Self.card()).environment(\.colorScheme, .dark), width: 320)
        #expect(light.matches(dark))
    }

    // -- Selection and accessibility wiring ---------------------------------------------------

    @Test func theReadbackDisablesSelection() throws {
        let source = try Self.source("CodePanel.swift")
        #expect(source.contains(".textSelection(.disabled)"))
    }

    @Test func thePanelIsOneAccessibilityItemThatIgnoresInvertColors() throws {
        let source = try Self.source("CodePanel.swift")
        for modifier in [
            ".accessibilityIgnoresInvertColors(true)", ".accessibilityElement(children: .ignore)",
            ".accessibilityLabel(Text(verbatim: speech.label))",
            ".accessibilityValue(Text(verbatim: speech.value ?? \"\"))",
        ] {
            #expect(source.contains(modifier), "\(modifier) is gone")
        }
    }

    /// Boxes measured off rasters match within 2 px.
    private static func near(_ box: CGRect?, _ expected: CGRect?) -> Bool {
        guard let box, let expected else { return box == nil && expected == nil }
        return [
            box.minX - expected.minX, box.minY - expected.minY, box.width - expected.width,
            box.height - expected.height,
        ].allSatisfy { abs($0) <= 2 }
    }

    private static let payloads: [ScannableFormat: String] = [
        .qr: "WALT-1", .aztec: "WALT-1", .pdf417: "WALT-1", .code128: "WALT-1",
        .ean13: "4006381333931", .upcA: "036000291452", .code39: "WALT-1",
    ]

    /// The row under the code, found from the panel with its readback off.
    private static func codeFoot(_ card: ScannableCard? = nil, width: CGFloat) throws -> Int {
        let card = try card ?? Self.card()
        let quiet = try render(ScannableCodePanel(card: card, showReadback: false), width: width)
        return Int(try #require(quiet.darkBox).maxY)
    }

    #if !targetEnvironment(simulator)
    private static func decode(_ pixels: Pixels) -> [String] {
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: pixels.image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
    #endif

    private static func source(_ file: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/PassesUI/\(file)"),
            encoding: .utf8)
    }

    // -- Rendering ----------------------------------------------------------------------------

    private static func render(_ view: some View, width: CGFloat, height: CGFloat? = nil) throws -> Pixels {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        return try #require(Pixels(image))
    }

    private static func renderIdeal(_ view: some View) throws -> Pixels {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        return try #require(Pixels(image))
    }
}

private enum PanelTestError: Error {
    case rejectedFixture(String, ScannableFormat)
}

struct Pixel: Equatable {
    let red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8
    var isGrey: Bool { abs(Int(red) - Int(green)) <= 2 && abs(Int(green) - Int(blue)) <= 2 }
    var isWhite: Bool { red == 255 && green == 255 && blue == 255 && alpha == 255 }
    var isBlack: Bool { red <= 8 && green <= 8 && blue <= 8 && alpha == 255 }
}

/// RGBA pixels, top row first, in sRGB.
struct Pixels {
    let width: Int
    let height: Int
    let rgba: [UInt8]
    let image: CGImage

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        rgba = data
        self.image = image
    }

    func pixel(x: Int, y: Int) -> Pixel {
        let offset = (y * width + x) * 4
        return Pixel(red: rgba[offset], green: rgba[offset + 1], blue: rgba[offset + 2], alpha: rgba[offset + 3])
    }

    /// The panel when nothing surrounds it.
    var panelRect: CGRect { panelRect(inset: 0) }

    func panelRect(inset: Int) -> CGRect {
        CGRect(x: inset, y: inset, width: width - 2 * inset, height: height - 2 * inset)
    }

    func pixels(inside rect: CGRect) -> [Pixel] {
        var found: [Pixel] = []
        for y in max(0, Int(rect.minY))..<max(0, min(height, Int(rect.maxY))) {
            for x in max(0, Int(rect.minX))..<max(0, min(width, Int(rect.maxX))) {
                found.append(pixel(x: x, y: y))
            }
        }
        return found
    }

    func pixelsOutside(_ rect: CGRect) -> [Pixel] {
        var found: [Pixel] = []
        for y in 0..<height {
            for x in 0..<width where !rect.contains(CGPoint(x: x, y: y)) {
                found.append(pixel(x: x, y: y))
            }
        }
        return found
    }

    func matches(_ other: Pixels) -> Bool { width == other.width && height == other.height && rgba == other.rgba }

    func band(from top: Int, to bottom: Int? = nil) -> CGRect {
        CGRect(x: 0, y: top, width: width, height: (bottom ?? height) - top)
    }

    func darkPixels(fromRow top: Int) -> Int {
        var count = 0
        for y in top..<height {
            for x in 0..<width where isDark(x: x, y: y) { count += 1 }
        }
        return count
    }

    /// The box round every dark pixel, nil when there is none.
    var darkBox: CGRect? { darkBox(inRows: 0..<height) }

    func darkBox(inRows range: Range<Int>) -> CGRect? {
        var box: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
        for y in range.clamped(to: 0..<height) {
            for x in 0..<width where isDark(x: x, y: y) {
                box = (min(box?.minX ?? x, x), min(box?.minY ?? y, y), max(box?.maxX ?? x, x), max(box?.maxY ?? y, y))
            }
        }
        guard let box else { return nil }
        return CGRect(x: box.minX, y: box.minY, width: box.maxX - box.minX + 1, height: box.maxY - box.minY + 1)
    }

    private func isDark(x: Int, y: Int) -> Bool {
        let offset = (y * width + x) * 4
        return rgba[offset + 3] == 255 && rgba[offset] < 100
    }
}
