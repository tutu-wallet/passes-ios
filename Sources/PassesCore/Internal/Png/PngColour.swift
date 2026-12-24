/// The colour space a PNG declares, in the format's order: a readable profile, else an sRGB chunk, else gAMA
/// and cHRM, else sRGB. Nothing here can refuse the image; what cannot be read is passed over.
func pngColorSpace(_ bytes: [UInt8], _ chunks: PngChunks) -> PngColorSpace {
    if let profile = chunks.profile, let space = profileColorSpace(bytes, profile) { return space }
    if chunks.srgb != nil { return .srgb }
    return chromaticColorSpace(bytes, gamma: chunks.gamma, chromaticities: chunks.chromaticities) ?? .srgb
}

/// From gAMA and cHRM, each taking sRGB's value when missing or unusable. `nil` when neither is usable.
private func chromaticColorSpace(_ bytes: [UInt8], gamma: PngSpan?, chromaticities: PngSpan?) -> PngColorSpace? {
    let transfer = gamma.map { readU32BigEndian(bytes, $0.start) }
        .flatMap { $0 > 0 ? pureGamma(pngUnit / Double($0)) : nil }
    let points = chromaticities.map { span in
        (0..<8).map { Double(readU32BigEndian(bytes, span.start + $0 * 4)) / pngUnit }
    }
    var matrix = points.flatMap(toXyzD50)
    if let candidate = matrix, plausibleRgb(candidate, srgbTransfer) == nil { matrix = nil }
    if transfer == nil && matrix == nil { return nil }
    return plausibleRgb(matrix ?? srgbD50, transfer ?? srgbTransfer)
}

/// A space only when its numbers could be a display's: a finite, invertible matrix that maps white to D50,
/// as ICC and cHRM spaces do, and an increasing curve.
func plausibleRgb(_ matrix: [Float], _ transfer: PngTransfer) -> PngColorSpace? {
    let values = matrix.map(Double.init)
    // Display colorants sit well inside 2; white may differ from D50 by rounding in a profile.
    guard values.count == 9, values.allSatisfy({ $0.isFinite && abs($0) <= 2.0 }) else { return nil }
    let whiteIsD50 = (0..<3).allSatisfy { row in
        let white: Double = values[row] + values[row + 3] + values[row + 6]
        return abs(white - d50[row]) <= 0.05
    }
    let columns = (0..<3).map { Array(values[($0 * 3)..<($0 * 3 + 3)]) }
    // A colorant with no luminance has no chromaticity.
    let luminous = columns.allSatisfy { $0[1] > 0 && $0.reduce(0, +) > 0 }
    guard whiteIsD50, luminous, Matrix3(columns: columns).inverse() != nil, isIncreasing(transfer) else { return nil }
    return .rgb(toXyzD50: matrix, transfer: transfer)
}

/// An increasing curve with a gamma above 0.
private func isIncreasing(_ t: PngTransfer) -> Bool {
    guard [t.a, t.b, t.c, t.d, t.e, t.f, t.g].allSatisfy(\.isFinite) else { return false }
    let constant = (t.d == 0 && t.a == 0) || (t.d >= 1 && t.c == 0) || (t.a == 0 && t.c == 0)
    return t.d >= 0 && t.d <= 1 && !constant && t.a >= 0 && t.c >= 0 && t.g > 0
}

/// RGB to XYZ under D50 from cHRM's order: white x, y, then red, green and blue x, y. Bradford
/// adapts the white point. `nil` for a point at y = 0 or a singular matrix.
func toXyzD50(_ points: [Double]) -> [Float]? {
    let xyz = (0..<4).compactMap { xyzOf(points[$0 * 2], points[$0 * 2 + 1]) }
    guard xyz.count == 4 else { return nil }
    let white = xyz[0]
    let primaries = Matrix3(columns: Array(xyz[1...]))
    // Each primary is scaled so that equal RGB gives the white point.
    guard let inverse = primaries.inverse(), let bradfordInverse = bradford.inverse() else { return nil }
    let toXyz = primaries * Matrix3(diagonal: inverse * white)
    let target = bradford * d50
    let source = bradford * white
    let adapt = bradfordInverse * Matrix3(diagonal: (0..<3).map { target[$0] / source[$0] }) * bradford
    let matrix = (adapt * toXyz).columnMajorFloats
    return matrix.allSatisfy(\.isFinite) ? matrix : nil
}

