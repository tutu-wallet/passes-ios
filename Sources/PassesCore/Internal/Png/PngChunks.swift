/// Where one chunk's data sits in the file.
struct PngSpan: Equatable {
    let start: Int
    let length: Int

    var range: Range<Int> { start..<(start + length) }
}

enum PngColourType: UInt8 {
    case grey = 0
    case rgb = 2
    case palette = 3
    case greyAlpha = 4
    case rgba = 6

    var channels: Int {
        switch self {
        case .grey, .palette: return 1
        case .greyAlpha: return 2
        case .rgb: return 3
        case .rgba: return 4
        }
    }

    func allows(bitDepth: Int) -> Bool {
        switch self {
        case .grey: return [1, 2, 4, 8, 16].contains(bitDepth)
        case .palette: return [1, 2, 4, 8].contains(bitDepth)
        case .rgb, .greyAlpha, .rgba: return bitDepth == 8 || bitDepth == 16
        }
    }
}

/// The IHDR fields the decode reads. The sides are already held to the side cap.
struct PngIhdr {
    let width: Int
    let height: Int
    let bitDepth: Int
    let colourType: PngColourType
    let interlaced: Bool

    var bitsPerPixel: Int { colourType.channels * bitDepth }

    /// `nil` for a colour type, bit depth, compression, filter or interlace method the format does not define.
    /// `bytes` start with the header `readPngDimensions` accepts.
    init?(_ bytes: [UInt8]) {
        let depth = Int(bytes[24])
        let compression = bytes[26]
        let filter = bytes[27]
        let interlace = bytes[28]
        guard let colourType = PngColourType(rawValue: bytes[25]), colourType.allows(bitDepth: depth),
            compression == 0, filter == 0, interlace <= 1
        else { return nil }
        width = Int(readU32BigEndian(bytes, 16))
        height = Int(readU32BigEndian(bytes, 20))
        bitDepth = depth
        self.colourType = colourType
        interlaced = interlace == 1
    }
}

/// What the decode needs from the chunks ahead of a PNG's image data, and where its first IDAT chunk starts.
struct PngChunks {
    let header: PngIhdr
    let imageDataStart: Int
    let palette: PngSpan?
    let transparency: PngSpan?
    let srgb: PngSpan?
    let gamma: PngSpan?
    let chromaticities: PngSpan?
    let profile: PngSpan?
}

/// One kept kind: its first chunk alone decides it, kept when its length is one the format sets.
private struct KeptChunk {
    let lengths: ClosedRange<Int>
    private var seen = false
    private(set) var span: PngSpan?

    init(_ lengths: ClosedRange<Int>) { self.lengths = lengths }

    mutating func offer(_ data: PngSpan) {
        if !seen && lengths.contains(data.length) { span = data }
        seen = true
    }
}

/// Walks `bytes` from the chunk after IHDR to the first IDAT chunk; other kinds are not remembered.
/// `nil` without image data or with an undefined header.
func readPngChunks(_ bytes: [UInt8]) -> PngChunks? {
    guard let header = PngIhdr(bytes) else { return nil }
    var palette = KeptChunk(3...768)
    var transparency = KeptChunk(1...256)
    var srgb = KeptChunk(1...1)
    var gamma = KeptChunk(4...4)
    var chromaticities = KeptChunk(32...32)
    var profile = KeptChunk(0...maxProfileChunkBytes)
    var offset = firstChunkOffset
    while let chunk = pngChunk(bytes, at: offset), chunk.type != chunkIend {
        if chunk.type == chunkIdat {
            return PngChunks(
                header: header, imageDataStart: offset, palette: palette.span, transparency: transparency.span,
                srgb: srgb.span, gamma: gamma.span, chromaticities: chromaticities.span, profile: profile.span)
        }
        switch chunk.type {
        case chunkType("PLTE"): palette.offer(chunk.data)
        case chunkType("tRNS"): transparency.offer(chunk.data)
        case chunkType("sRGB"): srgb.offer(chunk.data)
        case chunkType("gAMA"): gamma.offer(chunk.data)
        case chunkType("cHRM"): chromaticities.offer(chunk.data)
        case chunkType("iCCP"): profile.offer(chunk.data)
        default: break
        }
        offset = chunk.end
    }
    return nil
}

struct PngChunk {
    let type: UInt32
    let data: PngSpan

    var end: Int { data.start + data.length + 4 }
}

/// The chunk at `offset`, or `nil` when `bytes` end before its declared end. Its CRC is never read.
func pngChunk(_ bytes: [UInt8], at offset: Int) -> PngChunk? {
    let room = bytes.count - offset - chunkHeaderBytes - 4
    guard room >= 0 else { return nil }
    let length = Int(readU32BigEndian(bytes, offset))
    guard length <= room else { return nil }
    return PngChunk(
        type: UInt32(truncatingIfNeeded: readU32BigEndian(bytes, offset + 4)),
        data: PngSpan(start: offset + chunkHeaderBytes, length: length))
}

func chunkType(_ name: StaticString) -> UInt32 {
    name.withUTF8Buffer { $0.reduce(0) { $0 << 8 | UInt32($1) } }
}

let chunkIdat = chunkType("IDAT")
private let chunkIend = chunkType("IEND")
private let chunkHeaderBytes = 8
// Signature, then the IHDR chunk's length, type, 13 bytes of data and CRC.
private let firstChunkOffset = 33
