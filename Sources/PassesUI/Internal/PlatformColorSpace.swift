import CoreGraphics
import Foundation
import PassesCore

/// The platform's named space when the numbers match one, else a space built from them; sRGB for numbers
/// that cannot be stated to the platform.
func platformColorSpace(_ space: PngColorSpace) -> CGColorSpace {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard case .rgb(let matrix, let transfer) = space else { return srgb }
    let isSrgbCurve = matches(transfer, srgbTransfer)
    if isSrgbCurve && matches(matrix, srgbD50) { return srgb }
    if isSrgbCurve && matches(matrix, displayP3D50), let named = CGColorSpace(name: CGColorSpace.displayP3) {
        return named
    }
    guard let profile = matrixProfile(matrix, transfer) else { return srgb }
    return CGColorSpace(iccData: profile as CFData) ?? srgb
}

/// A version 4 RGB display profile written here from the numbers alone: three colorants and one parametric
/// curve. `nil` when a number does not fit the profile's 16.16 fixed point, or the gamma rounds to 0.
func matrixProfile(_ matrix: [Float], _ t: PngTransfer) -> Data? {
    guard let colorants = fixed(matrix.map(Double.init)), let curve = fixed([t.g, t.a, t.b, t.c, t.d, t.e, t.f]),
        curve[0] != 0, matrix.count == 9
    else { return nil }
    func xyz(_ values: [UInt32]) -> Data { ascii("XYZ ") + u32([0]) + u32(values) }
    let text = ascii("mluc") + u32([0, 1, 12]) + ascii("enUS") + u32([6, 28]) + Data([0, 80, 0, 78, 0, 71])
    // Function 4 is the whole of `PngTransfer`'s form.
    let para = ascii("para") + u32([0, 0x0004_0000]) + u32(curve)
    let tags: [(String, Data)] = [
        ("desc", text), ("cprt", text), ("wtpt", xyz(d50)),
        ("rXYZ", xyz(Array(colorants[0..<3]))), ("gXYZ", xyz(Array(colorants[3..<6]))),
        ("bXYZ", xyz(Array(colorants[6..<9]))), ("rTRC", para), ("gTRC", para), ("bTRC", para),
    ]
    var table = u32([UInt32(tags.count)])
    var body = Data()
    let dataStart = 128 + 4 + tags.count * 12
    for (name, data) in tags {
        table += ascii(name) + u32([UInt32(dataStart + body.count), UInt32(data.count)])
        body += data
        body += Data(count: (4 - body.count % 4) % 4)
    }
    var header = u32([UInt32(dataStart + body.count), 0, 0x0400_0000]) + ascii("mntrRGB XYZ ")
    header += Data(count: 12) + ascii("acsp") + Data(count: 28) + u32(d50)
    header += Data(count: 128 - header.count)
    return header + table + body
}

private func fixed(_ values: [Double]) -> [UInt32]? {
    let scaled = values.map { ($0 * 65_536).rounded() }
    guard scaled.allSatisfy({ $0 >= Double(Int32.min) && $0 <= Double(Int32.max) }) else { return nil }
    return scaled.map { UInt32(bitPattern: Int32($0)) }
}

private func u32(_ values: [UInt32]) -> Data {
    Data(values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } })
}

private func ascii(_ text: String) -> Data { Data(text.utf8) }

private func matches(_ a: [Float], _ b: [Float]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-3 }
}

private func matches(_ a: PngTransfer, _ b: PngTransfer) -> Bool {
    zip([a.a, a.b, a.c, a.d, a.e, a.f, a.g], [b.a, b.b, b.c, b.d, b.e, b.f, b.g])
        .allSatisfy { abs($0 - $1) < 1e-3 }
}

// The profile illuminant, D50.
private let d50: [UInt32] = [0x0000_F6D6, 0x0001_0000, 0x0000_D32D]

// Column-major, Bradford-adapted to D50.
private let srgbD50: [Float] = [
    0.4360747, 0.2225045, 0.0139322, 0.3850649, 0.7168786, 0.0971045, 0.1430804, 0.0606169, 0.7141733,
]
private let displayP3D50: [Float] = [
    0.515102, 0.241182, -0.001050, 0.291965, 0.692236, 0.041882, 0.157153, 0.066582, 0.784378,
]
