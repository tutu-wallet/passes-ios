/// Turns the kept pixels of an unfiltered row into 8-bit premultiplied RGBA, by colour type and bit depth.
struct PngPixelFormat {
    private let colourType: PngColourType
    private let depth: Int
    /// Premultiplied RGBA for each of 256 indices; an index past the palette is opaque black.
    private let palette: [UInt8]
    /// The raw sample, or samples packed 16 bits apart, that tRNS makes transparent.
    private let transparentKey: UInt64?
    let hasAlpha: Bool

    /// `nil` when a palette image has no well-formed palette.
    init?(_ bytes: [UInt8], _ chunks: PngChunks) {
        let type = chunks.header.colourType
        let entries = chunks.palette.flatMap { $0.length % 3 == 0 ? $0 : nil }
        if type == .palette && entries == nil { return nil }
        let transparency = chunks.transparency.map { Array(bytes[$0.range]) }
        colourType = type
        depth = chunks.header.bitDepth
        palette = pngPalette(bytes, entries, alphas: transparency ?? [])
        transparentKey = pngTransparentKey(type, transparency)
        hasAlpha = type == .greyAlpha || type == .rgba || transparency != nil
    }

    /// Writes each kept pixel of `row`, whose byte 0 is the filter type, into the output row at `rowStart`.
    func writeRow(_ row: [UInt8], _ columns: PngColumns, into out: inout [UInt8], rowStart: Int) {
        precondition(row.count >= 1 + ceilDiv((columns.maxSource + 1) * colourType.channels * depth, 8))
        precondition(rowStart >= 0 && (rowStart + columns.maxOut + 1) * rgbaBytes <= out.count)
        let opaque8 = depth == 8 && transparentKey == nil
        row.withUnsafeBufferPointer { row in
            out.withUnsafeMutableBufferPointer { out in
                switch colourType {
                case .rgba where depth == 8: writeRgba8Row(row, columns, out, rowStart)
                case .palette where depth == 8: writePalette8Row(row, columns, out, rowStart, palette)
                case .rgb where opaque8: writeRgb8Row(row, columns, out, rowStart)
                case .grey where opaque8: writeGrey8Row(row, columns, out, rowStart)
                default:
                    for column in columns.pairs {
                        write(row, column.source, out, (rowStart + column.out) * rgbaBytes)
                    }
                }
            }
        }
    }

    private func write(
        _ row: UnsafeBufferPointer<UInt8>,
        _ column: Int,
        _ out: UnsafeMutableBufferPointer<UInt8>,
        _ at: Int
    ) {
        switch colourType {
        case .grey:
            let raw = sample(row, column)
            let grey = to8(raw)
            putPremultiplied(out, at, (grey, grey, grey), UInt64(raw) == transparentKey ? 0 : 255)
        case .rgb:
            let first = column * 3
            let red = sample(row, first)
            let green = sample(row, first + 1)
            let blue = sample(row, first + 2)
            let alpha = packedSamples(red, green, blue) == transparentKey ? 0 : 255
            putPremultiplied(out, at, (to8(red), to8(green), to8(blue)), alpha)
        case .palette:
            let entry = sample(row, column) * rgbaBytes
            for i in 0..<rgbaBytes { out[at + i] = palette[entry + i] }
        case .greyAlpha:
            let grey = to8(sample(row, column * 2))
            putPremultiplied(out, at, (grey, grey, grey), to8(sample(row, column * 2 + 1)))
        case .rgba:
            let first = column * 4
            let colour = (to8(sample(row, first)), to8(sample(row, first + 1)), to8(sample(row, first + 2)))
            putPremultiplied(out, at, colour, to8(sample(row, first + 3)))
        }
    }

    /// The `index`th sample of `row`, at the image's bit depth.
    private func sample(_ row: UnsafeBufferPointer<UInt8>, _ index: Int) -> Int {
        switch depth {
        case 16: return Int(row[1 + index * 2]) << 8 | Int(row[2 + index * 2])
        case 8: return Int(row[1 + index])
        default:
            let bit = index * depth
            return Int(row[1 + bit / 8]) >> (8 - depth - bit % 8) & ((1 << depth) - 1)
        }
    }

    private func to8(_ raw: Int) -> Int {
        switch depth {
        case 16: return (raw * 255 + 32_767) / 65_535
        case 8: return raw
        default: return raw * 255 / ((1 << depth) - 1)
        }
    }
}

private func pngPalette(_ bytes: [UInt8], _ entries: PngSpan?, alphas: [UInt8]) -> [UInt8] {
    var rgba = [UInt8](repeating: 0, count: 256 * rgbaBytes)
    for index in 0..<256 { rgba[index * rgbaBytes + 3] = 255 }
    guard let entries else { return rgba }
    rgba.withUnsafeMutableBufferPointer { out in
        for index in 0..<min(entries.length / 3, 256) {
            let start = entries.start + index * 3
            let alpha = index < alphas.count ? Int(alphas[index]) : 255
            let colour = (Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2]))
            putPremultiplied(out, index * rgbaBytes, colour, alpha)
        }
    }
    return rgba
}

/// The tRNS key of a grey or RGB image, read whole at 16 bits a sample; `nil` for none or a wrong length.
private func pngTransparentKey(_ type: PngColourType, _ transparency: [UInt8]?) -> UInt64? {
    guard let transparency else { return nil }
    let value = { (at: Int) in Int(transparency[at]) << 8 | Int(transparency[at + 1]) }
    if type == .grey && transparency.count == 2 { return UInt64(value(0)) }
    if type == .rgb && transparency.count == 6 { return packedSamples(value(0), value(2), value(4)) }
    return nil
}

private func packedSamples(_ red: Int, _ green: Int, _ blue: Int) -> UInt64 {
    UInt64(red) << 32 | UInt64(green) << 16 | UInt64(blue)
}

/// Writes the colour premultiplied by `alpha`, then `alpha`.
private func putPremultiplied(
    _ out: UnsafeMutableBufferPointer<UInt8>,
    _ at: Int,
    _ colour: (red: Int, green: Int, blue: Int),
    _ alpha: Int
) {
    out[at] = UInt8(truncatingIfNeeded: mulDiv255Round(colour.red, alpha))
    out[at + 1] = UInt8(truncatingIfNeeded: mulDiv255Round(colour.green, alpha))
    out[at + 2] = UInt8(truncatingIfNeeded: mulDiv255Round(colour.blue, alpha))
    out[at + 3] = UInt8(truncatingIfNeeded: alpha)
}

@inline(__always)
func mulDiv255Round(_ value: Int, _ alpha: Int) -> Int {
    let product = value &* alpha &+ 128
    return (product &+ (product >> 8)) >> 8
}
