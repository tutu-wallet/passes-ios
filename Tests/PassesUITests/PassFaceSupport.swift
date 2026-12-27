import CoreGraphics
import Foundation
import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// An image's colour pixels, row 0 at the top.
struct FaceShot: Equatable {
    struct Color: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        init(_ rgb: UInt32) {
            red = UInt8((rgb >> 16) & 0xFF)
            green = UInt8((rgb >> 8) & 0xFF)
            blue = UInt8(rgb & 0xFF)
        }

        init(red: UInt8, green: UInt8, blue: UInt8) {
            (self.red, self.green, self.blue) = (red, green, blue)
        }

        func isNear(_ other: Color) -> Bool {
            let far = { (a: UInt8, b: UInt8) in abs(Int(a) - Int(b)) > 24 }
            return !far(red, other.red) && !far(green, other.green) && !far(blue, other.blue)
        }

        var isGrey: Bool {
            Int(max(red, green, blue)) - Int(min(red, green, blue)) <= 12
        }
    }

    struct Box: Equatable {
        var left: Int
        var right: Int
        var top: Int
        var bottom: Int
        var width: Int { right - left + 1 }
        var height: Int { bottom - top + 1 }
    }

    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.bytes = bytes
    }

    subscript(x: Int, y: Int) -> Color {
        let at = (y * width + x) * 4
        return Color(red: bytes[at], green: bytes[at + 1], blue: bytes[at + 2])
    }

    /// Whether the pixel is painted: a clipped corner is not, and would else read as black.
    private func isOpaque(_ x: Int, _ y: Int) -> Bool { bytes[(y * width + x) * 4 + 3] == 255 }

    func box(where matches: (Color) -> Bool) -> Box? {
        var found: Box?
        for y in 0..<height {
            for x in 0..<width where isOpaque(x, y) && matches(self[x, y]) {
                var box = found ?? Box(left: x, right: x, top: y, bottom: y)
                box.left = min(box.left, x)
                box.right = max(box.right, x)
                box.bottom = y
                found = box
            }
        }
        return found
    }

    func box(of color: UInt32) -> Box? {
        let wanted = Color(color)
        return box { $0.isNear(wanted) }
    }

    func shows(_ color: UInt32) -> Bool { box(of: color) != nil }

    /// How many pixels of the rows `rows` are near `color`.
    func count(of color: UInt32, rows: Range<Int>) -> Int {
        let wanted = Color(color)
        return rows.clamped(to: 0..<height).reduce(0) { total, y in
            total + (0..<width).count { isOpaque($0, y) && self[$0, y].isNear(wanted) }
        }
    }

    /// The box of `color` under row `top`.
    func box(of color: UInt32, under top: Int) -> Box? {
        let wanted = Color(color)
        var found: Box?
        for y in top..<height {
            for x in 0..<width where isOpaque(x, y) && self[x, y].isNear(wanted) {
                var box = found ?? Box(left: x, right: x, top: y, bottom: y)
                box.left = min(box.left, x)
                box.right = max(box.right, x)
                box.bottom = y
                found = box
            }
        }
        return found
    }

    // Under load a render can come out a level off in a few bytes; anything drawn differs by far more.
    static func == (lhs: FaceShot, rhs: FaceShot) -> Bool {
        guard lhs.width == rhs.width && lhs.height == rhs.height else { return false }
        return lhs.bytes == rhs.bytes
            || lhs.bytes.indices.allSatisfy { abs(Int(lhs.bytes[$0]) - Int(rhs.bytes[$0])) <= 2 }
    }

    /// Whether row `y` is that of `other`, under the same allowance.
    func hasRow(_ y: Int, of other: FaceShot, movedBy shift: Int = 0) -> Bool {
        (0..<width).allSatisfy { x in
            let (mine, theirs) = (self[x, y + shift], other[x, y])
            let off = { (a: UInt8, b: UInt8) in abs(Int(a) - Int(b)) > 2 }
            return !off(mine.red, theirs.red) && !off(mine.green, theirs.green) && !off(mine.blue, theirs.blue)
        }
    }
}

/// One solid colour per image kind, none of them a colour anything else on a face has.
enum RoleColor {
    static let logo: UInt32 = 0xE000E0
    static let icon: UInt32 = 0x00E0E0
    static let strip: UInt32 = 0xE0E000
    static let background: UInt32 = 0x20A020
    static let thumbnail: UInt32 = 0xE06000
    static let footer: UInt32 = 0x6000E0
}

func solidPng(_ color: UInt32, _ width: Int, _ height: Int) -> ImageBytes {
    let rgb = FaceShot.Color(color)
    let pixel: [UInt8] = [rgb.red, rgb.green, rgb.blue, 255]
    let rgba = [[UInt8]](repeating: pixel, count: width * height).flatMap { $0 }
    return ImageBytes(bytes: rgbaPng(width, height, rgba))
}

/// Every role, each in its own colour and about the shape PassKit asks for.
func everyRole() -> [ImageRole: ImageBytes] {
    [
        .logo: solidPng(RoleColor.logo, 100, 34),
        .icon: solidPng(RoleColor.icon, 29, 29),
        .strip: solidPng(RoleColor.strip, 375, 98),
        .background: solidPng(RoleColor.background, 18, 22),
        .thumbnail: solidPng(RoleColor.thumbnail, 90, 90),
        .footer: solidPng(RoleColor.footer, 286, 15),
    ]
}

