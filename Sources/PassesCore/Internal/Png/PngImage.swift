import zlib

let rgbaBytes = 4

/// The decode behind `PngDecoder` once the header is within its caps. `nil` when malformed.
func decodePngImage(_ bytes: [UInt8], sampling: PngSampling) -> PngPixels? {
    guard let chunks = readPngChunks(bytes), let format = PngPixelFormat(bytes, chunks) else { return nil }
    var out = [UInt8](repeating: 0, count: sampling.outWidth * sampling.outHeight * rgbaBytes)
    let data = PngImageData(bytes, firstChunk: chunks.imageDataStart)
    guard readPasses(chunks.header, sampling, data, format, &out) else { return nil }
    return PngPixels(
        width: sampling.outWidth, height: sampling.outHeight, hasAlpha: format.hasAlpha,
        colorSpace: pngColorSpace(bytes, chunks), premultipliedRgba: out)
}

/// The output size, and which source pixels it keeps: the middle one of each block of divisor x divisor.
struct PngSampling {
    let divisor: Int
    let outWidth: Int
    let outHeight: Int
    private let xStart: Int
    private let yStart: Int

    init(width: Int, height: Int, maxWidthPx: Int, maxHeightPx: Int) {
        divisor = max(ceilDiv(width, maxWidthPx), ceilDiv(height, maxHeightPx))
        outWidth = max(1, width / divisor)
        outHeight = max(1, height / divisor)
        // A side shorter than the divisor keeps its last pixel.
        xStart = min(divisor / 2, width - 1)
        yStart = min(divisor / 2, height - 1)
    }

    /// The output row that source row `y` fills, or `nil`.
    func outRow(_ y: Int) -> Int? { outIndex(y, yStart, outHeight) }

    func outColumn(_ x: Int) -> Int? { outIndex(x, xStart, outWidth) }

    private func outIndex(_ source: Int, _ start: Int, _ count: Int) -> Int? {
        let offset = source - start
        guard offset >= 0, offset % divisor == 0, offset / divisor < count else { return nil }
        return offset / divisor
    }
}

/// One pass over the image: the whole of it, or one of Adam7's seven.
private struct AdamPass {
    let xStart: Int
    let yStart: Int
    let xStep: Int
    let yStep: Int
}

private let wholeImage = [AdamPass(xStart: 0, yStart: 0, xStep: 1, yStep: 1)]
private let adam7 = [
    AdamPass(xStart: 0, yStart: 0, xStep: 8, yStep: 8),
    AdamPass(xStart: 4, yStart: 0, xStep: 8, yStep: 8),
    AdamPass(xStart: 0, yStart: 4, xStep: 4, yStep: 8),
    AdamPass(xStart: 2, yStart: 0, xStep: 4, yStep: 4),
    AdamPass(xStart: 0, yStart: 2, xStep: 2, yStep: 4),
    AdamPass(xStart: 1, yStart: 0, xStep: 2, yStep: 2),
    AdamPass(xStart: 0, yStart: 1, xStep: 1, yStep: 2),
]

/// Reads every row of every pass and writes the kept pixels into `out`. False when the image data runs short.
private func readPasses(
    _ header: PngIhdr,
    _ sampling: PngSampling,
    _ data: PngImageData,
    _ format: PngPixelFormat,
    _ out: inout [UInt8]
) -> Bool {
    let filterBytes = max(1, header.bitsPerPixel / 8)
    for pass in header.interlaced ? adam7 : wholeImage {
        let width = passSide(header.width, pass.xStart, pass.xStep)
        let height = passSide(header.height, pass.yStart, pass.yStep)
        if width == 0 || height == 0 { continue }
        // Index 0 of a row holds the filter type.
        let length = 1 + ceilDiv(width * header.bitsPerPixel, 8)
        var current = [UInt8](repeating: 0, count: length)
        var previous = current
        let columns = keptColumns(sampling, pass, width)
        for row in 0..<height {
            swap(&current, &previous)
            guard data.readFully(&current), unfilter(&current, previous: previous, filterBytes: filterBytes) else {
                return false
            }
            if let outRow = sampling.outRow(pass.yStart + row * pass.yStep) {
                format.writeRow(current, columns, into: &out, rowStart: outRow * sampling.outWidth)
            }
        }
    }
    return true
}

private func passSide(_ side: Int, _ start: Int, _ step: Int) -> Int {
    side > start ? ceilDiv(side - start, step) : 0
}

private func keptColumns(_ sampling: PngSampling, _ pass: AdamPass, _ passWidth: Int) -> PngColumns {
    var pairs: [PngColumn] = []
    for column in 0..<passWidth {
        if let out = sampling.outColumn(pass.xStart + column * pass.xStep) {
            pairs.append(PngColumn(out: out, source: column))
        }
    }
    return PngColumns(pairs)
}

/// The image data across consecutive IDAT chunks, walked and inflated only as far as it is read.
private final class PngImageData {
    private let bytes: [UInt8]
    private var nextChunk: Int
    private var input = 0..<0
    private var finished = false
    private let inflater = ZlibInflater(windowBits: MAX_WBITS)

    init(_ bytes: [UInt8], firstChunk: Int) {
        self.bytes = bytes
        nextChunk = firstChunk
    }

    /// Fills `buffer`, or returns false when the stream ends first, is corrupt or asks for a dictionary.
    func readFully(_ buffer: inout [UInt8]) -> Bool {
        var filled = 0
        while filled < buffer.count {
            if finished { return false }
            // zlib is asked before it is fed, as it can hold output after taking all of its input.
            guard let step = inflate(&buffer, from: filled) else { return false }
            input = (input.lowerBound + step.consumed)..<input.upperBound
            filled += step.produced
            finished = step.finished
            if step.produced == 0 && !finished && input.isEmpty && !feed() { return false }
        }
        return true
    }

    private func feed() -> Bool {
        guard let chunk = pngChunk(bytes, at: nextChunk), chunk.type == chunkIdat else { return false }
        input = chunk.data.range
        nextChunk = chunk.end
        return true
    }

    private func inflate(_ buffer: inout [UInt8], from filled: Int) -> ZlibInflater.Step? {
        // zlib takes a mutable input pointer and only reads through it.
        bytes.withUnsafeBufferPointer { source in
            buffer.withUnsafeMutableBufferPointer { target in
                try? inflater.step(
                    UnsafeMutableBufferPointer(mutating: UnsafeBufferPointer(rebasing: source[input])),
                    into: UnsafeMutableBufferPointer(rebasing: target[filled...]))
            }
        }
    }
}

func ceilDiv(_ dividend: Int, _ divisor: Int) -> Int { (dividend - 1) / divisor + 1 }
