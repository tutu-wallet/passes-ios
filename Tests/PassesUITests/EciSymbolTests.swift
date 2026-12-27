import CoreImage
import Foundation
import PassesCore
import Testing

@testable import PassesUI

#if os(macOS)
import Vision
#endif

/// The Aztec and PDF417 symbols of non-ASCII messages declared UTF-8.
@Suite("ECI pass barcodes", .serialized)
struct EciSymbolTests {
    private static let samples = [
        "Sørensen", "KB4471|Sørensen, Åse|Parterre 7-22", "東京 Sørensen 😀",
        "é\u{1D}\u{1E}\u{4}\r\n\tend",
    ]

    private func barcode(_ message: String, _ format: BarcodeFormat) -> Barcode {
        Barcode(format: format, message: message, messageEncoding: "utf-8")
    }

    /// `é` and then `filler`, `count` bytes of UTF-8 in all.
    private func message(bytes count: Int, filler: Character = "a") -> String {
        "é" + String(repeating: filler, count: count - 2)
    }

    private func fits(_ message: String, _ format: BarcodeFormat) -> Bool {
        PassBarcodeBytes.headedSymbol(for: barcode(message, format)) != nil
    }

    @Test(arguments: [(BarcodeFormat.aztec, 1869), (.pdf417, 1084)])
    func theLongestMessageIsDrawnAndOneByteMoreIsNot(format: BarcodeFormat, longest: Int) {
        #expect(fits(message(bytes: longest), format))
        #expect(!fits(message(bytes: longest + 1), format))
        #expect(!PassBarcodeBytes.isDrawable(barcode(message(bytes: longest + 1), format)))
        #expect(!fits(message(bytes: 4_000_000), format))
    }

    @Test(arguments: [(BarcodeFormat.aztec, 1869), (.pdf417, 1084)])
    func lengthsUpToTheLongestAreDrawn(format: BarcodeFormat, longest: Int) {
        // Every length at both ends and where the short binary shift of 31 bytes ends, then steps.
        let lengths = Set(2...80).union(stride(from: 81, to: longest, by: 17)).union(longest - 40...longest)
        for count in lengths.sorted() {
            #expect(fits(message(bytes: count), format), "\(count) bytes")
            if count % 41 == 0 {
                #expect(BarcodeRenderer.cgImage(barcode: barcode(message(bytes: count), format)) != nil)
            }
        }
        for count in longest + 1...longest + 40 {
            #expect(!fits(message(bytes: count), format), "\(count) bytes")
        }
    }

