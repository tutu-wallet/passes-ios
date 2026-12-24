import Foundation
import Testing

@testable import PassesCore

private let ceiling = 4096 * 4096
private let depths = [(0, [1, 2, 4, 8, 16]), (2, [8, 16]), (3, [1, 2, 4, 8]), (4, [8, 16]), (6, [8, 16])]

private func result(_ bytes: [UInt8], _ maxWidth: Int = 4096, _ maxHeight: Int = 4096) -> PngDecodeResult {
    PngDecoder.decode(Data(bytes), maxWidthPx: maxWidth, maxHeightPx: maxHeight, maxSourcePixels: ceiling)
}

private func decoded(_ bytes: [UInt8], _ maxWidth: Int = 4096, _ maxHeight: Int = 4096) throws -> PngPixels {
    guard case .decoded(let pixels) = result(bytes, maxWidth, maxHeight) else {
        Issue.record("refused: \(result(bytes, maxWidth, maxHeight))")
        throw CancellationError()
    }
    return pixels
}

private func refusal(_ bytes: [UInt8]) -> PngRefusal? {
    guard case .refused(let reason) = result(bytes, 1920, 1920) else { return nil }
    return reason
}

/// Premultiplied RGBA from the samples, by the format's rules alone.
private func expectedRgba(_ png: TestPng) -> [UInt8] {
    var out: [UInt8] = []
    for y in 0..<png.height {
        for x in 0..<png.width {
            let to8 = { (channel: Int) -> Int in
                let v = png.sample(x, y, channel)
                switch png.bitDepth {
                case 16: return Int((Double(v) * 255 / 65_535).rounded())
                case 8: return v
                default: return v * 255 / ((1 << png.bitDepth) - 1)
                }
            }
            let rgba: [Int]
            switch png.colourType {
            case 0: rgba = [to8(0), to8(0), to8(0), 255]
            case 2: rgba = [to8(0), to8(1), to8(2), 255]
            case 3:
                let i = png.sample(x, y, 0) * 3
                rgba = (0..<3).map { Int(png.palette?[i + $0] ?? 0) } + [255]
            case 4: rgba = [to8(0), to8(0), to8(0), to8(1)]
            default: rgba = [to8(0), to8(1), to8(2), to8(3)]
            }
            out += rgba[0..<3].map { UInt8(($0 * rgba[3] + 127) / 255) } + [UInt8(rgba[3])]
        }
    }
    return out
}

/// An all-black greyscale PNG, so that a 16 MP one costs a few kilobytes.
private func zeroPng(_ width: Int, _ height: Int, interlaced: Bool = false) -> [UInt8] {
    var rows = 0
    for (x, y, xStep, yStep) in interlaced ? TestPng.adam7 : [(0, 0, 1, 1)] where width > x {
        let columns = (width - x + xStep - 1) / xStep
        rows += (columns + 1) * (max(0, height - y + yStep - 1) / yStep)
    }
    let header = TestPng(width: width, height: height, bitDepth: 8, colourType: 0, interlaced: interlaced).header
    return TestPng.signature + chunk("IHDR", header) + chunk("IDAT", deflate([UInt8](repeating: 0, count: rows)))
}

/// `png`'s signature, header and palette, then `body`, then IEND unless `end` is false.
private func withBody(_ png: TestPng, end: Bool = true, _ body: [UInt8]) -> [UInt8] {
    let palette = png.palette.map { chunk("PLTE", $0) } ?? []
    return TestPng.signature + chunk("IHDR", png.header) + palette + body + (end ? chunk("IEND", []) : [])
}

/// A signature and an IHDR chunk cut before its CRC: all the header check reads.
private func headerOnly(_ width: Int, _ height: Int) -> [UInt8] {
    Array(
        (TestPng.signature
            + chunk("IHDR", TestPng(width: width, height: height, bitDepth: 8, colourType: 0).header))
            .prefix(29))
}

