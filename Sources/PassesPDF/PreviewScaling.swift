import CoreGraphics
import PassesPDFCore

/// `width` x `height` fitted into `DocumentPreviewBounds`, aspect kept and never enlarged.
/// `turnToFit` turns the box to the picture's way up.
package func previewSize(width: Int, height: Int, turnToFit: Bool) -> (width: Int, height: Int) {
    let landscape = turnToFit && width > height
    let maxWidth = landscape ? DocumentPreviewBounds.longSidePx : DocumentPreviewBounds.shortSidePx
    let maxHeight = landscape ? DocumentPreviewBounds.shortSidePx : DocumentPreviewBounds.longSidePx
    let fit = min(Double(maxWidth) / Double(width), Double(maxHeight) / Double(height), 1)
    func scaled(_ side: Int, _ limit: Int) -> Int {
        min(max(Int((Double(side) * fit).rounded()), 1), limit)
    }
    return (scaled(width, maxWidth), scaled(height, maxHeight))
}

/// A raster Walt produced, scaled for the question. A preview never fails an import, so
/// where it cannot be scaled the raster itself is returned.
package func scaledToPreview(_ image: CGImage, turnToFit: Bool) -> CGImage {
    let size = previewSize(width: image.width, height: image.height, turnToFit: turnToFit)
    guard size != (image.width, image.height),
        let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return image }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    return context.makeImage() ?? image
}
