import CoreGraphics
import PassesCore

/// The pass face's image slots in points, PassKit's boxes, and what each decodes at.
enum FaceSlot {
    static let logoHeight: CGFloat = 34
    static let logoMaxWidth: CGFloat = 109
    static let logoMinWidth: CGFloat = 17
    static let footer = CGSize(width: 286, height: 15)
    static let thumbnail = CGSize(width: 80, height: 100)
    static let stripWidth: CGFloat = 375
    static let stripHeight: CGFloat = 144
    static let eventStripHeight: CGFloat = 98

    /// A tenth of PassKit's background box, in pixels at any density: drawn across a face, this is the blur.
    static let backgroundBounds = ImageRenderBounds(maxWidthPx: 18, maxHeightPx: 22)

    static func stripHeight(_ type: PassType) -> CGFloat {
        type == .eventTicket ? eventStripHeight : stripHeight
    }

    /// Twice the slot's pixels, so that a whole-number division still covers it, and never over the default.
    static func bounds(_ width: CGFloat, _ height: CGFloat, scale: CGFloat) -> ImageRenderBounds {
        let most = ImageRenderBounds.default
        let pixels = { (side: CGFloat, limit: Int) -> Int in
            let wanted = side * scale * 2
            guard wanted.isFinite else { return limit }
            return Int(min(max(wanted, 1), CGFloat(limit)))
        }
        return ImageRenderBounds(
            maxWidthPx: pixels(width, most.maxWidthPx), maxHeightPx: pixels(height, most.maxHeightPx))
    }

    /// The logo's slot width, from the image's header alone, so the row does not move when the decode ends.
    static func logoWidth(_ bytes: ImageBytes) -> CGFloat {
        guard let size = pngPixelSize(bytes.bytes) else { return logoHeight }
        let width = logoHeight * CGFloat(size.width) / CGFloat(size.height)
        return min(max(width, logoMinWidth), logoMaxWidth)
    }

    /// The image's shape held between 2:3 and 3:2, as large as the box takes; the box without a header.
    static func thumbnailSize(_ bytes: ImageBytes) -> CGSize {
        guard let size = pngPixelSize(bytes.bytes) else { return thumbnail }
        let shape = min(max(CGFloat(size.width) / CGFloat(size.height), 2.0 / 3), 3.0 / 2)
        let width = thumbnail.height * shape
        if width <= thumbnail.width { return CGSize(width: width, height: thumbnail.height) }
        return CGSize(width: thumbnail.width, height: thumbnail.width / shape)
    }
}

extension Pass {
    /// The image of `kind` the face draws, or nil where the pass has none or its style draws none: the one table
    /// of the roles each style draws. A strip rules out an event ticket's background and thumbnail.
    func faceImage(_ kind: ImageKind, locale: PassLocale, scale: CGFloat) -> ImageBytes? {
        let insteadOfAStrip = {
            type == .eventTicket && pickImage(kind: .strip, locale: locale, density: Double(scale)) == nil
        }
        let drawn: Bool
        switch kind {
        case .logo, .icon: drawn = true
        case .footer: drawn = type == .boardingPass
        case .strip: drawn = type == .eventTicket || type == .storeCard || type == .coupon
        case .thumbnail: drawn = type == .generic || insteadOfAStrip()
        case .background: drawn = insteadOfAStrip()
        }
        return drawn ? pickImage(kind: kind, locale: locale, density: Double(scale))?.bytes : nil
    }
}
