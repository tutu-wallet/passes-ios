import Foundation
import Testing

@testable import PassesCore

// Column-major, Bradford-adapted to D50.
private let srgbD50 = [
    0.4360747, 0.2225045, 0.0139322, 0.3850649, 0.7168786, 0.0971045, 0.1430804, 0.0606169, 0.7141733,
]
private let displayP3D50 = [0.515102, 0.241182, -0.001050, 0.291965, 0.692236, 0.041882, 0.157153, 0.066582, 0.784378]
private let srgbAtD65 = [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505]
private let srgbCurve = PngTransfer(a: 1 / 1.055, b: 0.055 / 1.055, c: 1 / 12.92, d: 0.04045, e: 0, f: 0, g: 2.4)
private let p3Chromaticities = u32(31_270, 32_900, 68_000, 32_000, 26_500, 69_000, 15_000, 6_000)
private let flatChromaticities = u32(31_270, 0, 64_000, 33_000, 30_000, 60_000, 15_000, 6_000)

private func colorSpace(_ chunks: [(String, [UInt8])] = []) -> PngColorSpace? {
    var png = TestPng.random(1, 1, 8, 2)
    png.beforeData = chunks
    let result = PngDecoder.decode(png.data, maxWidthPx: 1, maxHeightPx: 1, maxSourcePixels: 1)
    guard case .decoded(let pixels) = result else { return nil }
    return pixels.colorSpace
}

private func rgb(_ chunks: [(String, [UInt8])]) throws -> (matrix: [Double], transfer: PngTransfer) {
    guard case .rgb(let matrix, let transfer) = colorSpace(chunks) else {
        Issue.record("not an RGB space: \(String(describing: colorSpace(chunks)))")
        throw CancellationError()
    }
    return (matrix.map(Double.init), transfer)
}

private func near(_ actual: [Double], _ expected: [Double], _ tolerance: Double = 2e-3) -> Bool {
    actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) <= tolerance }
}

private func fixed(_ values: [Double]) -> [UInt8] { values.flatMap { u32(Int(($0 * 65_536).rounded())) } }

private func xyz(_ values: [Double]) -> [UInt8] { Array("XYZ ".utf8) + u32(0) + fixed(values) }

private func parametric(_ function: Int, _ parameters: [Double]) -> [UInt8] {
    Array("para".utf8) + u32(0) + [0, UInt8(function), 0, 0] + fixed(parameters)
}

private func curve(_ entries: [Int] = []) -> [UInt8] {
    Array("curv".utf8) + u32(0) + u32(entries.count) + entries.flatMap { u32($0).suffix(2) }
}

/// A minimal ICC profile: header, tag table, three XYZ columns and one curve shared by red, green and blue.
private func profile(
    colourSpace: String = "RGB ",
    connection: String = "XYZ ",
    curve shared: [UInt8] = curve([563]),
    blueCurve: [UInt8]? = nil,
    omit: String? = nil,
    badOffset: Bool = false,
    columns: [Double] = displayP3D50
) -> [UInt8] {
    let colorants = (0..<3).map { xyz(Array(columns[($0 * 3)..<($0 * 3 + 3)])) }
    let tags = [
        ("rXYZ", colorants[0]), ("gXYZ", colorants[1]), ("bXYZ", colorants[2]), ("rTRC", shared), ("gTRC", shared),
        ("bTRC", blueCurve ?? shared),
    ].filter { $0.0 != omit }
    let dataStart = 132 + tags.count * 12
    var body: [UInt8] = []
    var table: [UInt8] = []
    for (name, data) in tags {
        let offset = badOffset && name == "rXYZ" ? 1_000_000 : dataStart + body.count
        table += Array(name.utf8) + u32(offset, data.count)
        body += data
        while body.count % 4 != 0 { body.append(0) }
    }
    var header = [UInt8](repeating: 0, count: 128)
    header.replaceSubrange(16..<20, with: Array(colourSpace.utf8))
    header.replaceSubrange(20..<24, with: Array(connection.utf8))
    header.replaceSubrange(36..<40, with: Array("acsp".utf8))
    var profile = header + u32(tags.count) + table + body
    profile.replaceSubrange(0..<4, with: u32(profile.count))
    return profile
}

