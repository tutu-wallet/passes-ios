import CoreImage
import Foundation
import ImageIO
import Testing

@testable import PassesCore

/// ImageIO's samples of the same file, premultiplied, with no colour conversion.
private func imageIORgba(_ data: Data) throws -> [UInt8] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let input = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CIContext(options: [.workingColorSpace: NSNull(), .useSoftwareRenderer: true])
    out.withUnsafeMutableBytes { buffer in
        context.render(
            input, toBitmap: buffer.baseAddress!, rowBytes: image.width * 4, bounds: input.extent, format: .RGBA8,
            colorSpace: nil)
    }
    return out
}

@Suite("PngDecoder against ImageIO")
struct PngImageIOParityTests {
    @Test(arguments: [false, true])
    func everyFormatMatchesImageIOsSamples(interlaced: Bool) throws {
        var cases: [TestPng] = []
        let depths = [(0, [1, 2, 4, 8, 16]), (2, [8, 16]), (3, [1, 2, 4, 8]), (4, [8, 16]), (6, [8, 16])]
        for (colourType, bitDepths) in depths {
            for bitDepth in bitDepths {
                cases.append(.random(17, 13, bitDepth, colourType, interlaced: interlaced, seed: UInt64(cases.count)))
            }
        }
        var keyed = TestPng.random(9, 9, 8, 3, interlaced: interlaced, seed: 90)
        keyed.transparency = [0, 64, 128, 255, 9]
        cases.append(keyed)
        for png in cases {
            let ours = PngDecoder.decode(png.data, maxWidthPx: 64, maxHeightPx: 64, maxSourcePixels: 4096)
            guard case .decoded(let pixels) = ours else {
                Issue.record("refused type \(png.colourType) depth \(png.bitDepth)")
                continue
            }
            let theirs = try imageIORgba(png.data)
            let worst = zip(pixels.premultipliedRgba, theirs).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            // Both premultiply and reduce 16 bits to 8, each with its own rounding.
            let sameSize = theirs.count == pixels.premultipliedRgba.count
            #expect(sameSize && worst <= 1, "type \(png.colourType) depth \(png.bitDepth): \(worst)")
        }
    }
}
