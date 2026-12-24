import CoreGraphics
import Foundation
import ImageIO
import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

private func image(_ bytes: Data, bounds: ImageRenderBounds = .default) throws -> CGImage {
    guard case .decoded(let image) = decodePassImage(bytes, bounds: bounds) else {
        Issue.record("refused")
        throw CancellationError()
    }
    return image
}

private func refusal(_ bytes: [UInt8]) -> ImageDecodeRejection? {
    guard case .refused(let reason) = decodePassImage(Data(bytes), bounds: .default) else { return nil }
    return reason
}

/// What the screen would be given: the image converted to sRGB.
private func drawn(_ image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    try pixels.withUnsafeMutableBytes { buffer in
        let context = try #require(
            CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return pixels
}

private func worstDifference(_ bytes: Data) throws -> Int {
    let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let theirs = try drawn(decoded)
    let ours = try drawn(image(bytes))
    #expect(ours.count == theirs.count)
    return zip(ours, theirs).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
}

private func header(_ width: Int, _ height: Int, interlaced: Bool = false) -> [UInt8] {
    let fields = pngU32(width, height) + [8, 0, 0, 0, interlaced ? 1 : 0]
    return Array(([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + pngTestChunk("IHDR", fields)).prefix(29))
}

private let p3Chromaticities = pngU32(31_270, 32_900, 68_000, 32_000, 26_500, 69_000, 15_000, 6_000)

@Suite("BoundedImage decode")
struct BoundedImageDecodeTests {
    private let pixels = colourGrid(16, 16)

    @Test func theSourceCeilingIs4096SquareAndMatchesTheParserDefault() {
        #expect(maxPassImageSourcePixels == 4096 * 4096)
        #expect(maxPassImageSourcePixels == ParserConfig.defaultMaxImagePixelCount)
    }

    @Test func bytesThatAreNotAPngAreRefused() {
        let zeros = [UInt8](repeating: 0, count: 64)
        let others: [[UInt8]] = [
            [0xFF, 0xD8, 0xFF, 0xE0] + zeros, Array("GIF89a".utf8) + zeros, Array("RIFF\0\0\0\0WEBPVP8 ".utf8),
            [0, 0, 0, 0] + Array("ftypheic".utf8) + zeros, zeros, [], Array(header(8, 8).prefix(16)),
        ]
        for bytes in others { #expect(refusal(bytes) == .notPng) }
    }

    @Test(arguments: [false, true])
    func aPngOverTheCeilingIsRefusedFromItsHeader(interlaced: Bool) {
        #expect(refusal(header(4097, 4096, interlaced: interlaced)) == .exceedsArea)
        #expect(refusal(header(-1, -1, interlaced: interlaced)) == .exceedsArea)
        #expect(refusal(header(65_536, 1, interlaced: interlaced)) == .exceedsArea)
        #expect(refusal(header(8, 8, interlaced: interlaced)) == .malformed)
    }

    @Test func anImageOverTheBoundsIsDecodedDownAndOneInsideThemIsNotEnlarged() throws {
        let bytes = rgbaPng(16, 16, pixels)
        let small = try image(bytes, bounds: ImageRenderBounds(maxWidthPx: 5, maxHeightPx: 100))
        #expect(small.width == 4 && small.height == 4)
        let full = try image(bytes)
        #expect(full.width == 16 && full.height == 16)
    }

    @Test func anSrgbImageDrawsAsImageIOsDoes() throws {
        #expect(try worstDifference(rgbaPng(16, 16, pixels)) <= 1)
        #expect(try worstDifference(rgbaPng(16, 16, pixels, chunks: [("sRGB", [0])])) <= 1)
    }

    @Test func gammaAndChromaticitiesDrawAsImageIOsDo() throws {
        let gamma = ("gAMA", pngU32(55_556))
        #expect(try worstDifference(rgbaPng(16, 16, pixels, chunks: [gamma])) <= 3)
        #expect(try worstDifference(rgbaPng(16, 16, pixels, chunks: [("cHRM", p3Chromaticities), gamma])) <= 3)
    }

    @Test func aDisplayP3ProfileTagsTheNamedSpaceAndDrawsAsImageIOsDoes() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let profile = try #require(space.copyICCData()) as Data
        let chunk = Array("p3\0\0".utf8) + pngDeflate([UInt8](profile))
        let bytes = rgbaPng(16, 16, pixels, chunks: [("iCCP", chunk)])
        #expect(try image(bytes).colorSpace?.name == CGColorSpace.displayP3)
        #expect(try worstDifference(bytes) <= 2)
    }

    @Test func matchingNumbersTagTheNamedSpaces() throws {
        #expect(platformColorSpace(.srgb).name == CGColorSpace.sRGB)
        let srgb = PngTransfer(a: 1 / 1.055, b: 0.055 / 1.055, c: 1 / 12.92, d: 0.04045, e: 0, f: 0, g: 2.4)
        let p3: [Float] = [0.515102, 0.241182, -0.001050, 0.291965, 0.692236, 0.041882, 0.157153, 0.066582, 0.784378]
        #expect(platformColorSpace(.rgb(toXyzD50: p3, transfer: srgb)).name == CGColorSpace.displayP3)
        let gamma = PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: 1.8)
        let own = platformColorSpace(.rgb(toXyzD50: p3, transfer: gamma))
        #expect(own.name != CGColorSpace.sRGB && own.name != CGColorSpace.displayP3 && own.model == .rgb)
    }

    @Test func numbersAProfileCannotStateTagSrgb() {
        let p3: [Float] = [0.515102, 0.241182, -0.001050, 0.291965, 0.692236, 0.041882, 0.157153, 0.066582, 0.784378]
        for gamma in [100_000.0, 0.000_001] {
            let curve = PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: gamma)
            #expect(platformColorSpace(.rgb(toXyzD50: p3, transfer: curve)).name == CGColorSpace.sRGB)
        }
    }

    @Test @MainActor func aViewWithoutItsImageInACacheDrawsNothingInTheFirstFrame() throws {
        let cache = PassImageCache()
        let bytes = rgbaPng(4, 4, [UInt8](repeating: 255, count: 64))
        let view = { (cache: PassImageCache) in
            BoundedImage(
                bytes: ImageBytes(bytes: bytes), contentDescription: "logo", telemetry: NoopUiTelemetryGuard(),
                cache: cache
            ).frame(width: 8, height: 8)
        }
        let cold = try #require(ImageRenderer(content: view(cache)).cgImage)
        #expect(try drawn(cold).allSatisfy { $0 == 0 })

        _ = cache.lookup(bytes, bounds: .default).keep(decodePassImage(bytes, bounds: .default))
        let warm = try #require(ImageRenderer(content: view(cache)).cgImage)
        #expect(try drawn(warm).allSatisfy { $0 == 255 })
    }
}
