import Foundation

/// Outcome of running `parseStrings` over a single `<locale>.lproj/pass.strings` payload.
/// Internal only; `DefaultPassParser` decides what a `failed` means for the pass.
internal enum StringsResult: Equatable {
    case ok(LocalizedStrings)
    case failed(StringsFailure)
}

/// Why `parseStrings` rejected a payload. A structural arm drops that one locale; `valueTooLong`,
/// `textTooLong`, `tooManyEntries` and `tooMuchText` are resource-limit trips and fail the pass.
internal enum StringsFailure: Error, Equatable {
    case invalidEncoding
    case unterminatedString
    case unterminatedComment
    case badStructure
    case badEscape
    case valueTooLong
    case textTooLong
    case tooManyEntries
    case tooMuchText
}

/// Parses one `.strings` file in source order, a repeated key keeping its last value, capped as it is read.
/// Files outside the grammar drop their locale; a key with too long a mark run is left out.
internal func parseStrings(_ bytes: [UInt8], config: ParserConfig) -> StringsResult {
    var read = 0
    return parseStrings(bytes, config: config, read: &read)
}

/// `read` counts the units of every key and value, repeats included, across the files it is passed to.
internal func parseStrings(_ bytes: [UInt8], config: ParserConfig, read: inout Int) -> StringsResult {
    guard let text = decodeText(bytes) else {
        return .failed(.invalidEncoding)
    }
    let lexer = StringsLexer(text, config: config, read: read)
    defer { read = lexer.unitsRead }
    do {
        let strings = try lexer.parse()
        return .ok(strings)
    } catch let failure as StringsFailure {
        return .failed(failure)
    } catch {
        return .failed(.invalidEncoding)
    }
}

/// Conservative UTF-8 byte count for a single UTF-16 code unit. Surrogate halves count as 3
/// bytes each - a real surrogate-pair codepoint encodes to 4 UTF-8 bytes, so this overcounts by
/// 2 for a supplementary-plane character. The overcount is deliberate: this guards "is this
/// string under the cap," and a conservative upper bound never lets an over-budget string
/// through. Not suitable for serialization sizing.
private func utf8Bytes(_ codeUnit: UInt16) -> Int {
    let code = Int(codeUnit)
    if code < utf8TwoByteThreshold { return 1 }
    if code < utf8ThreeByteThreshold { return 2 }
    return 3
}

/// Single-pass lexer over the file's UTF-16 code units. Working in UTF-16 (rather than `[Character]`)
/// keeps the `\Uxxxx` surrogate handling direct: an escape produces code units, and lone
/// surrogates are detectable per unit.
private final class StringsLexer {
    private let units: [UInt16]
    private let config: ParserConfig
    private var pos = 0
    private var entriesRead = 0
    private(set) var unitsRead: Int

    init(_ text: String, config: ParserConfig, read: Int) {
        self.units = Array(text.utf16)
        self.config = config
        unitsRead = read
    }

    func parse() throws -> LocalizedStrings {
        var map: [String: String] = [:]
        while true {
            try skipWhitespaceAndComments()
            if pos >= units.count { break }
            let key = try readQuotedString(maxBytes: Int.max)
            try consumeAfterWhitespace(EQUALS)
            let value = try readQuotedString(maxBytes: config.maxJsonStringBytes)
            try consumeAfterWhitespace(SEMICOLON)
            entriesRead += 1
            if entriesRead > config.maxStringsEntries { throw StringsFailure.tooManyEntries }
            unitsRead += key.utf16.count + value.utf16.count
            if unitsRead > config.maxStringsChars { throw StringsFailure.tooMuchText }
            guard TextBounds.hasBoundedMarkRuns(key) else { continue }
            map[key] = TextBounds.shorteningRuns(value)
        }
        return LocalizedStrings(entries: map)
    }

    private func skipWhitespaceAndComments() throws {
        while pos < units.count {
            let c = units[pos]
            let next = pos + 1 < units.count ? units[pos + 1] : nil
            if isWhitespace(c) {
                pos += 1
            } else if c == SLASH, next == SLASH {
                skipLineComment()
            } else if c == SLASH, next == STAR {
                try skipBlockComment()
            } else {
                return
            }
        }
    }

    private func skipLineComment() {
        pos += 2
        while pos < units.count, units[pos] != LF, units[pos] != CR { pos += 1 }
        if pos < units.count { pos += 1 }
    }

    private func skipBlockComment() throws {
        pos += 2
        var found = false
        while !found, pos + 1 < units.count {
            if units[pos] == STAR, units[pos + 1] == SLASH {
                pos += 2
                found = true
            } else {
                pos += 1
            }
        }
        if !found { throw StringsFailure.unterminatedComment }
    }

