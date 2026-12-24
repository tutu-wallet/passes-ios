import Foundation
import Testing

private let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Sources")

/// Every Swift file under `Sources`, by its path there.
private func sourceFiles() throws -> [(path: String, text: String)] {
    let walker = try #require(FileManager.default.enumerator(atPath: sources.path))
    return try walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map {
        ($0, try String(contentsOf: sources.appendingPathComponent($0), encoding: .utf8))
    }
}

private let codecs = [
    "CGImageSource", "UIImage", "NSImage", "CIImage", "import ImageIO", "pngDataProviderSource",
    "jpegDataProviderSource", "import Vision", "import PDFKit", "CGPDFDocument", "AsyncImage", "MTKTextureLoader",
    "import PassesImage", "makeBoundedImageDecoder", "decodeBounded", "BoundedRasterDecoder", "BarcodeImageDecoder",
    "NSBitmapImageRep", "UIImageReader", "CIRAWFilter", "NSTextAttachment",
]
private let passImages = ["ImageBytes", "PickedImage", "localizedImages", ".images", "pickImage"]

/// The files outside the model's own module that handle pass image bytes.
private let holdersOutsideCore: Set = [
    "PassesStorage/internal/GrdbPassStore.swift", "PassesStorage/internal/PassBlob.swift",
    "PassesUI/BoundedImage.swift",
    // The pass face, which draws through `BoundedImage`'s decode.
    "PassesUI/Internal/FaceFields.swift", "PassesUI/Internal/FaceSlot.swift", "PassesUI/Internal/FaceImage.swift",
    "PassesUI/Internal/FaceHeader.swift", "PassesUI/Internal/FaceBodies.swift",
]

// Literal searches: a regular expression over every source is slow in a debug build.
private func mentions(_ needles: [String], _ text: String) -> Bool {
    needles.contains { (text as NSString).range(of: $0, options: .literal).location != NSNotFound }
}

@Suite("Pass image bytes")
struct OnlyBoundedImageTakesImageBytesTests {
    @Test func noFileThatHoldsPassImagesNamesAPlatformCodec() throws {
        let files = try sourceFiles()
        let holders = files.filter { mentions(passImages, $0.text) }
        #expect(holders.count > 4, "too few files hold pass images; wrong directory?")
        #expect(files.contains { mentions(codecs, $0.text) }, "the codec needles match nothing")
        for file in holders {
            #expect(!mentions(codecs, file.text), "\(file.path) names a codec beside pass image bytes")
        }
        // The modules that carry a pass from parse to screen have no codec at all.
        for file in files {
            for module in ["PassesCore/", "PassesStorage/", "PassesUI/", "PassesUICore/"]
            where file.path.hasPrefix(module) {
                #expect(!mentions(codecs, file.text), "\(file.path) names a codec")
            }
        }
    }

    // The one profile the platform is given is written there from numbers, never taken from a file.
    @Test func onlyTheColourSpaceFileHandsThePlatformAProfile() throws {
        let takers = try sourceFiles().filter { mentions(["iccData"], $0.text) }.map(\.path)
        #expect(takers == ["PassesUI/Internal/PlatformColorSpace.swift"])
    }

    @Test func noNewFileHandlesPassImageBytes() throws {
        let holders = try sourceFiles().filter { !$0.path.hasPrefix("PassesCore/") && mentions(passImages, $0.text) }
        #expect(
            Set(holders.map(\.path)) == holdersOutsideCore,
            "a new file handles pass image bytes; draw them through BoundedImage")
    }
}
