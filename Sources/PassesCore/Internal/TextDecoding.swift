import Foundation

/// The text of a `manifest.json`, `pass.json` or `.strings` file: by byte order mark, else UTF-16 by
/// its NUL pattern, else UTF-8; `nil` if it does not decode. The mark is not part of the text.
internal func decodeText(_ bytes: [UInt8]) -> String? {
    if let mark = byteOrderMarks.first(where: { bytes.starts(with: $0.prefix) }) {
        return decodeStrict(bytes, mark.encoding, skipping: mark.prefix.count)
    }
    if let sniffed = sniffBomlessUtf16(bytes), let text = decodeStrict(bytes, sniffed, skipping: 0) {
        return text
    }
    return decodeStrict(bytes, .utf8, skipping: 0)
}

/// The UTF-8 form of decoded JSON text, which the limits and the parser both read. `nil` if it starts
/// with U+FEFF or has a NUL in its first four bytes, which `JSONSerialization` would read as UTF-16/32.
internal func jsonUtf8(_ text: String) -> [UInt8]? {
    let utf8 = Array(text.utf8)
    if utf8.starts(with: [0xEF, 0xBB, 0xBF]) || utf8.prefix(4).contains(0) { return nil }
    return utf8
}

private enum TextEncoding {
    case utf8, utf16LE, utf16BE, utf32LE, utf32BE
}

private func decodeStrict(_ bytes: [UInt8], _ encoding: TextEncoding, skipping skip: Int) -> String? {
    let body = bytes[skip...]
    switch encoding {
    case .utf8: return decodeUtf8(body)
    case .utf16LE: return decodeUtf16(body, bigEndian: false)
    case .utf16BE: return decodeUtf16(body, bigEndian: true)
    case .utf32LE: return decodeUtf32(body, bigEndian: false)
    case .utf32BE: return decodeUtf32(body, bigEndian: true)
    }
}

private func decodeUtf8(_ body: ArraySlice<UInt8>) -> String? {
    let text = utf8String(body)
    return text.utf8.elementsEqual(body) ? text : nil
}

private func decodeUtf16(_ body: ArraySlice<UInt8>, bigEndian: Bool) -> String? {
    guard body.count % 2 == 0 else { return nil }
    var units: [UInt16] = []
    units.reserveCapacity(body.count / 2)
    var i = body.startIndex
    while i < body.endIndex {
        let (a, b) = (UInt16(body[i]), UInt16(body[i + 1]))
        units.append(bigEndian ? (a << 8 | b) : (b << 8 | a))
        i += 2
    }
    var out = String.UnicodeScalarView()
    let failed = transcode(units.makeIterator(), from: UTF16.self, to: UTF32.self, stoppingOnError: true) {
        out.append(Unicode.Scalar($0)!)
    }
    return failed ? nil : String(out)
}

/// A surrogate pair written as two code points reads as that character; a lone one fails.
private func decodeUtf32(_ body: ArraySlice<UInt8>, bigEndian: Bool) -> String? {
    guard body.count % 4 == 0 else { return nil }
    var units: [UInt32] = []
    units.reserveCapacity(body.count / 4)
    var i = body.startIndex
    while i < body.endIndex {
        let word = body[i...].prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        units.append(bigEndian ? word : word.byteSwapped)
        i += 4
    }
    var out = String.UnicodeScalarView()
    var k = 0
    while k < units.count {
        var unit = units[k]
        k += 1
        if (0xD800...0xDBFF).contains(unit), k < units.count, (0xDC00...0xDFFF).contains(units[k]) {
            unit = 0x10000 + ((unit - 0xD800) << 10) + (units[k] - 0xDC00)
            k += 1
        }
        guard let scalar = Unicode.Scalar(unit) else { return nil }
        out.append(scalar)
    }
    return String(out)
}

/// ASCII-heavy UTF-16 puts a NUL in every other byte. Requiring that on at least half the sampled
/// units, and none at the other parity, keeps UTF-8 with a stray U+0000 as UTF-8.
private func sniffBomlessUtf16(_ bytes: [UInt8]) -> TextEncoding? {
    guard bytes.count >= 2, bytes.count % 2 == 0 else { return nil }
    let sample = min(bytes.count, utf16SniffBytes)
    var evenNuls = 0
    var oddNuls = 0
    for i in 0..<sample where bytes[i] == 0 {
        if i % 2 == 0 { evenNuls += 1 } else { oddNuls += 1 }
    }
    let units = sample / 2
    if evenNuls == 0, oddNuls * 2 >= units { return .utf16LE }
    if oddNuls == 0, evenNuls * 2 >= units { return .utf16BE }
    return nil
}

private let utf16SniffBytes = 64

// UTF-32LE before UTF-16LE: their marks share a two-byte prefix.
private let byteOrderMarks: [(prefix: [UInt8], encoding: TextEncoding)] = [
    ([0x00, 0x00, 0xFE, 0xFF], .utf32BE),
    ([0xFF, 0xFE, 0x00, 0x00], .utf32LE),
    ([0xEF, 0xBB, 0xBF], .utf8),
    ([0xFE, 0xFF], .utf16BE),
    ([0xFF, 0xFE], .utf16LE),
]

/// Repairing decode, for bytes already known to be valid UTF-8; no Foundation, so no mark is dropped.
internal func utf8String(_ bytes: some Collection<UInt8>) -> String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: bytes, as: UTF8.self)
}
