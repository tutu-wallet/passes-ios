import CoreGraphics
import Foundation
import PassesCore
import SwiftUI

/// A host's one path from pass image bytes, or a document's list thumbnail, to pixels: a PNG decoded in Swift
/// to at most `bounds`, fitted in what it is offered (`passes-ui-9`), kept in `cache` if given. A refusal is reported.
public struct BoundedImage: View {
    let bytes: ImageBytes
    let contentDescription: String?
    let telemetry: any UiTelemetryGuard
    let bounds: ImageRenderBounds
    let cache: PassImageCache?

    public init(
        bytes: ImageBytes,
        contentDescription: String?,
        telemetry: any UiTelemetryGuard,
        bounds: ImageRenderBounds = .default,
        cache: PassImageCache? = nil
    ) {
        self.bytes = bytes
        self.contentDescription = contentDescription
        self.telemetry = telemetry
        self.bounds = bounds
        self.cache = cache
    }

    public var body: some View {
        LoadedPassImage(bytes: bytes, bounds: bounds, cache: cache, telemetry: telemetry) { held in
            if case .decoded(let image) = held {
                PassImageFit(image: CGSize(width: image.width, height: image.height)) {
                    picture(image).resizable()
                }
            } else {
                // A square, so that a side the host leaves open is bounded without an image too.
                PassImageFit(image: CGSize(width: 1, height: 1)) { Color.clear }
            }
        }
    }

    private func picture(_ image: CGImage) -> Image {
        guard let contentDescription else { return Image(decorative: image, scale: 1) }
        return Image(image, scale: 1, label: Text(contentDescription))
    }
}