private func xyzOf(_ x: Double, _ y: Double) -> [Double]? {
    y <= 0 ? nil : [x / y, 1, (1 - x - y) / y]
}

func pureGamma(_ g: Double) -> PngTransfer { PngTransfer(a: 1, b: 0, c: 0, d: 0, e: 0, f: 0, g: g) }

/// sRGB's piecewise curve.
package let srgbTransfer = PngTransfer(a: 1 / 1.055, b: 0.055 / 1.055, c: 1 / 12.92, d: 0.04045, e: 0, f: 0, g: 2.4)

// White D65, then red, green and blue, as cHRM orders them.
private let srgbChromaticities = [0.3127, 0.3290, 0.64, 0.33, 0.30, 0.60, 0.15, 0.06]

// D50 from x = 0.345704, y = 0.358540.
private let d50 = [0.345704 / 0.358540, 1.0, (1.0 - 0.345704 - 0.358540) / 0.358540]

private let bradford = Matrix3([0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296])

private let srgbD50: [Float] = toXyzD50(srgbChromaticities) ?? []

private let pngUnit = 100_000.0

/// A 3 x 3 matrix held row by row.
private struct Matrix3 {
    private let m: [Double]

    init(_ m: [Double]) { self.m = m }

    init(columns: [[Double]]) { m = (0..<9).map { columns[$0 % 3][$0 / 3] } }

    init(diagonal v: [Double]) { m = [v[0], 0, 0, 0, v[1], 0, 0, 0, v[2]] }

    static func * (left: Matrix3, right: Matrix3) -> Matrix3 {
        var product = [Double](repeating: 0, count: 9)
        for i in 0..<9 {
            for k in 0..<3 { product[i] += left.m[i / 3 * 3 + k] * right.m[k * 3 + i % 3] }
        }
        return Matrix3(product)
    }

    static func * (left: Matrix3, v: [Double]) -> [Double] {
        var product = [0.0, 0.0, 0.0]
        for r in 0..<3 {
            for k in 0..<3 { product[r] += left.m[r * 3 + k] * v[k] }
        }
        return product
    }

    func inverse() -> Matrix3? {
        let cofactors: [Double] = (0..<9).map(cofactor)
        var determinant = 0.0
        for column in 0..<3 { determinant += m[column] * cofactors[column] }
        guard abs(determinant) > 1e-12, determinant.isFinite else { return nil }
        // The inverse is the transposed cofactor matrix over the determinant.
        var inverse = [Double](repeating: 0, count: 9)
        for i in 0..<9 { inverse[i] = cofactors[i % 3 * 3 + i / 3] / determinant }
        return Matrix3(inverse)
    }

    private func cofactor(_ i: Int) -> Double {
        let rows: [Int] = [0, 1, 2].filter { $0 != i / 3 }
        let columns: [Int] = [0, 1, 2].filter { $0 != i % 3 }
        let first: Double = m[rows[0] * 3 + columns[0]] * m[rows[1] * 3 + columns[1]]
        let second: Double = m[rows[0] * 3 + columns[1]] * m[rows[1] * 3 + columns[0]]
        let minor: Double = first - second
        return (i / 3 + i % 3) % 2 == 0 ? minor : -minor
    }

    var columnMajorFloats: [Float] { (0..<9).map { Float(m[$0 % 3 * 3 + $0 / 3]) } }
}
