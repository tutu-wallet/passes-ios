import CoreGraphics
import Foundation
import PassesDocument
import Testing

/// No `@testable`: a host builds these in its own tests.
@Suite("Document importer host surface")
struct HostSurfaceTests {

    @Test func aHostBuildsAQuestionAnAnswerAndAnExpectedCode() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let question = DocumentImportQuestion(
            label: "L", byteCount: 1, preview: try #require(context.makeImage()),
            content: .image(format: .jpeg, widthPx: 2, heightPx: 3, code: .none(.notAttempted)))
        let answer = DocumentImportAnswer(label: question.label, keepCode: true)
        let expected = ExpectedCode(payload: "P", format: .qr)
        #expect(answer.label == "L")
        #expect(expected.payload == "P")
    }
}
