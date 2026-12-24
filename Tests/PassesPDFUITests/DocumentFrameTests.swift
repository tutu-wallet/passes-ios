import CoreGraphics
import Foundation
import PassesImage
import PassesPDFCore
import SwiftUI
import Testing

@testable import PassesPDFUI

/// The image arm's views draw no caption: nothing but the frame colour stands where one would.
@MainActor
@Suite("Document frame without a caption")
struct DocumentFrameTests {

    private static let doc = ImageDocument(
        id: ImageDocumentId("img-1"), displayLabel: "Receipt", byteCount: 100,
        widthPx: 640, heightPx: 480, importedAtEpochMs: 0)

    private static let width = 200
    private static let height = 400

    @Test func theInlineViewIsItsFrameAlone() throws {
        let view = DocumentView(
            doc: Self.doc, imageSource: .data(Data([0x89])), imageDecoder: RejectingDecoder())
        #expect(try Self.grays(view) == Self.frameGrays())
    }

    @Test func theLowerHalfOfTheFullScreenViewIsItsFrame() throws {
        let view = FullScreenDocumentView(
            doc: Self.doc, imageSource: .data(Data([0x89])), imageDecoder: RejectingDecoder(),
            onClose: {})
        let lower = Self.width * Self.height / 2
        #expect(try Self.grays(view).suffix(lower) == Self.frameGrays().suffix(lower))
    }

    private static func frameGrays() throws -> [UInt8] {
        try grays(DocumentSemantics.placeholder.frameBackground.swiftUIColor)
    }

    private static func grays(_ view: some View) throws -> [UInt8] {
        let renderer = ImageRenderer(
            content: view.frame(width: CGFloat(width), height: CGFloat(height))
                .environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }
}

private struct RejectingDecoder: BoundedImageDecoder {
    func decode(
        source: ImageDecodeSource, maxWidthPx: Int, maxHeightPx: Int
    ) async -> ImageDecodeResult {
        .rejected(.decodeFailed)
    }
}
