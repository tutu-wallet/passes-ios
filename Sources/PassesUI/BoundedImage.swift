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

    @State private var slot = PassImageSlot()
    @State private var loaded: (request: Int, image: PassImage)?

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
        // Read during the body, so a cached image draws in the first frame.
        let request = slot.request(bytes.bytes, bounds: bounds, cache: cache)
        let held = request.held(loaded)
        Group {
            if case .decoded(let image) = held {
                PassImageFit(image: CGSize(width: image.width, height: image.height)) {
                    picture(image).resizable()
                }
            } else {
                // A square, so that a side the host leaves open is bounded without an image too.
                PassImageFit(image: CGSize(width: 1, height: 1)) { Color.clear }
            }
        }
        .task(id: request.id) {
            guard let image = await showPassImage(request, held: held, telemetry: telemetry) else { return }
            loaded = (request.id, image)
        }
    }

    private func picture(_ image: CGImage) -> Image {
        guard let contentDescription else { return Image(decorative: image, scale: 1) }
        return Image(image, scale: 1, label: Text(contentDescription))
    }
}
