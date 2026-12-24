import CoreGraphics
import PassesPDFCore

/// `width` x `height` fitted into the box, aspect kept and never enlarged.
private func fittedSize(width: Int, height: Int, maxWidth: Int, maxHeight: Int) -> (width: Int, height: Int) {
    let fit = min(Double(maxWidth) / Double(width), Double(maxHeight) / Double(height), 1)
    func scaled(_ side: Int, _ limit: Int) -> Int {
        min(max(Int((Double(side) * fit).rounded()), 1), limit)
    }
    return (scaled(width, maxWidth), scaled(height, maxHeight))
}

/// `width` x `height` fitted into `DocumentPreviewBounds`, aspect kept and never enlarged.
/// `turnToFit` turns the box to the picture's way up.
package func previewSize(width: Int, height: Int, turnToFit: Bool) -> (width: Int, height: Int) {
    let landscape = turnToFit && width > height
    return fittedSize(
        width: width, height: height,
        maxWidth: landscape ? DocumentPreviewBounds.longSidePx : DocumentPreviewBounds.shortSidePx,
        maxHeight: landscape ? DocumentPreviewBounds.shortSidePx : DocumentPreviewBounds.longSidePx)
}

/// A raster Walt produced, fitted into the box: itself where it fits, nil where it cannot be scaled.
package func scaledToFit(_ image: CGImage, maxWidth: Int, maxHeight: Int) -> CGImage? {
    let size = fittedSize(width: image.width, height: image.height, maxWidth: maxWidth, maxHeight: maxHeight)
    guard size != (image.width, image.height) else { return image }
    guard
        let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    return context.makeImage()
}

/// A raster Walt produced, scaled for the question. A preview never fails an import, so
/// where it cannot be scaled the raster itself is returned.
package func scaledToPreview(_ image: CGImage, turnToFit: Bool) -> CGImage {
    let size = previewSize(width: image.width, height: image.height, turnToFit: turnToFit)
    return scaledToFit(image, maxWidth: size.width, maxHeight: size.height) ?? image
}
