import zlib

/// The most a kept profile inflates to. A larger one is passed over.
let maxProfileBytes = 256 * 1024
// The cap, with room for the name, the stream's framing and a profile stored uncompressed.
let maxProfileChunkBytes = maxProfileBytes + 1024

/// An iCCP chunk's profile read as a matrix and one tone curve, the shape of RGB display profiles.
/// `nil` for anything else, which the decode then passes over. A sampled curve is read as sRGB's.
func profileColorSpace(_ bytes: [UInt8], _ chunk: PngSpan) -> PngColorSpace? {
    inflatedProfile(bytes, chunk).flatMap(matrixAndCurve)
}

/// The profile of an iCCP chunk: a name, its terminator, method 0, then one whole stream within the cap.
private func inflatedProfile(_ bytes: [UInt8], _ chunk: PngSpan) -> [UInt8]? {
    let data = bytes[chunk.range]
    guard let nameEnd = data.prefix(80).firstIndex(of: 0), nameEnd + 2 <= data.endIndex, data[nameEnd + 1] == 0,
        let profile = inflateWhole(Array(data[(nameEnd + 2)...]))
    else { return nil }
    // A profile opens with its own length; one that declares another is not a profile.
    return profile.count >= 4 && readU32BigEndian(profile, 0) == profile.count ? profile : nil
}

/// One whole stream with nothing after it, inflating to at most `maxProfileBytes`; `nil` otherwise.
private func inflateWhole(_ stream: [UInt8]) -> [UInt8]? {
    var input = stream
    let inflater = ZlibInflater(windowBits: MAX_WBITS)
    var scratch = [UInt8](repeating: 0, count: 8 * 1024)
    var out: [UInt8] = []
    var consumed = 0
    var finished = false
    while !finished && out.count <= maxProfileBytes {
        let step = input.withUnsafeMutableBufferPointer { source in
            scratch.withUnsafeMutableBufferPointer { target in
                try? inflater.step(.init(rebasing: source[consumed...]), into: target)
            }
        }
        // No progress means the stream was cut short.
        guard let step, step.finished || step.consumed > 0 || step.produced > 0 else { return nil }
        consumed += step.consumed
        out += scratch[..<step.produced]
        finished = step.finished
    }
    return finished && consumed == stream.count && out.count <= maxProfileBytes ? out : nil
}

private func matrixAndCurve(_ profile: [UInt8]) -> PngColorSpace? {
    guard profile.count >= tagTableOffset, readU32BigEndian(profile, 16) == signature("RGB "),
        readU32BigEndian(profile, 20) == signature("XYZ "), let tags = tagTable(profile)
    else { return nil }
    let columns = ["rXYZ", "gXYZ", "bXYZ"].compactMap { tags[signature($0)].flatMap { xyzTag(profile, $0) } }
    let curves = ["rTRC", "gTRC", "bTRC"].compactMap { tags[signature($0)] }
    guard columns.count == 3, curves.count == 3,
        curves.allSatisfy({ profile[$0.range].elementsEqual(profile[curves[0].range]) }),
        let curve = curveTag(profile, curves[0])
    else { return nil }
    return plausibleRgb((0..<9).map { Float(columns[$0 / 3][$0 % 3]) }, curve)
}

/// Each tag's first entry, kept only when it lies inside the profile. `nil` for a table that does not fit.
private func tagTable(_ profile: [UInt8]) -> [Int64: PngSpan]? {
    let count = Int(readU32BigEndian(profile, tagTableOffset - 4))
    guard count <= (profile.count - tagTableOffset) / 12 else { return nil }
    var tags: [Int64: PngSpan] = [:]
    for entry in 0..<count {
        let at = tagTableOffset + entry * 12
        let name = readU32BigEndian(profile, at)
        let offset = Int(readU32BigEndian(profile, at + 4))
        let size = Int(readU32BigEndian(profile, at + 8))
        if offset + size <= profile.count && tags[name] == nil { tags[name] = PngSpan(start: offset, length: size) }
    }
    return tags
}

private func xyzTag(_ profile: [UInt8], _ tag: PngSpan) -> [Double]? {
    guard tag.length >= 20, readU32BigEndian(profile, tag.start) == signature("XYZ ") else { return nil }
    return (0..<3).map { s15Fixed16(profile, tag.start + 8 + $0 * 4) }
}

private func curveTag(_ profile: [UInt8], _ tag: PngSpan) -> PngTransfer? {
    guard tag.length >= 12 else { return nil }
    let curve: PngTransfer?
    switch readU32BigEndian(profile, tag.start) {
    case signature("curv"): curve = sampledCurve(profile, tag)
    case signature("para"): curve = parametricCurve(profile, tag)
    default: curve = nil
    }
    guard let t = curve, [t.a, t.b, t.c, t.d, t.e, t.f, t.g].allSatisfy(\.isFinite) else { return nil }
    return t
}

/// A curv tag: no entries is the identity, one is a gamma in u8.8, more is a table read as sRGB's curve.
private func sampledCurve(_ profile: [UInt8], _ tag: PngSpan) -> PngTransfer? {
    let entries = Int(readU32BigEndian(profile, tag.start + 8))
    guard entries <= (tag.length - 12) / 2 else { return nil }
    switch entries {
    case 0: return pureGamma(1)
    case 1: return pureGamma(Double(u16(profile, tag.start + 12)) / 256)
    default: return srgbTransfer
    }
}

/// A para tag, functions 0 to 4, in the form Y = (aX + b)^g + e for X >= d, cX + f below.
private func parametricCurve(_ profile: [UInt8], _ tag: PngSpan) -> PngTransfer? {
    let function = u16(profile, tag.start + 8)
    let counts = [1, 3, 4, 5, 7]
    guard function < counts.count, tag.length >= 12 + counts[function] * 4 else { return nil }
    let p = (0..<counts[function]).map { s15Fixed16(profile, tag.start + 12 + $0 * 4) }
    // The linear part is never reached when the break is below 0; 0 / 0 stays not a number.
    var breakPoint = 0.0
    if function == 1 || function == 2 {
        let root = -p[2] / p[1]
        breakPoint = root.isNaN ? root : max(0, root)
    }
    switch function {
    case 0: return pureGamma(p[0])
    case 1: return PngTransfer(a: p[1], b: p[2], c: 0, d: breakPoint, e: 0, f: 0, g: p[0])
    case 2: return PngTransfer(a: p[1], b: p[2], c: 0, d: breakPoint, e: p[3], f: p[3], g: p[0])
    case 3: return PngTransfer(a: p[1], b: p[2], c: p[3], d: p[4], e: 0, f: 0, g: p[0])
    default: return PngTransfer(a: p[1], b: p[2], c: p[3], d: p[4], e: p[5], f: p[6], g: p[0])
    }
}

private func s15Fixed16(_ bytes: [UInt8], _ offset: Int) -> Double {
    Double(Int32(truncatingIfNeeded: readU32BigEndian(bytes, offset))) / 65_536
}

private func u16(_ bytes: [UInt8], _ offset: Int) -> Int { Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) }

private func signature(_ name: String) -> Int64 { name.utf8.reduce(0) { $0 << 8 | Int64($1) } }

private let tagTableOffset = 132
