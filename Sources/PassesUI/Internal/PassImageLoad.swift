import CoreGraphics
import Foundation
import PassesCore

/// One decode's result.
enum PassImage: Sendable {
    case decoded(CGImage)
    case refused(ImageDecodeRejection)

    var isDecoded: Bool { if case .decoded = self { true } else { false } }
}

/// Source pixel count above which an image is refused from its header: the parser's default cap.
let maxPassImageSourcePixels = ParserConfig.defaultMaxImagePixelCount

/// What one view asks for. `id` changes when the bytes, the bounds or the cache do.
struct PassImageRequest: Sendable {
    let id: Int
    let bytes: Data
    let bounds: ImageRenderBounds
    let lookup: PassImageCache.Lookup?
    /// The cache's result when the request was made.
    let cached: PassImage?

    /// What to draw: `loaded` if this request's own load produced it, else what the cache had.
    func held(_ loaded: (request: Int, image: PassImage)?) -> PassImage? {
        loaded.flatMap { $0.request == id ? $0.image : nil } ?? cached
    }
}

/// Holds a view's request across body evaluations, so that its cache key is hashed once.
@MainActor
final class PassImageSlot {
    private var current: PassImageRequest?
    private var cache: PassImageCache?

    func request(_ bytes: Data, bounds: ImageRenderBounds, cache: PassImageCache?) -> PassImageRequest {
        if let current, current.bytes == bytes, current.bounds == bounds, self.cache === cache { return current }
        let lookup = cache?.lookup(bytes, bounds: bounds)
        let next = PassImageRequest(
            id: (current?.id ?? 0) + 1, bytes: bytes, bounds: bounds, lookup: lookup, cached: lookup?.cached())
        current = next
        self.cache = cache
        return next
    }
}

/// Run each time a view appears: loads unless `held` already has the result, and reports a refusal.
/// `nil` when the view left first.
@MainActor
func showPassImage(
    _ request: PassImageRequest,
    held: PassImage?,
    telemetry: any UiTelemetryGuard,
    lanes: PassImageDecodeLanes = .shared
) async -> PassImage? {
    var image = held
    if image == nil { image = await loadPassImage(request, lanes: lanes) }
    if case .refused(let reason) = image { telemetry.onImageDecodeRejected(reason: reason) }
    return image
}

/// Decodes on a lane and keeps the result there, so a decode that has started is kept when its caller
/// leaves. One still waiting when its caller leaves never runs.
func loadPassImage(
    _ request: PassImageRequest,
    lanes: PassImageDecodeLanes = .shared,
    decode: @escaping @Sendable (Data, ImageRenderBounds) -> PassImage = decodePassImage
) async -> PassImage? {
    await lanes.run {
        // Again here: a decode of the same image queued ahead of this one may have kept it.
        if let kept = request.lookup?.cached() { return kept }
        let image = decode(request.bytes, request.bounds)
        return request.lookup?.keep(image) ?? image
    }
}

/// The decode behind `BoundedImage`, split out so tests can drive it without a view.
@Sendable
func decodePassImage(_ bytes: Data, bounds: ImageRenderBounds) -> PassImage {
    let result = PngDecoder.decode(
        bytes, maxWidthPx: bounds.maxWidthPx, maxHeightPx: bounds.maxHeightPx,
        maxSourcePixels: maxPassImageSourcePixels)
    switch result {
    case .decoded(let pixels): return makeImage(pixels).map(PassImage.decoded) ?? .refused(.other)
    case .refused(.notPng): return .refused(.notPng)
    case .refused(.exceedsArea): return .refused(.exceedsArea)
    case .refused(.malformed): return .refused(.malformed)
    }
}

/// An image over a copy of the decoder's pixels, in the colour space the PNG declares.
private func makeImage(_ pixels: PngPixels) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(pixels.premultipliedRgba) as CFData) else { return nil }
    // A conversion is never asked for: the pixels stay in the space the image is tagged with.
    let alpha: CGImageAlphaInfo = pixels.hasAlpha ? .premultipliedLast : .noneSkipLast
    return CGImage(
        width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: pixels.width * 4, space: platformColorSpace(pixels.colorSpace),
        bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider, decode: nil,
        shouldInterpolate: true, intent: .defaultIntent)
}