private func displayP3Profile() -> [UInt8] {
    profile(curve: parametric(3, [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045]))
}

private func iccp(_ profile: [UInt8]) -> [UInt8] { Array("Profile\0\0".utf8) + deflate(profile) }

private func padded(_ profile: [UInt8], to count: Int) -> [UInt8] {
    var out = profile + [UInt8](repeating: 0, count: count - profile.count)
    out.replaceSubrange(0..<4, with: u32(count))
    return out
}

@Suite("PngDecoder colour space")
struct PngColorSpaceTests {
    @Test func aPngWithoutColourChunksIsSrgb() {
        #expect(colorSpace() == .srgb)
    }

    @Test func aReadableProfileWinsOverAnSrgbChunk() throws {
        let space = try rgb([("sRGB", [0]), ("iCCP", iccp(displayP3Profile()))])
        #expect(near(space.matrix, displayP3D50, 1e-4))
    }

    @Test func anSrgbChunkWinsOverGammaChromaticitiesAndAnUnreadableProfile() {
        let chunks = [
            ("sRGB", [UInt8(0)]), ("iCCP", [0, 0, 0, 0]), ("cHRM", p3Chromaticities), ("gAMA", u32(100_000)),
        ]
        #expect(colorSpace(chunks) == .srgb)
    }

    @Test func anUnusableGammaOrChromaticitiesLeavesTheOtherInForce() throws {
        let chromatic = try rgb([("cHRM", p3Chromaticities), ("gAMA", u32(0))])
        let gamma = try rgb([("cHRM", flatChromaticities), ("gAMA", u32(50_000))])
        #expect(near(chromatic.matrix, displayP3D50))
        #expect(chromatic.transfer == srgbCurve)
        #expect(near(gamma.matrix, srgbD50))
        #expect(gamma.transfer.g == 2)
    }

    @Test func chromaticitiesOutsideAnyDisplayArePassedOver() throws {
        // Red and green almost the same point: the matrix needs coefficients no display has.
        let wild = u32(31_270, 32_900, 64_000, 33_000, 63_900, 33_100, 15_000, 6_000)
        let both = try rgb([("cHRM", wild), ("gAMA", u32(50_000))])
        let alone = try rgb([("gAMA", u32(50_000))])
        #expect(both.matrix == alone.matrix)
    }

    @Test func gammaAloneKeepsSrgbPrimaries() throws {
        let space = try rgb([("gAMA", u32(45_455))])
        #expect(space.transfer == PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: 100_000.0 / 45_455))
        #expect(near(space.matrix, srgbD50))
    }

    @Test func chromaticitiesAreAdaptedToD50() throws {
        let srgb = u32(31_270, 32_900, 64_000, 33_000, 30_000, 60_000, 15_000, 6_000)
        #expect(near(try rgb([("cHRM", p3Chromaticities), ("gAMA", u32(45_455))]).matrix, displayP3D50))
        let space = try rgb([("cHRM", srgb)])
        #expect(space.transfer == srgbCurve)
        #expect(near(space.matrix, srgbD50))
    }

    @Test func aZeroGammaOrAPointAtZeroYIsPassedOver() {
        #expect(colorSpace([("gAMA", u32(0))]) == .srgb)
        #expect(colorSpace([("cHRM", flatChromaticities)]) == .srgb)
    }

    @Test func aMatrixProfileIsReadWithItsParametricCurve() throws {
        let space = try rgb([("iCCP", iccp(displayP3Profile()))])
        #expect(near(space.matrix, displayP3D50, 1e-4))
        let t = space.transfer
        let thousandths = [t.a, t.b, t.c, t.d, t.e, t.f, t.g].map { Int(($0 * 1000).rounded()) }
        #expect(thousandths == [948, 52, 77, 40, 0, 0, 2400])
    }

