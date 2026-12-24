import CoreGraphics
import Testing

/// An image's gray pixels, row 0 at the top.
struct Raster {
    struct Box {
        var left: Int
        var right: Int
        var top: Int
        var bottom: Int
    }

    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.pixels = pixels
    }

    /// Whether every pixel of `area` is the page's, taken from the top left corner.
    func isBare(_ area: Box) -> Bool {
        box(in: area) { pixels[$1 * width + $0] != pixels[0] } == nil
    }

    var bounds: Box { Box(left: 0, right: width - 1, top: 0, bottom: height - 1) }

    private func isDark(_ x: Int, _ y: Int) -> Bool { pixels[y * width + x] < 128 }

    private func isWhite(_ x: Int, _ y: Int) -> Bool { pixels[y * width + x] > 200 }

    func darkBox(in area: Box) -> Box? { box(in: area) { isDark($0, $1) } }

    var whiteBox: Box? { box(in: bounds) { isWhite($0, $1) } }

    /// The topmost block of ink inside the view's white, clear of its rounded corners; a readback
    /// below the code stands 8 pt or more off it at scale 2.
    func code() -> Box? {
        guard let white = whiteBox else { return nil }
        let inset = 10
        var found: Box?
        for y in (white.top + inset)...(white.bottom - inset) {
            let row = Box(left: white.left + inset, right: white.right - inset, top: y, bottom: y)
            guard let ink = darkBox(in: row) else {
                if let found, y - found.bottom >= 16 { break }
                continue
            }
            var box = found ?? ink
            box.left = min(box.left, ink.left)
            box.right = max(box.right, ink.right)
            box.bottom = y
            found = box
        }
        return found
    }

    /// The least white run, in pixels, from the code outwards along any of its rows.
    func whiteBeside(_ code: Box) -> Int {
        var fewest = width
        for y in code.top...code.bottom {
            var first = code.left
            while first <= code.right, !isDark(first, y) { first += 1 }
            var last = code.right
            while last >= code.left, !isDark(last, y) { last -= 1 }
            guard first <= last else { continue }
            var before = first - 1
            while before >= 0, isWhite(before, y) { before -= 1 }
            var after = last + 1
            while after < width, isWhite(after, y) { after += 1 }
            fewest = min(fewest, code.left - before - 1, after - code.right - 1)
        }
        return max(0, fewest)
    }

    /// The same upwards and downwards, along the code's columns.
    func whiteAboveAndBelow(_ code: Box) -> Int {
        var fewest = height
        for x in code.left...code.right {
            var first = code.top
            while first <= code.bottom, !isDark(x, first) { first += 1 }
            var last = code.bottom
            while last >= code.top, !isDark(x, last) { last -= 1 }
            guard first <= last else { continue }
            var above = first - 1
            while above >= 0, isWhite(x, above) { above -= 1 }
            var below = last + 1
            while below < height, isWhite(x, below) { below += 1 }
            fewest = min(fewest, code.top - above - 1, below - code.bottom - 1)
        }
        return max(0, fewest)
    }

    private func box(in area: Box, where matches: (Int, Int) -> Bool) -> Box? {
        var found: Box?
        for y in stride(from: area.top, through: area.bottom, by: 1) {
            for x in stride(from: area.left, through: area.right, by: 1) where matches(x, y) {
                var box = found ?? Box(left: x, right: x, top: y, bottom: y)
                box.left = min(box.left, x)
                box.right = max(box.right, x)
                box.bottom = y
                found = box
            }
        }
        return found
    }
}
