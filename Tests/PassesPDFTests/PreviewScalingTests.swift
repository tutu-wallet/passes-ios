import Testing

@testable import PassesPDF

/// Preview sizing: inside the box, aspect kept, never enlarged.
@Suite("Preview size")
struct PreviewSizeTests {

    @Test(arguments: [
        ([3000, 4000], [1536, 2048]), ([4000, 3000], [1536, 1152]),
        ([1000, 800], [1000, 800]), ([10_000, 1], [1536, 1]),
    ])
    func aPdfPageFitsTheUprightBox(from: [Int], to: [Int]) {
        let size = previewSize(width: from[0], height: from[1], turnToFit: false)
        #expect([size.width, size.height] == to)
    }

    @Test(arguments: [
        ([4000, 3000], [2048, 1536]), ([3000, 4000], [1536, 2048]),
        ([2048, 500], [2048, 500]), ([2048, 2048], [1536, 1536]),
    ])
    func anImageFitsTheBoxTurnedItsWayUp(from: [Int], to: [Int]) {
        let size = previewSize(width: from[0], height: from[1], turnToFit: true)
        #expect([size.width, size.height] == to)
    }
}