    @Test func everyParametricFunctionMapsToTheGeneralForm() throws {
        // A break below 0 is never reached, so it is read as 0; one inside the range is kept.
        let cases: [(Int, [Double], PngTransfer)] = [
            (0, [2], PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: 2)),
            (1, [2, 0.5, 0.25], PngTransfer(a: 0.5, b: 0.25, c: 0, d: 0, e: 0, f: 0, g: 2)),
            (2, [2, 0.5, -0.25, 0.125], PngTransfer(a: 0.5, b: -0.25, c: 0, d: 0.5, e: 0.125, f: 0.125, g: 2)),
            (
                4, [2, 0.5, 0.25, 0.125, 0.5, 0.0625, 0.03125],
                PngTransfer(a: 0.5, b: 0.25, c: 0.125, d: 0.5, e: 0.0625, f: 0.03125, g: 2)
            ),
        ]
        for (function, parameters, expected) in cases {
            let chunks = [("iCCP", iccp(profile(curve: parametric(function, parameters))))]
            #expect(try rgb(chunks).transfer == expected)
        }
    }

    @Test func aCurveTagIsAGammaTheIdentityOrReadAsSrgb() throws {
        let cases = [
            (curve([563]), PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: 563.0 / 256)),
            (curve(), PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: 1)),
            (curve([0, 1000, 30_000, 65_535]), srgbCurve),
        ]
        for (tag, expected) in cases {
            #expect(try rgb([("iCCP", iccp(profile(curve: tag)))]).transfer == expected)
        }
    }

    @Test func aProfileThatIsNotAnRgbMatrixWithOneCurveIsPassedOver() throws {
        let cases = [
            profile(colourSpace: "GRAY"), profile(connection: "Lab "), profile(omit: "bTRC"), profile(omit: "gXYZ"),
            profile(blueCurve: curve([300])), profile(curve: parametric(5, [1])),
            profile(curve: parametric(1, [2, 0, 0.25])), profile(curve: parametric(1, [2, 0, 0])),
            profile(curve: [1, 2, 3]), profile(badOffset: true), profile(curve: parametric(0, [-2])),
            profile(curve: parametric(0, [0])), profile(columns: [Double](repeating: 0, count: 9)),
            profile(columns: [0.48, 0.5, 0.41, 0.48, 0.5, 0.41, 0.0042, 0, 0.0049]),
            // Red with no luminance.
            profile(columns: [0.0001, 0, 0, 0.5, 0.7, 0.1, 0.4641, 0.3, 0.7251]),
            // sRGB's colorants left at D65, not adapted to D50.
            profile(columns: srgbAtD65), profile(columns: displayP3D50.map { $0 * 3 }),
        ]
        for each in cases {
            // The gamma beside the profile is used instead, so a passed-over profile shows as a gamma of 1.
            #expect(try rgb([("iCCP", iccp(each)), ("gAMA", u32(100_000))]).transfer.g == 1)
        }
    }

    @Test func aProfileThatCannotBeInflatedWholeIsPassedOver() {
        let good = displayP3Profile()
        var wrongLength = good
        wrongLength[3] &+= 1
        let cases = [
            iccp(wrongLength), iccp(good) + [0], Array(iccp(good).dropLast(2)), Array("n\0\u{1}".utf8) + deflate(good),
            [UInt8](repeating: 110, count: 90), iccp(padded(good, to: 256 * 1024 + 1)), Array("n\0".utf8),
        ]
        for each in cases { #expect(colorSpace([("iCCP", each)]) == .srgb) }
    }

    @Test func aProfileAtTheCapIsRead() throws {
        _ = try rgb([("iCCP", iccp(padded(displayP3Profile(), to: 256 * 1024)))])
    }

    /// Passes by not trapping: every corrupted profile is read or passed over.
    @Test func corruptedProfilesEndInAColourSpace() {
        var random = SeededRandom(7)
        let good = displayP3Profile()
        for _ in 0..<1000 {
            var mutated = good
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                mutated[Int.random(in: mutated.indices, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            #expect(colorSpace([("iCCP", iccp(mutated))]) != nil)
        }
    }

    @Test func onlyTheFirstChunkOfAKindIsRead() {
        #expect(colorSpace([("gAMA", u32(0)), ("gAMA", u32(45_455))]) == .srgb)
    }
}
