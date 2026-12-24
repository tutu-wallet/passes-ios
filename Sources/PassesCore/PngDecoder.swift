import Foundation

/// A PNG decoder written in Swift, so that no platform image codec reads the bytes. Every input ends
/// in pixels or a `PngRefusal`. The system zlib inflates the data.
package enum PngDecoder {
    /// The longest side decoded. A longer one is refused as `.exceedsArea`, which bounds a row's buffer.
    package static let maxSidePx = 65_535

    /// Decodes `bytes` at their size divided by the smallest whole number that fits `maxWidthPx` x
    /// `maxHeightPx`, keeping the middle pixel of each block. Size refusals are decided from the header.
    package static func decode(
        _ bytes: Data,
        maxWidthPx: Int,
        maxHeightPx: Int,
        maxSourcePixels: Int
    ) -> PngDecodeResult {
        precondition(maxWidthPx > 0 && maxHeightPx > 0, "The box must be positive")
        guard let size = readPngDimensions([UInt8](bytes.prefix(pngHeaderLength))) else { return .refused(.notPng) }
        guard size.width <= maxSidePx, size.height <= maxSidePx, !size.exceeds(pixelCount: maxSourcePixels) else {
            return .refused(.exceedsArea)
        }
        let output = PngSampling(
            width: Int(size.width), height: Int(size.height), maxWidthPx: maxWidthPx, maxHeightPx: maxHeightPx)
        guard output.outWidth * output.outHeight * rgbaBytes <= Int(Int32.max) else { return .refused(.exceedsArea) }
        guard let pixels = decodePngImage([UInt8](bytes), sampling: output) else { return .refused(.malformed) }
        return .decoded(pixels)
    }
}

package enum PngDecodeResult: Sendable {
    case decoded(PngPixels)
    case refused(PngRefusal)
}

/// `premultipliedRgba` holds 4 bytes a pixel, R G B A with the colour premultiplied by alpha, row by row.
package struct PngPixels: Sendable {
    package let width: Int
    package let height: Int
    package let hasAlpha: Bool
    package let colorSpace: PngColorSpace
    package let premultipliedRgba: [UInt8]
}

/// Not a PNG signature and header; over the pixel ceiling or the side cap; anything else wrong in the file.
package enum PngRefusal: Sendable, Equatable {
    case notPng
    case exceedsArea
    case malformed
}

/// The colour space a PNG declares, as numbers: no platform code parses a profile from the file.
package enum PngColorSpace: Sendable, Equatable {
    case srgb
    /// `toXyzD50` maps linear RGB to CIE XYZ under D50, as a 3 x 3 matrix in column-major order.
    case rgb(toXyzD50: [Float], transfer: PngTransfer)
}

/// The curve from encoded to linear: Y = (aX + b)^g + e for X >= d, and Y = cX + f below d.
package struct PngTransfer: Sendable, Equatable {
    package let a: Double
    package let b: Double
    package let c: Double
    package let d: Double
    package let e: Double
    package let f: Double
    package let g: Double

    package init(a: Double, b: Double, c: Double, d: Double, e: Double, f: Double, g: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.e = e
        self.f = f
        self.g = g
    }
}
