import Foundation

/// The sides an IHDR chunk declares: unsigned 32-bit values, widened so that the high bit does not
/// read as a sign.
internal struct PngDimensions: Equatable {
    let width: Int64
    let height: Int64

    /// Divided rather than multiplied, which cannot overflow.
    func exceeds(pixelCount: Int) -> Bool { width > Int64(pixelCount) / height }
}

/// Whether these bytes may be a pass image: a PNG header declaring at most `maxPixelCount` pixels.
package func isKeptPassImage(_ bytes: Data, maxPixelCount: Int) -> Bool {
    guard let dimensions = readPngDimensions([UInt8](bytes.prefix(pngHeaderLength))) else { return false }
    return !dimensions.exceeds(pixelCount: maxPixelCount)
}

/// The sides a pass image's header declares, so that a slot can take its shape before the decode.
package func pngPixelSize(_ bytes: Data) -> (width: Int64, height: Int64)? {
    readPngDimensions([UInt8](bytes.prefix(pngHeaderLength))).map { ($0.width, $0.height) }
}

/// Reads the PNG signature and a 13-byte IHDR chunk from the first 29 bytes, decoding nothing.
/// `nil` for bytes that do not start with both, or that declare a zero side.
internal func readPngDimensions(_ bytes: [UInt8]) -> PngDimensions? {
    let startsAsPng =
        bytes.count >= pngHeaderLength && bytes.starts(with: pngSignature)
        && bytes[pngSignature.count..<ihdrWidthOffset].elementsEqual(ihdrStart)
    guard startsAsPng else { return nil }
    let width = readU32BigEndian(bytes, ihdrWidthOffset)
    let height = readU32BigEndian(bytes, ihdrHeightOffset)
    return (width == 0 || height == 0) ? nil : PngDimensions(width: width, height: height)
}

/// The unsigned 32-bit value at `off`; the caller has checked that four bytes are there.
func readU32BigEndian(_ b: [UInt8], _ off: Int) -> Int64 {
    let b0 = Int64(b[off]) & 0xFF
    let b1 = Int64(b[off + 1]) & 0xFF
    let b2 = Int64(b[off + 2]) & 0xFF
    let b3 = Int64(b[off + 3]) & 0xFF
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

private let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
// The chunk's length, always 13, then its type.
private let ihdrStart: [UInt8] = [0, 0, 0, 13] + Array("IHDR".utf8)
private let ihdrWidthOffset = 16
private let ihdrHeightOffset = 20
let pngHeaderLength = 29
