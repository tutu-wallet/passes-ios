/// `utf8`, which the JSON parser has accepted, with each number made a string of its own text. Keys and
/// structure are untouched, so parsing it again pairs every value with the same field.
internal func quotingJsonNumbers(_ utf8: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(utf8.count)
    var inString = false
    var escaped = false
    var inNumber = false
    for byte in utf8 {
        if inNumber, !isNumberByte(byte) {
            out.append(quote)
            inNumber = false
        }
        if inString {
            if !escaped, byte == quote { inString = false }
            escaped = !escaped && byte == 0x5C
        } else if byte == quote {
            inString = true
        } else if !inNumber, byte == 0x2D || (0x30...0x39).contains(byte) {
            out.append(quote)
            inNumber = true
        }
        out.append(byte)
    }
    if inNumber { out.append(quote) }
    return out
}

private let quote: UInt8 = 0x22

private func isNumberByte(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."),
        UInt8(ascii: "e"), UInt8(ascii: "E"):
        return true
    default:
        return false
    }
}
