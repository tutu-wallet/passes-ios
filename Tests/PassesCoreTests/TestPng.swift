import Foundation
import zlib

/// A PNG for the decoder's tests, written here from `samples` (row by row, each channel at `bitDepth`)
/// with every filter type in turn, so that the decoder's reading can be held to them.
struct TestPng {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let adam7 = [
        (0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2),
    ]

    var width: Int
    var height: Int
    var bitDepth: Int
    var colourType: Int
    var interlaced = false
    var samples: [Int] = []
    var palette: [UInt8]?
    var transparency: [UInt8]?
    var beforeData: [(String, [UInt8])] = []
    var afterData: [(String, [UInt8])] = []
    var imageDataChunkBytes = Int.max

    var channels: Int { [0: 1, 2: 3, 3: 1, 4: 2, 6: 4][colourType] ?? 1 }

    func sample(_ x: Int, _ y: Int, _ channel: Int) -> Int { samples[(y * width + x) * channels + channel] }

    /// Random samples, each below 2 to the `bitDepth`, or below the palette's size for an index.
    static func random(
        _ width: Int, _ height: Int, _ bitDepth: Int, _ colourType: Int, interlaced: Bool = false, seed: UInt64 = 1
    ) -> TestPng {
        var random = SeededRandom(seed)
        var png = TestPng(
            width: width, height: height, bitDepth: bitDepth, colourType: colourType, interlaced: interlaced)
        let entries = colourType == 3 ? min(1 << bitDepth, 256) : 0
        let limit = colourType == 3 ? entries : 1 << bitDepth
        png.samples = (0..<(width * height * png.channels)).map { _ in Int.random(in: 0..<limit, using: &random) }
        if colourType == 3 { png.palette = (0..<(entries * 3)).map { _ in UInt8.random(in: 0...255, using: &random) } }
        return png
    }

    var header: [UInt8] {
        u32(width) + u32(height) + [UInt8(bitDepth), UInt8(colourType), 0, 0, interlaced ? 1 : 0]
    }

    var bytes: [UInt8] {
        var out = Self.signature + chunk("IHDR", header)
        for (type, data) in beforeData { out += chunk(type, data) }
        if let palette { out += chunk("PLTE", palette) }
        if let transparency { out += chunk("tRNS", transparency) }
        let data = imageData
        for start in stride(from: 0, to: data.count, by: min(imageDataChunkBytes, data.count)) {
            out += chunk("IDAT", Array(data[start..<min(data.count, start + min(imageDataChunkBytes, data.count))]))
        }
        for (type, data) in afterData { out += chunk(type, data) }
        return out + chunk("IEND", [])
    }

    var data: Data { Data(bytes) }

    /// The zlib stream of every pass's filtered rows.
    var imageData: [UInt8] { deflate(filteredRows) }

    var filteredRows: [UInt8] {
        var out: [UInt8] = []
        var rowNumber = 0
        let left = max(1, channels * bitDepth / 8)
        for (xStart, yStart, xStep, yStep) in interlaced ? Self.adam7 : [(0, 0, 1, 1)] {
            if xStart >= width || yStart >= height { continue }
            let columns = Array(stride(from: xStart, to: width, by: xStep))
            var previous: [UInt8] = []
            for y in stride(from: yStart, to: height, by: yStep) {
                let raw = packedRow(columns, y)
                if previous.isEmpty { previous = [UInt8](repeating: 0, count: raw.count) }
                let filter = rowNumber % 5
                rowNumber += 1
                out.append(UInt8(filter))
                for i in raw.indices {
                    let a = i >= left ? Int(raw[i - left]) : 0
                    let b = Int(previous[i])
                    let c = i >= left ? Int(previous[i - left]) : 0
                    out.append(raw[i] &- UInt8(truncatingIfNeeded: predictor(filter, a, b, c)))
                }
                previous = raw
            }
        }
        return out
    }

    private func predictor(_ filter: Int, _ a: Int, _ b: Int, _ c: Int) -> Int {
        switch filter {
        case 1: return a
        case 2: return b
        case 3: return (a + b) / 2
        case 4:
            let p = a + b - c
            if abs(p - a) <= abs(p - b) && abs(p - a) <= abs(p - c) { return a }
            return abs(p - b) <= abs(p - c) ? b : c
        default: return 0
        }
    }

    private func packedRow(_ columns: [Int], _ y: Int) -> [UInt8] {
        var row: [UInt8] = []
        var pending = 0
        var bits = 0
        for x in columns {
            for c in 0..<channels {
                let value = sample(x, y, c)
                if bitDepth == 16 {
                    row += [UInt8(value >> 8), UInt8(value & 0xFF)]
                } else {
                    pending = pending << bitDepth | value
                    bits += bitDepth
                    if bits == 8 {
                        row.append(UInt8(pending))
                        pending = 0
                        bits = 0
                    }
                }
            }
        }
        if bits > 0 { row.append(UInt8(pending << (8 - bits))) }
        return row
    }
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func u32(_ values: Int...) -> [UInt8] {
    values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
}

func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
    let typed = Array(type.utf8) + data
    let crc = typed.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
    return u32(data.count) + typed + u32(Int(crc))
}

func deflate(_ bytes: [UInt8]) -> [UInt8] {
    var length = compressBound(uLong(bytes.count))
    var out = [UInt8](repeating: 0, count: Int(length))
    let status = compress2(&out, &length, bytes, uLong(bytes.count), 6)
    precondition(status == Z_OK)
    return Array(out.prefix(Int(length)))
}