@Suite("PngDecoder")
struct PngDecoderTests {
    @Test(arguments: [false, true])
    func everyColourTypeAndBitDepthDecodesToItsSamples(interlaced: Bool) throws {
        var seed: UInt64 = 0
        for (colourType, bitDepths) in depths {
            for bitDepth in bitDepths {
                for (width, height) in [(1, 1), (13, 11), (33, 7), (3, 17)] {
                    seed += 1
                    let png = TestPng.random(width, height, bitDepth, colourType, interlaced: interlaced, seed: seed)
                    let pixels = try decoded(png.bytes)
                    let same = pixels.premultipliedRgba == expectedRgba(png)
                    #expect(
                        pixels.width == width && pixels.height == height && same,
                        "type \(colourType) depth \(bitDepth) \(width)x\(height)")
                }
            }
        }
    }

    @Test func imageDataSplitIntoOneByteAndEmptyChunksDecodes() throws {
        var png = TestPng.random(13, 11, 8, 6, interlaced: true, seed: 7)
        png.imageDataChunkBytes = 1
        let split = try decoded(png.bytes).premultipliedRgba == expectedRgba(png)
        #expect(split)

        let data = png.imageData
        let body = chunk("IDAT", []) + chunk("IDAT", Array(data[..<4])) + chunk("IDAT", [])
        let skipped =
            try decoded(withBody(png, body + chunk("IDAT", Array(data[4...])))).premultipliedRgba == expectedRgba(png)
        #expect(skipped)
    }

    @Test func aKeyInTransparencyClearsThatColourOnly() throws {
        for (bitDepth, key) in [(2, 2), (8, 77), (16, 40_000)] {
            var png = TestPng(width: 4, height: 1, bitDepth: bitDepth, colourType: 0)
            png.samples = [key, key + 1, 0, key]
            png.transparency = Array(u32(key).suffix(2))
            let pixels = try decoded(png.bytes)
            #expect(pixels.hasAlpha)
            #expect(alphas(pixels) == [0, 255, 255, 0])
        }
        for (bitDepth, key) in [(8, [10, 20, 30]), (16, [1000, 2000, 3000])] {
            var png = TestPng(width: 3, height: 1, bitDepth: bitDepth, colourType: 2)
            png.samples = key + [key[0], key[1], key[2] + 1] + key
            png.transparency = key.flatMap { Array(u32($0).suffix(2)) }
            #expect(alphas(try decoded(png.bytes)) == [0, 255, 0])
        }
    }

    @Test func paletteTransparencyCoversItsEntriesAndAnIndexPastThePaletteIsBlack() throws {
        var png = TestPng(width: 3, height: 1, bitDepth: 8, colourType: 3)
        png.samples = [0, 1, 2]
        png.palette = [10, 20, 30, 40, 50, 60, 70, 80, 90]
        png.transparency = [0, 128]
        let pixels = try decoded(png.bytes)
        #expect(pixels.hasAlpha)
        #expect(pixels.premultipliedRgba == [0, 0, 0, 0, 20, 25, 30, 128, 70, 80, 90, 255])

        var past = TestPng(width: 2, height: 1, bitDepth: 8, colourType: 3)
        past.samples = [0, 200]
        past.palette = [1, 2, 3]
        #expect(try decoded(past.bytes).premultipliedRgba == [1, 2, 3, 255, 0, 0, 0, 255])
    }

    @Test func onlyTheColourTypesWithAlphaHaveIt() throws {
        for (colourType, hasAlpha) in [(2, false), (0, false), (6, true), (4, true)] {
            #expect(try decoded(TestPng.random(4, 4, 8, colourType).bytes).hasAlpha == hasAlpha)
        }
    }

    @Test(arguments: [false, true])
    func aLargerSourceKeepsTheMiddlePixelOfEachBlock(interlaced: Bool) throws {
        let png = TestPng.random(37, 23, 8, 6, interlaced: interlaced, seed: 11)
        let pixels = try decoded(png.bytes, 10, 10)
        // Divided by 4 to fit: 9 x 5, from source pixels 2, 6, 10 and on.
        #expect(pixels.width == 9 && pixels.height == 5)
        let full = expectedRgba(png)
        var kept: [UInt8] = []
        for y in 0..<5 {
            for x in 0..<9 {
                let at = ((2 + y * 4) * png.width + 2 + x * 4) * 4
                kept += full[at..<(at + 4)]
            }
        }
        let same = pixels.premultipliedRgba == kept
        #expect(same)
    }

    @Test(arguments: [false, true])
    func aSideShorterThanTheDivisorStillFillsEveryPixel(interlaced: Bool) throws {
        for (width, height) in [(1, 1920), (1920, 1), (3, 1920), (1920, 3)] {
            let pixels = try decoded(zeroPng(width, height, interlaced: interlaced), 100, 100)
            #expect(pixels.width == max(1, width / 20) && pixels.height == max(1, height / 20))
            #expect(alphas(pixels).allSatisfy { $0 == 255 })
        }
    }

    @Test func theOutputSizeIsTheSourceOverTheSmallestWholeDivisor() throws {
        let cases = [
            ((2000, 100), (1920, 1920), (1000, 50)), ((360, 220), (1920, 1920), (360, 220)),
            ((1000, 500), (200, 300), (200, 100)), ((4000, 1), (1920, 1920), (1333, 1)), ((1, 1), (1, 1), (1, 1)),
            ((65_535, 2), (1920, 1920), (1872, 1)), ((5, 7), (Int.max, Int.max), (5, 7)),
        ]
        for (source, box, out) in cases {
            let pixels = try decoded(zeroPng(source.0, source.1), box.0, box.1)
            #expect((pixels.width, pixels.height) == out)
        }
    }

    @Test(arguments: [false, true])
    func aSourceAtTheCeilingDecodesIntoTheBox(interlaced: Bool) throws {
        let pixels = try decoded(zeroPng(4096, 4096, interlaced: interlaced), 1920, 1920)
        #expect(pixels.width == 1365 && pixels.height == 1365)
    }

    @Test func bytesThatAreNotAPngAreRefused() {
        let png = TestPng.random(2, 2, 8, 2).bytes
        let others: [[UInt8]] = [
            [0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 64),
            Array("GIF89a".utf8) + [UInt8](repeating: 0, count: 64),
            Array("RIFF\0\0\0\0WEBPVP8 ".utf8), [UInt8](repeating: 0, count: 64), [], Array(png.prefix(28)),
        ]
        for bytes in others { #expect(refusal(bytes) == .notPng) }
    }

    @Test func aSourceOverTheCeilingOrTheSideCapIsRefusedFromItsHeader() {
        for (width, height) in [(4097, 4096), (-1, -1), (65_536, 1), (1, 65_536)] {
            #expect(refusal(headerOnly(width, height)) == .exceedsArea)
        }
        #expect(PngDecoder.maxSidePx == 65_535)
        let huge = PngDecoder.decode(
            Data(headerOnly(65_535, 65_535)), maxWidthPx: 65_535, maxHeightPx: 65_535, maxSourcePixels: Int.max)
        guard case .refused(.exceedsArea) = huge else {
            Issue.record("an output too large was not refused")
            return
        }
    }

    @Test func chunksOfOtherKindsAreSkipped() throws {
        let plain = TestPng.random(6, 6, 8, 6, seed: 4)
        let text = Array("k\0\0".utf8) + deflate([UInt8](repeating: 97, count: 1 << 16))
        var png = plain
        png.beforeData = [("zTXt", text), ("tEXt", [1, 2]), ("eXIf", [3]), ("acTL", [UInt8](repeating: 0, count: 8))]
        png.beforeData += (0..<10_000).map { ("x\($0 % 10)yZ", []) }
        png.afterData = [("tEXt", [1])]
        let same = try decoded(png.bytes).premultipliedRgba == expectedRgba(plain)
        #expect(same)
    }

    @Test func aHeaderTheFormatDoesNotDefineIsMalformed() {
        let undefined: [[UInt8]] = [
            [3, 0, 0, 0, 0], [8, 5, 0, 0, 0], [16, 3, 0, 0, 0], [4, 2, 0, 0, 0], [8, 2, 1, 0, 0], [8, 2, 0, 1, 0],
            [8, 2, 0, 0, 2],
        ]
        for fields in undefined {
            var bytes = TestPng.random(2, 2, 8, 2).bytes
            bytes.replaceSubrange(24..<29, with: fields)
            #expect(refusal(bytes) == .malformed)
        }
    }

    @Test func aPaletteImageWithoutAWholePaletteIsMalformed() {
        var png = TestPng(width: 2, height: 1, bitDepth: 8, colourType: 3)
        png.samples = [0, 0]
        #expect(refusal(png.bytes) == .malformed)
        png.palette = [0, 0, 0, 0]
        #expect(refusal(png.bytes) == .malformed)
    }

    @Test func brokenImageDataIsMalformed() {
        let png = TestPng.random(8, 8, 8, 6)
        var rows = png.filteredRows
        let short = withBody(png, chunk("IDAT", deflate(Array(rows.dropLast()))))
        rows[0] = 5
        let filter = withBody(png, chunk("IDAT", deflate(rows)))
        var corrupt = png.imageData
        corrupt[1] = 0
        // A zlib header with FDICT set, then a dictionary id.
        let dictionary: [UInt8] = [0x78, 0xBB, 0, 0, 0, 1] + png.imageData[2..<10]
        let cut = Array(png.bytes.dropLast(30))
        for bytes in [
            short, filter, cut, withBody(png, []), withBody(png, chunk("IDAT", corrupt)),
            withBody(png, chunk("IDAT", dictionary)),
            Array(png.bytes.prefix(33)) + u32(100) + Array("tEXt".utf8) + [UInt8](repeating: 0, count: 10),
            Array(png.bytes.prefix(33)) + u32(-1) + Array("IDAT".utf8) + [UInt8](repeating: 0, count: 10),
            headerOnly(8, 8),
        ] {
            #expect(refusal(bytes) == .malformed)
        }
    }

    @Test func nothingAfterTheImageDataTheImageNeedsIsRead() throws {
        let png = TestPng.random(5, 5, 8, 6, seed: 2)
        let open = withBody(png, end: false, chunk("IDAT", png.imageData))
        let longer = withBody(png, chunk("IDAT", deflate(png.filteredRows + [UInt8](repeating: 0, count: 1 << 20))))
        for bytes in [open, open + [0x7F, 0, 0, 0] + Array("tEXt".utf8), png.bytes + [1, 2, 3], longer] {
            let same = try decoded(bytes).premultipliedRgba == expectedRgba(png)
            #expect(same)
        }
    }

    /// Passes by not trapping: each cut and each corruption ends in pixels or a refusal.
    @Test func everyCutAndCorruptedFileEndsInAResult() {
        var profiled = TestPng.random(5, 5, 8, 2, seed: 8)
        profiled.beforeData = [("gAMA", u32(45_455)), ("cHRM", [UInt8](repeating: 1, count: 32))]
        let sources = [
            TestPng.random(13, 11, 4, 3, interlaced: true).bytes, TestPng.random(9, 7, 16, 6, seed: 2).bytes,
            TestPng.random(17, 3, 1, 0, interlaced: true, seed: 3).bytes, profiled.bytes,
        ]
        for length in 0...sources[0].count { _ = result(Array(sources[0].prefix(length))) }
        var random = SeededRandom(42)
        for i in 0..<3000 {
            var bytes = sources[i % sources.count]
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                bytes[Int.random(in: bytes.indices, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            _ = result(bytes, 8, 8)
        }
    }

    @Test func premultiplyingRoundsToTheNearestValue() {
        var wrong = 0
        for value in 0...255 {
            for alpha in 0...255 where mulDiv255Round(value, alpha) != (value * alpha + 127) / 255 { wrong += 1 }
        }
        #expect(wrong == 0)
    }

    private func alphas(_ pixels: PngPixels) -> [UInt8] {
        stride(from: 3, to: pixels.premultipliedRgba.count, by: 4).map { pixels.premultipliedRgba[$0] }
    }
}
