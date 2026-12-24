// Row writers for the 8-bit layouts most pass images use, byte for byte what the general path writes.
// `writeRow` has checked the row and the output against `PngColumns`' maxima.

struct PngColumn {
    let out: Int
    let source: Int
}

/// The kept pixels of one pass's rows: output column and pass column of each.
struct PngColumns {
    let pairs: [PngColumn]
    let maxOut: Int
    let maxSource: Int

    init(_ pairs: [PngColumn]) {
        self.pairs = pairs
        maxOut = pairs.map(\.out).max() ?? -1
        maxSource = pairs.map(\.source).max() ?? -1
    }
}

func writeRgba8Row(
    _ row: UnsafeBufferPointer<UInt8>,
    _ columns: PngColumns,
    _ out: UnsafeMutableBufferPointer<UInt8>,
    _ rowStart: Int
) {
    for column in columns.pairs {
        let source = 1 + column.source * 4
        let target = (rowStart + column.out) * 4
        let alpha = row[source + 3]
        if alpha == 255 {
            out[target] = row[source]
            out[target + 1] = row[source + 1]
            out[target + 2] = row[source + 2]
        } else {
            let a = Int(alpha)
            out[target] = UInt8(truncatingIfNeeded: mulDiv255Round(Int(row[source]), a))
            out[target + 1] = UInt8(truncatingIfNeeded: mulDiv255Round(Int(row[source + 1]), a))
            out[target + 2] = UInt8(truncatingIfNeeded: mulDiv255Round(Int(row[source + 2]), a))
        }
        out[target + 3] = alpha
    }
}

/// For an RGB image without a transparent colour: every pixel is opaque.
func writeRgb8Row(
    _ row: UnsafeBufferPointer<UInt8>,
    _ columns: PngColumns,
    _ out: UnsafeMutableBufferPointer<UInt8>,
    _ rowStart: Int
) {
    for column in columns.pairs {
        let source = 1 + column.source * 3
        let target = (rowStart + column.out) * 4
        out[target] = row[source]
        out[target + 1] = row[source + 1]
        out[target + 2] = row[source + 2]
        out[target + 3] = 255
    }
}

/// For a grey image without a transparent grey: every pixel is opaque.
func writeGrey8Row(
    _ row: UnsafeBufferPointer<UInt8>,
    _ columns: PngColumns,
    _ out: UnsafeMutableBufferPointer<UInt8>,
    _ rowStart: Int
) {
    for column in columns.pairs {
        let grey = row[1 + column.source]
        let target = (rowStart + column.out) * 4
        out[target] = grey
        out[target + 1] = grey
        out[target + 2] = grey
        out[target + 3] = 255
    }
}

/// `palette` holds premultiplied RGBA for each of 256 indices.
func writePalette8Row(
    _ row: UnsafeBufferPointer<UInt8>,
    _ columns: PngColumns,
    _ out: UnsafeMutableBufferPointer<UInt8>,
    _ rowStart: Int,
    _ palette: [UInt8]
) {
    precondition(palette.count == 1024)
    palette.withUnsafeBufferPointer { palette in
        for column in columns.pairs {
            let entry = Int(row[1 + column.source]) * 4
            let target = (rowStart + column.out) * 4
            out[target] = palette[entry]
            out[target + 1] = palette[entry + 1]
            out[target + 2] = palette[entry + 2]
            out[target + 3] = palette[entry + 3]
        }
    }
}