    /// DEL and an emoji give eleven ones in a row and NULs a run of zeros, so words of every size need
    /// stuffed bits. The data words are read back here, since Vision misses some symbols of long runs.
    @Test func stuffedAztecWordsHoldTheMessage() throws {
        var wordSizes: Set<Int> = []
        var stuffedOnes = 0
        var stuffedZeros = 0
        for (prefix, repeats) in [("", 1), ("a", 9), ("é", 40), ("ab", 120)] {
            let text = prefix + String(repeating: "\u{7F}\u{1F600}\0\0\0", count: repeats)
            let symbol = try #require(
                PassBarcodeBytes.headedSymbol(for: barcode(text, .aztec)) as? CIAztecCodeDescriptor)
            let layers = symbol.layerCount
            let wordSize = layers <= 2 ? 6 : layers <= 8 ? 8 : layers <= 22 ? 10 : 12
            wordSizes.insert(wordSize)
            let payload = [UInt8](symbol.errorCorrectedPayload)
            var bits: [Int] = []
            for index in 0..<symbol.dataCodewordCount {
                var word = 0
                for bit in index * wordSize..<(index + 1) * wordSize {
                    word = word << 1 | Int(payload[bit / 8] >> (7 - bit % 8) & 1)
                }
                // A word of one bit repeated and then the other holds one bit less.
                let isStuffed = word == 1 || word == (1 << wordSize) - 2
                if word == 1 { stuffedZeros += 1 }
                if word == (1 << wordSize) - 2 { stuffedOnes += 1 }
                for shift in stride(from: wordSize - 1, through: isStuffed ? 1 : 0, by: -1) {
                    bits.append(word >> shift & 1)
                }
            }
            let count = text.utf8.count
            // The ECI flag is 21 bits, the binary shift's own header 10 or 21.
            let start = 21 + (count <= 31 ? 10 : 21)
            let unstuffed = (start + 8 * count + wordSize - 1) / wordSize
            #expect(symbol.dataCodewordCount > unstuffed, "\(count) bytes")
            try #require(bits.count >= start + 8 * count)
            let read = (0..<count).map { byte in
                UInt8(bits[start + 8 * byte..<start + 8 * byte + 8].reduce(0) { $0 << 1 | $1 })
            }
            #expect(read == Array(text.utf8), "\(count) bytes")
        }
        #expect(wordSizes == [6, 8, 10, 12], "\(wordSizes)")
        #expect(stuffedOnes > 0 && stuffedZeros > 0, "\(stuffedOnes) \(stuffedZeros)")
    }

    /// Fixed patterns, read back as "Sørensen" with its header by ZXing 3.5.4. They hold where Vision
    /// reads no code.
    @Test(arguments: [(BarcodeFormat.aztec, aztecSorensen), (.pdf417, pdf417Sorensen)])
    @MainActor func theSymbolOfSorensenIsFixed(format: BarcodeFormat, rows: [String]) throws {
        let image = try #require(BarcodeRenderer.cgImage(barcode: barcode("Sørensen", format)))
        let raster = try Raster(image)
        let drawn = (0..<raster.height).map { y in
            String(
                (0..<raster.width).map { x in
                    raster.darkBox(in: .init(left: x, right: x, top: y, bottom: y)) == nil ? "." : "#"
                })
        }
        #expect(drawn == rows)
    }

    /// PDF417 keeps the shape the render floor derives from, and its quiet zone of 2 modules.
    @Test @MainActor func pdf417KeepsItsShapeAndQuietZone() throws {
        for count in [2, 9, 40, 100, 300, 700, 1000, 1084] {
            let image = try #require(
                BarcodeRenderer.cgImage(barcode: barcode(message(bytes: count), .pdf417)))
            let ratio = Double(image.width) / Double(image.height)
            #expect(ratio >= 2.7 && ratio <= 3.5, "\(count) bytes: \(image.width)x\(image.height)")
            let raster = try Raster(image)
            let ink = try #require(raster.darkBox(in: raster.bounds))
            let margins = [ink.left, image.width - 1 - ink.right, ink.top, image.height - 1 - ink.bottom]
            #expect(margins == [2, 2, 2, 2])
        }
    }

    #if os(macOS)
    // Vision reads nothing in the simulator, so the round trips run on the host.
    @Test(arguments: [BarcodeFormat.aztec, .pdf417])
    @MainActor func drawnMessagesReadBack(format: BarcodeFormat) throws {
        for sample in Self.samples {
            #expect(try readBack(sample, format) == sample)
        }
    }

    /// One length per word size in compact and full symbols, up to the longest.
    @Test @MainActor func aztecReadsBackAtEveryWordSize() throws {
        var shapes: Set<String> = []
        for count in [2, 30, 33, 60, 150, 450, 1200, 1869] {
            let text = message(bytes: count)
            let symbol = try #require(
                PassBarcodeBytes.headedSymbol(for: barcode(text, .aztec)) as? CIAztecCodeDescriptor)
            let layers = symbol.layerCount
            let wordSize = layers <= 2 ? 6 : layers <= 8 ? 8 : layers <= 22 ? 10 : 12
            shapes.insert("\(symbol.isCompact ? "compact" : "full") \(wordSize)")
            #expect(try readBack(text, .aztec) == text, "\(count) bytes")
        }
        #expect(
            shapes.isSuperset(of: ["compact 6", "compact 8", "full 8", "full 10", "full 12"]),
            "\(shapes)")
    }

    /// Each remainder of the six-byte groups, and the longest.
    @Test @MainActor func pdf417ReadsBackAtEveryRemainder() throws {
        for count in Array(12...17) + [500, 1084] {
            let text = message(bytes: count)
            #expect(try readBack(text, .pdf417) == text, "\(count) bytes")
        }
    }

    /// `?` and `@` give runs of ones and zeros long enough to need stuffed bits.
    @Test(arguments: [BarcodeFormat.aztec, .pdf417])
    @MainActor func longRunsReadBack(format: BarcodeFormat) throws {
        for filler: Character in ["a", "?", "@", "\u{7F}", "ÿ"] {
            for count in [20, 200, 500] {
                let text = "é" + String(repeating: filler, count: count)
                #expect(try readBack(text, format) == text, "\(filler) x \(count)")
            }
        }
    }

    @MainActor private func readBack(_ message: String, _ format: BarcodeFormat) throws -> String? {
        let symbol = try #require(BarcodeRenderer.cgImage(barcode: barcode(message, format)))
        let scaled = CIImage(cgImage: symbol).samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let page = CIImage(color: .white).cropped(to: scaled.extent.insetBy(dx: -80, dy: -80))
        let image = scaled.composited(over: page)
        let raster = try #require(CIContext().createCGImage(image, from: image.extent))
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: raster).perform([request])
        return request.results?.first?.payloadStringValue
    }
    #endif
}

