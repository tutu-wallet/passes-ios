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

    private struct AztecWords {
        var shape = ""
        var wordSize = 0
        var count = 0
        var stuffedOnes = 0
        var stuffedZeros = 0
    }

    /// Reads `message` back from the data words of its Aztec symbol, as Vision misses some long ones.
    @discardableResult private func expectAztecHolds(_ message: String) throws -> AztecWords {
        let symbol = try #require(
            PassBarcodeBytes.headedSymbol(for: barcode(message, .aztec)) as? CIAztecCodeDescriptor)
        let layers = symbol.layerCount
        let size = layers <= 2 ? 6 : layers <= 8 ? 8 : layers <= 22 ? 10 : 12
        var found = AztecWords(
            shape: "\(symbol.isCompact ? "compact" : "full") \(size)", wordSize: size,
            count: symbol.dataCodewordCount)
        let payload = [UInt8](symbol.errorCorrectedPayload)
        var bits: [Int] = []
        for index in 0..<symbol.dataCodewordCount {
            var word = 0
            for bit in index * size..<(index + 1) * size {
                word = word << 1 | Int(payload[bit / 8] >> (7 - bit % 8) & 1)
            }
            // A word of one bit repeated and then the other holds one bit less.
            let isStuffed = word == 1 || word == (1 << size) - 2
            if word == 1 { found.stuffedZeros += 1 }
            if word == (1 << size) - 2 { found.stuffedOnes += 1 }
            for shift in stride(from: size - 1, through: isStuffed ? 1 : 0, by: -1) {
                bits.append(word >> shift & 1)
            }
        }
        func value(_ start: Int, _ width: Int) -> Int {
            bits[start..<start + width].reduce(0) { $0 << 1 | $1 }
        }
        let count = message.utf8.count
        // The ECI flag is 21 bits, the binary shift's own header 10 or 21.
        let start = 21 + (count <= 31 ? 10 : 21)
        try #require(bits.count >= start + 8 * count)
        // Punctuation shift, FLG of two digits, "26", then binary shift and the length.
        #expect(value(0, 21) == 0b00000_00000_010_0100_1000)
        #expect(value(21, 5) == 31)
        #expect(count <= 31 ? value(26, 5) == count : value(26, 5) == 0 && value(31, 11) == count - 31)
        let read = (0..<count).map { UInt8(value(start + 8 * $0, 8)) }
        #expect(read == Array(message.utf8), "\(count) bytes")
        return found
    }

    /// The same from a PDF417 symbol's codewords.
    private func expectPdf417Holds(_ message: String) throws {
        let symbol = try #require(
            PassBarcodeBytes.headedSymbol(for: barcode(message, .pdf417)) as? CIPDF417CodeDescriptor)
        let payload = [UInt8](symbol.errorCorrectedPayload)
        let words = stride(from: 0, to: payload.count, by: 2).map {
            Int(payload[$0]) | Int(payload[$0 + 1]) << 8
        }
        let count = message.utf8.count
        try #require(words.count >= 4 + count / 6 * 5 + count % 6)
        #expect(Array(words[1...3]) == [927, 26, count % 6 == 0 ? 924 : 901])
        var read: [UInt8] = []
        var index = 4
        for _ in 0..<count / 6 {
            let group = words[index..<index + 5].reduce(UInt64(0)) { $0 * 900 + UInt64($1) }
            read += (0..<6).map { UInt8(group >> (40 - 8 * $0) & 0xFF) }
            index += 5
        }
        read += words[index..<index + count % 6].map { UInt8($0) }
        #expect(read == Array(message.utf8), "\(count) bytes")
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

    /// One length per word size in compact and full symbols, up to the longest.
    @Test func aztecWordsHoldTheMessageAtEveryWordSize() throws {
        var shapes: Set<String> = []
        for count in [2, 30, 33, 60, 150, 450, 1200, 1869] {
            shapes.insert(try expectAztecHolds(message(bytes: count)).shape)
        }
        #expect(
            shapes.isSuperset(of: ["compact 6", "compact 8", "full 8", "full 10", "full 12"]),
            "\(shapes)")
    }

    /// Each remainder of the six-byte groups, and the longest.
    @Test func pdf417WordsHoldTheMessageAtEveryRemainder() throws {
        for count in Array(12...17) + [500, 1084] {
            try expectPdf417Holds(message(bytes: count))
        }
    }

    @Test func longRunsAreHeld() throws {
        for filler: Character in ["a", "?", "@", "\u{7F}", "ÿ"] {
            for count in [20, 200, 500] {
                let text = "é" + String(repeating: filler, count: count)
                try expectAztecHolds(text)
                try expectPdf417Holds(text)
            }
        }
    }

    /// DEL and an emoji give eleven ones in a row and NULs a run of zeros, so words of every size need
    /// stuffed bits.
    @Test func stuffedAztecWordsHoldTheMessage() throws {
        var wordSizes: Set<Int> = []
        var stuffedOnes = 0
        var stuffedZeros = 0
        for (prefix, repeats) in [("", 1), ("a", 9), ("é", 40), ("ab", 120)] {
            let text = prefix + String(repeating: "\u{7F}\u{1F600}\0\0\0", count: repeats)
            let found = try expectAztecHolds(text)
            wordSizes.insert(found.wordSize)
            stuffedOnes += found.stuffedOnes
            stuffedZeros += found.stuffedZeros
            let count = text.utf8.count
            let unstuffedBits = 21 + (count <= 31 ? 10 : 21) + 8 * count
            #expect(found.count > (unstuffedBits + found.wordSize - 1) / found.wordSize, "\(count) bytes")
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

    /// Short ordinary messages only: which long symbols Vision reads differs from machine to machine.
    @Test(arguments: [BarcodeFormat.aztec, .pdf417])
    @MainActor func shortLengthsReadBack(format: BarcodeFormat) throws {
        for count in [2, 12, 13, 14, 15, 16, 17, 30, 33, 60, 150] {
            let text = message(bytes: count)
            #expect(try readBack(text, format) == text, "\(count) bytes")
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
