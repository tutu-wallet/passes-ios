import Foundation

/// Depth, string-length and key ceilings over UTF-8 bytes only: callers pass the decoded text's UTF-8 form.
/// Well-formedness is not checked here; the typed parse rejects bad JSON.
internal func enforceJsonLimits(_ bytes: [UInt8], config: ParserConfig) -> PassJsonFailure? {
    var state = JsonLimitTokenizer(config: config)
    var i = 0
    while i < bytes.count, state.failure == nil {
        state.consume(bytes[i])
        i += 1
    }
    return state.failure
}

private struct JsonLimitTokenizer {
    private let maxDepth: Int
    private let maxStringBytes: Int
    private let maxKeys: Int
    private(set) var failure: PassJsonFailure?

    private var depth = 0
    private var inString = false
    private var stringByteCount = 0
    private var escape = false
    /// One entry per open container, true for an object.
    private var containers: [Bool] = []
    private var expectKey = false
    private var inKey = false
    private var keyCount = 0
    private var key: [UInt8] = []

    init(config: ParserConfig) {
        maxDepth = config.maxJsonDepth
        maxStringBytes = config.maxJsonStringBytes
        maxKeys = config.maxJsonKeys
    }

    mutating func consume(_ b: UInt8) {
        if inString { consumeInString(b) } else { consumeOutsideString(b) }
    }

    private mutating func consumeInString(_ b: UInt8) {
        if escape {
            escape = false
            bumpStringByte(b)
        } else if b == BACKSLASH {
            escape = true
            bumpStringByte(b)
        } else if b == doubleQuote {
            inString = false
            if inKey { checkKey() }
        } else {
            bumpStringByte(b)
        }
    }

    private mutating func consumeOutsideString(_ b: UInt8) {
        switch b {
        case doubleQuote:
            startString()
        case LBRACE, LBRACKET:
            depth += 1
            if depth > maxDepth { failure = .jsonDepthExceeded }
            containers.append(b == LBRACE)
            expectKey = b == LBRACE
        // Clamp at zero. Stray leading closers ("}}}{...") would otherwise drive depth negative
        // then climb back, leaving the peak at maxDepth + leadingClosers; keeping the invariant
        // 0 <= depth <= maxDepth is cheap. The typed parse rejects the mismatched JSON anyway.
        case RBRACE, RBRACKET:
            if depth > 0 { depth -= 1 }
            _ = containers.popLast()
        case COMMA:
            expectKey = containers.last == true
        default:
            break
        }
    }

    private mutating func startString() {
        inString = true
        stringByteCount = 0
        inKey = expectKey
        expectKey = false
        guard inKey else { return }
        key.removeAll(keepingCapacity: true)
        keyCount += 1
        if keyCount > maxKeys { failure = .textTooLong(limit: .jsonKeyCount) }
    }

    private mutating func bumpStringByte(_ b: UInt8) {
        stringByteCount += 1
        if stringByteCount > maxStringBytes { failure = .jsonStringTooLong }
        guard inKey else { return }
        // An escape spends at most six bytes on one byte of key.
        if key.count < TextBounds.maxKeyBytes * 6 {
            key.append(b)
        } else {
            failure = .textTooLong(limit: .nameLength)
        }
    }

    private mutating func checkKey() {
        inKey = false
        let decoded = decodeJsonStringBody(key)
        if decoded.utf8.count > TextBounds.maxKeyBytes || !TextBounds.hasBoundedMarkRuns(decoded) {
            failure = .textTooLong(limit: .nameLength)
        }
    }
}

private let COMMA: UInt8 = 0x2C
private let doubleQuote: UInt8 = 0x22
private let BACKSLASH: UInt8 = 0x5C
private let LBRACE: UInt8 = 0x7B
private let RBRACE: UInt8 = 0x7D
private let LBRACKET: UInt8 = 0x5B
private let RBRACKET: UInt8 = 0x5D
