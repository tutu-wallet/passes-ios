import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import PassesImage

/// The raster is the kernel's own bitmap, whatever later happens to the imported bytes.
@Suite("Raster independence")
struct RasterIndependenceTests {

    /// Nothing is turned, scaled or converted here, the case where no redraw would be needed.
    @Test(arguments: [UTType.png, .jpeg])
    func theRasterIsIndependentOfTheImportedBytes(type: UTType) async throws {
        let encoded = try noiseImage(width: 600, height: 800, type: type)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: encoded.count, alignment: 16)
        defer { memory.deallocate() }
        encoded.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: encoded.count)

        let decoder = makeBoundedImageDecoder()
        let reference = await decoder.decode(
            source: .data(Data(encoded)), maxWidthPx: 2048, maxHeightPx: 2048)
        guard case .ok(let original) = reference else {
            Issue.record("expected a raster, got \(reference)")
            return
        }
        let expected = try rgbaBytes(original.image)
        let result = await decoder.decode(
            source: .data(Data(bytesNoCopy: memory, count: encoded.count, deallocator: .none)),
            maxWidthPx: 2048, maxHeightPx: 2048)
        guard case .ok(let raster) = result else {
            Issue.record("expected a raster, got \(result)")
            return
        }
        // The header stays, so only the pixel data is lost.
        memset(memory + 700, 0, encoded.count - 700)

        // A Bool, since a failed `Data` comparison would diff megabytes.
        let unchanged = try rgbaBytes(raster.image) == expected
        #expect(unchanged)
    }

    private func noiseImage(width: Int, height: Int, type: UTType) throws -> Data {
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in pixels.indices where index % 4 != 3 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            pixels[index] = UInt8(truncatingIfNeeded: state)
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let out = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func rgbaBytes(_ image: CGImage) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data)
        return Data(bytes: data, count: image.width * image.height * 4)
    }
}
