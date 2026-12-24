import Foundation
import zlib

/// An 8-bit RGBA PNG of `rgba` (not premultiplied), with `chunks` ahead of its image data.
func rgbaPng(_ width: Int, _ height: Int, _ rgba: [UInt8], chunks: [(String, [UInt8])] = []) -> Data {
    var rows: [UInt8] = []
    for y in 0..<height { rows += [0] + rgba[(y * width * 4)..<((y + 1) * width * 4)] }
    var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    out += pngTestChunk("IHDR", pngU32(width, height) + [8, 6, 0, 0, 0])
    for (type, data) in chunks { out += pngTestChunk(type, data) }
    return Data(out + pngTestChunk("IDAT", pngDeflate(rows)) + pngTestChunk("IEND", []))
}

/// A grid of colours, with three alphas, that spans the range.
func colourGrid(_ width: Int, _ height: Int) -> [UInt8] {
    var out: [UInt8] = []
    let alphas: [UInt8] = [255, 255, 128]
    for i in 0..<(width * height) {
        out += [UInt8(i * 37 % 256), UInt8(i * 101 % 256), UInt8(i * 59 % 256), alphas[i % 3]]
    }
    return out
}

func pngU32(_ values: Int...) -> [UInt8] {
    values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
}

func pngTestChunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
    let typed = Array(type.utf8) + data
    let crc = typed.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
    return pngU32(data.count) + typed + pngU32(Int(crc))
}

func pngDeflate(_ bytes: [UInt8]) -> [UInt8] {
    var length = compressBound(uLong(bytes.count))
    var out = [UInt8](repeating: 0, count: Int(length))
    let status = compress2(&out, &length, bytes, uLong(bytes.count), 6)
    precondition(status == Z_OK)
    return Array(out.prefix(Int(length)))
}
