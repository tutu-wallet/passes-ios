import Foundation

#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(MobileCoreServices)
import MobileCoreServices
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Encodes a `.ok` render's pixels as PNG (mirror of Android `ThumbnailEncoder`).
/// A protocol so tests can plug in a fake.
package protocol ThumbnailEncoder: Sendable {
    func encode(render: RenderResult) throws -> Data
}

package struct ThumbnailEncoderError: Error, Sendable {
    package let message: String
    package init(_ message: String) { self.message = message }
}

#if canImport(CoreGraphics)
/// The bitmap over a render's RGBA pixel buffer.
package func rasterImage(pixels: Data, widthPx: Int, heightPx: Int) throws -> CGImage {
    let bytesPerRow = widthPx * 4
    guard pixels.count == bytesPerRow * heightPx else {
        throw ThumbnailEncoderError("pixel buffer size does not match dimensions")
    }
    guard let provider = CGDataProvider(data: pixels as CFData) else {
        throw ThumbnailEncoderError("CGDataProvider creation failed")
    }
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard
        let image = CGImage(
            width: widthPx,
            height: heightPx,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    else {
        throw ThumbnailEncoderError("CGImage creation failed")
    }
    return image
}
#endif

#if canImport(ImageIO) && canImport(CoreGraphics)
package struct PNGThumbnailEncoder: ThumbnailEncoder {
    package init() {}

    package func encode(render: RenderResult) throws -> Data {
        guard case .ok(let pixels, let widthPx, let heightPx, _) = render else {
            throw ThumbnailEncoderError("encode requires a .ok render result")
        }
        let image = try rasterImage(pixels: pixels, widthPx: widthPx, heightPx: heightPx)
        let dest = CFDataCreateMutable(nil, 0)!
        let pngType: CFString
        if #available(iOS 14, macOS 11, *) {
            pngType = UTType.png.identifier as CFString
        } else {
            pngType = "public.png" as CFString
        }
        guard let writer = CGImageDestinationCreateWithData(dest, pngType, 1, nil) else {
            throw ThumbnailEncoderError("CGImageDestination creation failed")
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else {
            throw ThumbnailEncoderError("PNG finalize failed")
        }
        return dest as Data
    }
}
#endif
