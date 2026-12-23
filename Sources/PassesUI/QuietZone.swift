import CoreGraphics
import PassesCore

extension ScannableFormat {
    /// White modules each symbology's specification asks for beside its bars, EAN-13's wider side
    /// on both.
    var quietZoneModules: Int {
        switch self {
        case .ean13: return 11
        case .code128, .code39: return 10
        case .upcA: return 9
        case .qr: return 4
        case .pdf417: return 2
        case .aztec: return 0
        }
    }

    // A linear code's zone is beside its bars only; its raster is stretched vertically.
    fileprivate var hasQuietZoneAboveAndBelow: Bool {
        switch self {
        case .qr, .aztec, .pdf417: return true
        case .code128, .ean13, .upcA, .code39: return false
        }
    }
}

extension BarcodeFormat {
    /// The same symbology in the roster of saved codes.
    var symbology: ScannableFormat {
        switch self {
        case .qr: return .qr
        case .pdf417: return .pdf417
        case .aztec: return .aztec
        case .code128: return .code128
        }
    }
}

/// `image`, an encoder's raster of one pixel per module across, with the white its `format` lacks.
/// CoreImage gives QR one module of its four, and the EAN-13 matrix is short on its right.
func addingQuietZone(to image: CGImage, format: ScannableFormat) -> CGImage? {
    let width = image.width
    let height = image.height
    guard let source = grayContext(width: width, height: height) else { return nil }
    source.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = source.data else { return nil }
    let pixels = data.bindMemory(to: UInt8.self, capacity: source.bytesPerRow * height)

    var (left, right, top, bottom) = (width, -1, height, -1)
    for y in 0..<height {
        for x in 0..<width where pixels[y * source.bytesPerRow + x] < 128 {
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
        }
    }
    guard right >= 0 else { return image }

    let zone = format.quietZoneModules
    let before = max(0, zone - left)
    let after = max(0, zone - (width - 1 - right))
    let vertical = format.hasQuietZoneAboveAndBelow
    let above = vertical ? max(0, zone - top) : 0
    let below = vertical ? max(0, zone - (height - 1 - bottom)) : 0
    if before + after + above + below == 0 { return image }

    guard let padded = grayContext(width: before + width + after, height: above + height + below)
    else { return nil }
    padded.interpolationQuality = .none
    // Core Graphics counts rows from the bottom.
    padded.draw(image, in: CGRect(x: before, y: below, width: width, height: height))
    return padded.makeImage()
}

/// A white 8-bit gray canvas.
private func grayContext(width: Int, height: Int) -> CGContext? {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    context?.setFillColor(gray: 1, alpha: 1)
    context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context
}