    private func readQuotedString(maxBytes: Int) throws -> String {
        try skipWhitespaceAndComments()
        guard pos < units.count, units[pos] == QUOTE else { throw StringsFailure.badStructure }
        pos += 1
        var out: [UInt16] = []
        var byteCount = 0
        while pos < units.count {
            if out.count > config.maxValueChars { throw StringsFailure.textTooLong }
            let c = units[pos]
            if c == QUOTE {
                pos += 1
                return String(decoding: out, as: UTF16.self)
            } else if c == BACKSLASH {
                let escaped = try readEscape()
                for unit in escaped { byteCount = try bumpByteCount(byteCount, utf8Bytes(unit), maxBytes) }
                out.append(contentsOf: escaped)
            } else {
                pos += 1
                byteCount = try bumpByteCount(byteCount, utf8Bytes(c), maxBytes)
                out.append(c)
            }
        }
        throw StringsFailure.unterminatedString
    }

    private func bumpByteCount(_ current: Int, _ delta: Int, _ max: Int) throws -> Int {
        let next = current + delta
        if next > max { throw StringsFailure.valueTooLong }
        return next
    }

    private func consumeAfterWhitespace(_ expected: UInt16) throws {
        try skipWhitespaceAndComments()
        guard pos < units.count, units[pos] == expected else { throw StringsFailure.badStructure }
        pos += 1
    }

    /// Returns the decoded escape as code units: one for bare escapes, two for a `\Uxxxx\Uxxxx`
    /// surrogate pair. Returning a sequence lets the unicode-escape path emit a surrogate pair
    /// atomically so the caller appends and counts both halves uniformly.
    private func readEscape() throws -> [UInt16] {
        pos += 1
        guard pos < units.count else { throw StringsFailure.badEscape }
        let c = units[pos]
        switch c {
        case BACKSLASH, QUOTE:
            pos += 1
            return [c]
        case lowerN:
            pos += 1
            return [LF]
        case lowerR:
            pos += 1
            return [CR]
        case lowerT:
            pos += 1
            return [TAB]
        case upperU:
            return try readUnicodeEscape()
        default:
            throw StringsFailure.badEscape
        }
    }

    /// Decodes one or two `\Uxxxx` escapes. Apple writes supplementary-plane codepoints as
    /// paired `\U<high>\U<low>` surrogates; the BMP path stops after one. Lone surrogates are
    /// `badEscape` - emitting them would produce malformed UTF-16 that surfaces unpredictably at
    /// any downstream UTF-8 re-encoding.
    private func readUnicodeEscape() throws -> [UInt16] {
        pos += 1
        let first = try readUnicodeCodeUnit()
        if isLowSurrogate(first) { throw StringsFailure.badEscape }
        if !isHighSurrogate(first) { return [first] }
        let partnerOk =
            pos + surrogatePartnerPrefixLen <= units.count
            && units[pos] == BACKSLASH
            && units[pos + 1] == upperU
        if !partnerOk { throw StringsFailure.badEscape }
        pos += surrogatePartnerPrefixLen
        let low = try readUnicodeCodeUnit()
        if !isLowSurrogate(low) { throw StringsFailure.badEscape }
        return [first, low]
    }

    private func readUnicodeCodeUnit() throws -> UInt16 {
        guard pos + unicodeEscapeHexDigits <= units.count else { throw StringsFailure.badEscape }
        var value = 0
        for i in 0..<unicodeEscapeHexDigits {
            guard let scalar = Unicode.Scalar(units[pos + i]),
                let digit = Character(scalar).hexDigitValue
            else { throw StringsFailure.badEscape }
            value = (value << 4) | digit
        }
        pos += unicodeEscapeHexDigits
        return UInt16(value)
    }
}

private func isWhitespace(_ c: UInt16) -> Bool {
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C
}

private func isHighSurrogate(_ c: UInt16) -> Bool { c >= 0xD800 && c <= 0xDBFF }
private func isLowSurrogate(_ c: UInt16) -> Bool { c >= 0xDC00 && c <= 0xDFFF }

private let SLASH: UInt16 = 0x2F
private let STAR: UInt16 = 0x2A
private let QUOTE: UInt16 = 0x22
private let BACKSLASH: UInt16 = 0x5C
private let EQUALS: UInt16 = 0x3D
private let SEMICOLON: UInt16 = 0x3B
private let LF: UInt16 = 0x0A
private let CR: UInt16 = 0x0D
private let TAB: UInt16 = 0x09
private let lowerN: UInt16 = 0x6E
private let lowerR: UInt16 = 0x72
private let lowerT: UInt16 = 0x74
private let upperU: UInt16 = 0x55

private let unicodeEscapeHexDigits = 4
private let surrogatePartnerPrefixLen = 2
private let utf8TwoByteThreshold = 0x80
private let utf8ThreeByteThreshold = 0x800
