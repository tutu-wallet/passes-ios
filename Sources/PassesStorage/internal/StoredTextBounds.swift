import Foundation
import PassesCore

/// The parser's default text caps, held on rows as they load. Nothing on disk is rewritten.
enum StoredTextBounds {
    static func name(_ text: String) -> String {
        let bounded = TextBounds.shorteningRuns(text)
        let limit = ParserConfig.defaultMaxNameChars
        guard bounded.utf16.count > limit else { return bounded }
        return String(TextBounds.prefix(of: bounded, under: limit)) + TextBounds.ellipsis
    }

    /// A label or alt text, which unlike an identifying name never ends inside a number.
    static func label(_ text: String) -> String {
        TextBounds.shortened(TextBounds.shorteningRuns(text), to: ParserConfig.defaultMaxNameChars)
    }

    static func value(_ text: String) -> String {
        TextBounds.shortened(TextBounds.shorteningRuns(text), to: ParserConfig.defaultMaxValueChars)
    }

    /// The fields shortened so the pass's own text fits the default total, labels whole where they can be.
    static func total(_ pass: Pass) -> Pass {
        let limit = ParserConfig.defaultMaxPassTextChars
        let fields = pass.allFields
        let labels = fields.map { TextBounds.drawnUnits($0.label ?? "") }
        let ellipses = fields.reduce(0) { $0 + ($1.value.isEmpty ? 0 : 1) }
        let wholeLabels = labels.reduce(ellipses, +) <= limit
        let floor = { (units: Int) in wholeLabels ? units : min(units, 1) }
        var room = limit
        // What later texts need at the least.
        var held = labels.reduce(ellipses) { $0 + floor($1) }
        func fit(_ text: String, atLeast: Int) -> String {
            held -= atLeast
            var kept = text
            let available = room - held
            if TextBounds.drawnUnits(text) > available {
                kept = TextBounds.cut(text[..<end(of: text, within: available - 1)])
            }
            room -= TextBounds.drawnUnits(kept)
            return kept
        }
        let bounded = { (field: PassField) -> PassField in
            let label = field.label.map { fit($0, atLeast: floor(TextBounds.drawnUnits($0))) }
            let value = fit(field.value, atLeast: field.value.isEmpty ? 0 : 1)
            return PassField(key: field.key, label: label, value: value, textAlignment: field.textAlignment)
        }
        let front = pass.frontFields
        let header = front.header.map(bounded)
        let primary = front.primary.map(bounded)
        let secondary = front.secondary.map(bounded)
        let auxiliary = front.auxiliary.map(bounded)
        return Pass(
            type: pass.type, serialNumber: pass.serialNumber, description: pass.description,
            organizationName: pass.organizationName, expirationDate: pass.expirationDate, voided: pass.voided,
            colors: pass.colors,
            frontFields: PassFields(header: header, primary: primary, secondary: secondary, auxiliary: auxiliary),
            backFields: pass.backFields.map(bounded), barcode: pass.barcode, images: pass.images,
            locales: pass.locales)
    }

    /// The end of the whole characters of `text` that count no more than `units`.
    private static func end(of text: String, within units: Int) -> String.Index {
        var used = 0
        var end = text.startIndex
        for index in text.unicodeScalars.indices {
            used += TextBounds.drawnUnits(text.unicodeScalars[index])
            if used > units { break }
            end = text.unicodeScalars.index(after: index)
        }
        return end < text.endIndex ? text.index(before: text.index(after: end)) : end
    }

    /// A longer message fits no symbology, so it is emptied; no code is drawn and the alt text stays.
    static func message(_ text: String) -> String {
        text.utf16.count > ParserConfig.defaultMaxValueChars ? "" : text
    }

    /// A stored table with long values shortened and over-cap keys left out; nil if too many are left.
    static func strings(fromJSON data: Data) throws -> [String: String]? {
        var entries: [String: String] = [:]
        var scanner = FlatObjectScanner(bytes: [UInt8](data))
        while let (rawKey, rawValue) = try scanner.next() {
            let key = decodeJsonStringBody(rawKey)
            guard key.utf16.count <= ParserConfig.defaultMaxValueChars, TextBounds.hasBoundedMarkRuns(key)
            else { continue }
            entries[key] = self.value(decodeJsonStringBody(rawValue))
            if entries.count > ParserConfig.defaultMaxStringsEntries { return nil }
        }
        return entries
    }
}

/// The raw string bodies of a JSON object of strings, in order, repeated keys included.
private struct FlatObjectScanner {
    let bytes: [UInt8]
    private var position = 0
    private var started = false

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func next() throws -> (key: [UInt8], value: [UInt8])? {
        if !started {
            try expect(0x7B)
            started = true
            if peek() == 0x7D { return nil }
        } else if peek() == 0x7D {
            return nil
        } else {
            try expect(0x2C)
        }
        let key = try string()
        try expect(0x3A)
        return (key, try string())
    }

    private mutating func peek() -> UInt8? {
        while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) { position += 1 }
        return position < bytes.count ? bytes[position] : nil
    }

    private mutating func expect(_ byte: UInt8) throws {
        guard peek() == byte else { throw corrupted() }
        position += 1
    }

    private mutating func string() throws -> [UInt8] {
        try expect(0x22)
        let start = position
        while position < bytes.count, bytes[position] != 0x22 {
            position += bytes[position] == 0x5C ? 2 : 1
        }
        guard position < bytes.count else { throw corrupted() }
        defer { position += 1 }
        return Array(bytes[start..<position])
    }

    private func corrupted() -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Not an object of strings"))
    }
}
