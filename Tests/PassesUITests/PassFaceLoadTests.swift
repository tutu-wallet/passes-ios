#if os(macOS)
import AppKit
import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

/// What a face shown in a window decodes, with nothing decoded ahead.
@Suite("Pass face loading")
@MainActor struct PassFaceLoadTests {
    @Test(arguments: [false, true])
    func aFaceDecodesWhatItDrawsAndNoMore(voided: Bool) async throws {
        var content = FacePass(type: .eventTicket, images: everyRole())
        content.images[.strip] = nil
        content.voided = voided
        let cache = PassImageCache()
        let front = PassFront(
            pass: content.pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard(), imageCache: cache)
        let window = NSWindow(
            contentRect: CGRect(x: -5000, y: -5000, width: 390, height: 400), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: front.frame(width: 390))
        window.orderBack(nil)
        defer { window.close() }
        let scale = window.backingScaleFactor
        let held = { (role: ImageRole, bounds: ImageRenderBounds) in
            content.images[role].flatMap { cache.lookup($0.bytes, bounds: bounds).cached() } != nil
        }
        let logo = FaceSlot.bounds(FaceSlot.logoMaxWidth, FaceSlot.logoHeight, scale: scale)
        let thumbnail = FaceSlot.bounds(FaceSlot.thumbnail.width, FaceSlot.thumbnail.height, scale: scale)
        let expected = { held(.logo, logo) && held(.thumbnail, thumbnail) }
        for _ in 0..<200 where !(expected() && (voided || held(.background, FaceSlot.backgroundBounds))) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(expected())
        #expect(held(.background, FaceSlot.backgroundBounds) == !voided)
        #expect(!FaceSlot.allBounds(scale: scale).contains { held(.footer, $0) || held(.icon, $0) })
    }
}
#endif
