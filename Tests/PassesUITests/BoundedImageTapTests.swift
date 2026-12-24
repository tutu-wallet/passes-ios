#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PassesUI

private final class Taps: @unchecked Sendable {
    var seen: [String] = []
}

@Suite("BoundedImage tile taps")
@MainActor
struct BoundedImageTapTests {
    @Test func theCroppedPartOfAFilledTileTakesNoTaps() async throws {
        let taps = Taps()
        // Filled into 48 x 48 the image is 960 wide, so uncut it would lie over its neighbour.
        let row = HStack(spacing: 0) {
            Color.clear.frame(width: 200, height: 48).contentShape(Rectangle())
                .onTapGesture { taps.seen.append("beside") }
            picture(200, 10).scaledToFill().frame(width: 48, height: 48).clipped().contentShape(Rectangle())
                .onTapGesture { taps.seen.append("tile") }
        }
        let window = NSWindow(
            contentRect: CGRect(x: -5000, y: -5000, width: 248, height: 48), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: row)
        window.orderBack(nil)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        for (x, target) in [(100.0, "beside"), (224.0, "tile")] {
            let before = taps.seen.count
            // Under load a window that is not ready yet drops a click whole, so one that nothing took is sent
            // again. One that any view took is not.
            for _ in 0..<4 where taps.seen.count == before {
                try await click(window, at: x)
                // A tap is reported later than its events, by an amount that depends on the machine's load.
                for _ in 0..<40 where taps.seen.count == before { try await Task.sleep(for: .milliseconds(25)) }
            }
            let taken = taps.seen.dropFirst(before)
            #expect(!taken.isEmpty && taken.allSatisfy { $0 == target }, "a click on \(target) gave \(Array(taken))")
        }
    }

    private func click(_ window: NSWindow, at x: Double) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: 24), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
#endif