struct FacePass {
    var type: PassType = .generic
    var organizationName = "Northwind"
    var expires: Int64?
    var voided = false
    var colors = PassColors(
        foreground: ColorValue(rgb: 0x101010), background: ColorValue(rgb: 0xC0D0F0),
        label: ColorValue(rgb: 0x203060))
    var header: [PassField] = []
    var primary: [PassField] = []
    var secondary: [PassField] = []
    var auxiliary: [PassField] = []
    var back: [PassField] = []
    var barcode: Barcode?
    var images: [ImageRole: ImageBytes] = [:]
    var logoText: String?
    var transitType: TransitType?

    var pass: Pass {
        Pass(
            type: type, serialNumber: "S", description: "D", organizationName: organizationName,
            expirationDate: expires.map { PassInstant(epochMillis: $0) }, voided: voided, colors: colors,
            frontFields: PassFields(header: header, primary: primary, secondary: secondary, auxiliary: auxiliary),
            backFields: back, barcode: barcode, images: images, logoText: logoText, transitType: transitType)
    }
}

func field(_ value: String, label: String? = "Label") -> PassField {
    PassField(key: "k", label: label, value: value)
}

extension FaceSlot {
    /// Every bound a face decodes at on a screen of `scale`.
    static func allBounds(scale: CGFloat) -> [ImageRenderBounds] {
        let slots = [
            CGSize(width: logoMaxWidth, height: logoHeight), footer, thumbnail,
            CGSize(width: stripWidth, height: stripHeight), CGSize(width: stripWidth, height: eventStripHeight),
        ]
        return slots.map { bounds($0.width, $0.height, scale: scale) } + [backgroundBounds]
    }
}

/// `images`, each decoded ahead at its own slot's bounds, so that it draws in the first frame.
@MainActor
func decodedCache(_ images: [ImageRole: ImageBytes], type: PassType) -> PassImageCache {
    let cache = PassImageCache()
    for (role, image) in images {
        let bounds = slotBounds(role.kind, type: type)
        _ = cache.lookup(image.bytes, bounds: bounds).keep(decodePassImage(image.bytes, bounds: bounds))
    }
    return cache
}

private func slotBounds(_ kind: ImageKind, type: PassType) -> ImageRenderBounds {
    switch kind {
    case .logo, .icon: return FaceSlot.bounds(FaceSlot.logoMaxWidth, FaceSlot.logoHeight, scale: 1)
    case .footer: return FaceSlot.bounds(FaceSlot.footer.width, FaceSlot.footer.height, scale: 1)
    case .thumbnail: return FaceSlot.bounds(FaceSlot.thumbnail.width, FaceSlot.thumbnail.height, scale: 1)
    case .strip: return FaceSlot.bounds(FaceSlot.stripWidth, FaceSlot.stripHeight(type), scale: 1)
    case .background: return FaceSlot.backgroundBounds
    }
}

enum WashColor {
    static let ground: UInt32 = 0xF4F4F4
    static let ink: UInt32 = 0x181818
}

let faceTheme = PassesSemantics(
    signatureBadge: SignatureBadgeColors(
        unsignedBackground: ArgbColor(argb: 0xFFFFE0E0), unsignedForeground: ArgbColor(argb: 0xFF101010),
        selfSignedBackground: ArgbColor(argb: 0xFFFFF0E0), selfSignedForeground: ArgbColor(argb: 0xFF101010),
        appleVerifiedBackground: ArgbColor(argb: 0xFFE0FFE0), appleVerifiedForeground: ArgbColor(argb: 0xFF101010),
        certChainIncompleteBackground: ArgbColor(argb: 0xFFFFFFE0),
        certChainIncompleteForeground: ArgbColor(argb: 0xFF101010)),
    expiredBadge: ExpiredBadgeStyle(
        pillBackground: ArgbColor(argb: 0xFFF2F2F2), pillForeground: ArgbColor(argb: 0xFF202020), scrimAlpha: 96,
        washGround: ArgbColor(argb: 0xFF00_0000 | WashColor.ground),
        washInk: ArgbColor(argb: 0xFF00_0000 | WashColor.ink)),
    securitySheet: SecuritySheetStyle(
        sheetBackground: ArgbColor(argb: 0xFFFFFFFF), emphasisBackground: ArgbColor(argb: 0xFFEFEFEF),
        emphasisForeground: ArgbColor(argb: 0xFF000000), bodyForeground: ArgbColor(argb: 0xFF202020),
        confirmContainer: ArgbColor(argb: 0xFF202020), confirmForeground: ArgbColor(argb: 0xFFFFFFFF),
        cancelForeground: ArgbColor(argb: 0xFF202020)))

@MainActor
func pixels(_ view: some View, width: CGFloat = 390) throws -> FaceShot {
    let content = view.frame(width: width).environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 1
    return try FaceShot(try #require(renderer.cgImage))
}

/// The face alone, its badge off unless asked for.
@MainActor
func face(
    _ face: FacePass, badge: Bool = false, userLabel: String? = nil, expiredShown: Bool = true,
    cached: Bool = true, displayFace: DisplayFace? = nil, size: DynamicTypeSize = .large,
    direction: LayoutDirection = .leftToRight, width: CGFloat = 390, theme: PassesSemantics = faceTheme
) throws -> FaceShot {
    let pass = face.pass
    let view = PassFront(
        pass: pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard(), userLabel: userLabel,
        nowEpochMillis: 1_800_000_000_000, showSignatureBadge: badge, showExpiredOverlay: expiredShown,
        imageCache: cached ? decodedCache(face.images, type: face.type) : nil)
    return try pixels(
        view.passesTheme(theme, displayFace: displayFace)
            .environment(\.dynamicTypeSize, size)
            .environment(\.layoutDirection, direction)
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0) ?? .current),
        width: width)
}
