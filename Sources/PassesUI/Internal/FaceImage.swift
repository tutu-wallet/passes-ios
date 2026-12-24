import CoreGraphics
import PassesCore
import SwiftUI

/// The path from image bytes to pixels, for `BoundedImage` and the face: decode, cache and report. `content` is
/// given what there is to draw, and draws the slot with or without it.
struct LoadedPassImage<Content: View>: View {
    let bytes: ImageBytes
    let bounds: ImageRenderBounds
    let cache: PassImageCache?
    let telemetry: any UiTelemetryGuard
    @ViewBuilder let content: (PassImage?) -> Content

    @State private var slot = PassImageSlot()
    @State private var loaded: (request: Int, image: PassImage)?

    var body: some View {
        let request = slot.request(bytes.bytes, bounds: bounds, cache: cache)
        let held = request.held(loaded)
        // `content` is one view whatever it draws, or its own `ZStack`, so that the load runs once.
        Group { content(held) }
            .task(id: request.id) {
                guard let image = await showPassImage(request, held: held, telemetry: telemetry) else { return }
                loaded = (request.id, image)
            }
    }
}

/// An image in the slot its frame gives: fitted, or filling it and cut to it; no size comes from its pixels.
/// It says nothing to VoiceOver, takes no tap and loses its colours on a washed face.
struct FacePicture: View {
    let image: PassImage?
    var fill = false
    var washed = false
    var alignment = Alignment.center

    var body: some View {
        Color.clear
            .overlay(alignment: alignment) {
                if case .decoded(let pixels) = image {
                    Image(decorative: pixels, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: fill ? .fill : .fit)
                        .grayscale(washed ? 1 : 0)
                        .frame(
                            maxWidth: fill ? nil : .infinity, maxHeight: fill ? nil : .infinity, alignment: alignment)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