private let aztecSorensen: [String] = [
    ".......................",
    ".......................",
    ".....#...#.#..##..#.#..",
    "....###.##...########..",
    "...###.#..###.###..#...",
    ".....##.#...#....####..",
    "....####.#.#....#.#.#..",
    "...#..#############.#..",
    "...###.#.......##.#....",
    ".....#.#.#####.#...##..",
    "..#..#.#.#...#.###..#..",
    "...##..#.#.#.#.#####...",
    "......##.#...#.##.#.#..",
    "...##..#.#####.###.##..",
    "..###.##.......##......",
    "..##...###########.##..",
    "...#.#....#.##.....#...",
    "....###.###.##.#..###..",
    "..#..##...##.###..#.#..",
    "....##..####..#.#.#.#..",
    "..##.##..#.#..##..#....",
    ".......................",
    ".......................",
]

/// Two white rows, then each row of the symbol three modules high, then two more.
private let pdf417Sorensen: [String] = {
    let white = String(repeating: ".", count: 124)
    let rows = [
        "..########.#.#.#...###.#.#..###.....####.#.##..#####.##...###...##..#.###.#.###..#####.#####.#.#.#####..#######.#...#.#..#..",
        "..########.#.#.#...####.#.#.....#...##.######.#.###..###.#...###.##...#.##.######...##.#####.#.#..##....#######.#...#.#..#..",
        "..########.#.#.#...#.#.#..####......#...##..#.###....##.##...#.####...##.#####...#.#...#.#.#.....####...#######.#...#.#..#..",
        "..########.#.#.#...#.#.#####.#####..###.#....##.####.###.#....#.###...##.#....#....##..##.#.####..#####.#######.#...#.#..#..",
        "..########.#.#.#...##.#.###......#..#.######.#.##....#.######.#.##....#.######.#.##....##.#.###...#.....#######.#...#.#..#..",
        "..########.#.#.#...#####.#.####.##..##...#####..#..#.##...#####..#..#.#.####.##.....##.####.#.#####..##.#######.#...#.#..#..",
        "..########.#.#.#...#.#..###..###....###.#...#..###...##..##...#.....#.###..##.#..##....###.#..###.#####.#######.#...#.#..#..",
        "..########.#.#.#...#####.#..#..##...####.#.##....##..#..###..######.#.###..#.####..###.##.#.######.####.#######.#...#.#..#..",
        "..########.#.#.#...######.#..##..#..#...####...#...#.##.####...#.##...###.#####...#.##.#.#..###.######..#######.#...#.#..#..",
        "..########.#.#.#...#.#...##.....##..#.#..#....#......#....#.....#.#...###.##.#.....##..#.#...##....##...#######.#...#.#..#..",
        "..########.#.#.#...##.#..###.....#..##...#.###...#...##.#####..#.####.##.####.#.#####..##.#..###..#.....#######.#...#.#..#..",
    ]
    return [white, white] + rows.flatMap { [$0, $0, $0] } + [white, white]
}()
