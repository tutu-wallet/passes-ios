import Foundation

/// Keys of the top-level object in source order, a repeated key at its first position. One pass
/// over the UTF-8 bytes the parser also reads; the input is already known to be valid JSON.
internal func topLevelJsonKeys(_ utf8: [UInt8]) -> [String] {
    var scanner = TopLevelKeyScanner(collect: true)
    for byte in utf8 { scanner.consume(byte) }
    return scanner.keys
}

/// Whether the top-level object has more than `limit` keys, counted on the bytes with no string built.
internal func hasMoreTopLevelKeys(than limit: Int, _ utf8: [UInt8]) -> Bool {
    var scanner = TopLevelKeyScanner(collect: false)
    for byte in utf8 {
        scanner.consume(byte)
        if scanner.count > limit { return true }
    }
    return false
}

private struct TopLevelKeyScanner {
    private(set) var keys: [String] = []
    private(set) var count = 0
    private let collect: Bool
    private var seen = Set<String>()
    private var depth = 0
    private var inString = false
    private var escape = false
    private var expectKey = false
    private var capturing = false
    private var raw: [UInt8] = []

    init(collect: Bool) { self.collect = collect }

    mutating func consume(_ b: UInt8) {
        if inString { consumeInString(b) } else { consumeOutsideString(b) }
    }

    private mutating func consumeInString(_ b: UInt8) {
        if escape {
            escape = false
            if capturing { raw.append(b) }
        } else if b == 0x5C {
            escape = true
            if capturing { raw.append(b) }
        } else if b == 0x22 {
            inString = false
            if capturing { finishKey() }
        } else if capturing {
            raw.append(b)
        }
    }

    private mutating func consumeOutsideString(_ b: UInt8) {
        switch b {
        case 0x22:
            inString = true
            let isKey = depth == 1 && expectKey
            if isKey { count += 1 }
            capturing = isKey && collect
            expectKey = false
            raw.removeAll(keepingCapacity: true)
        case 0x7B, 0x5B:
            depth += 1
            expectKey = depth == 1 && b == 0x7B
        case 0x7D, 0x5D:
            depth -= 1
        case 0x2C:
            expectKey = depth == 1
        default:
            break
        }
    }

    private mutating func finishKey() {
        capturing = false
        var key = decodeJsonStringBody(raw)
        // JSONSerialization drops a leading U+FEFF from a key.
        if key.unicodeScalars.first?.value == 0xFEFF { key.unicodeScalars.removeFirst() }
        if seen.insert(key).inserted { keys.append(key) }
    }
}

package func decodeJsonStringBody(_ raw: [UInt8]) -> String {
    guard raw.contains(0x5C) else { return utf8String(raw) }
    var units: [UInt16] = []
    var i = 0
    while i < raw.count {
        if raw[i] != 0x5C {
            let start = i
            while i < raw.count, raw[i] != 0x5C { i += 1 }
            units.append(contentsOf: utf8String(raw[start..<i]).utf16)
            continue
        }
        i += 1
        guard i < raw.count else { break }
        let c = raw[i]
        i += 1
        if c == 0x75 {
            let hex = raw[i..<min(i + 4, raw.count)]
            units.append(UInt16(utf8String(hex), radix: 16) ?? 0xFFFD)
            i += 4
        } else {
            units.append(simpleEscape(c))
        }
    }
    return String(decoding: units, as: UTF16.self)
}

private func simpleEscape(_ c: UInt8) -> UInt16 {
    switch c {
    case 0x62: return 0x08
    case 0x66: return 0x0C
    case 0x6E: return 0x0A
    case 0x72: return 0x0D
    case 0x74: return 0x09
    default: return UInt16(c)
    }
}
