import Foundation

/// Bounds on pass text, applied before the text is parsed or compared.
package enum TextBounds {
    /// Longest JSON key or archive entry name, in bytes.
    package static let maxKeyBytes = ZipStreamReader.maxNameBytes
    /// Longest run of combining marks.
    package static let maxMarkRun = 30

    /// Most scalars in a row that attach to the character before them, and most regional indicators.
    package static let maxAttachedRun = 30
    package static let maxFlagRun = 128

    /// `text` with the rest of any longer run dropped, in one pass; unchanged, byte for byte, without one.
    package static func shorteningRuns(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        var attached = 0
        var flags = 0
        var dropped = false
        for scalar in text.unicodeScalars {
            // Judged after the last character kept, so that a second pass finds nothing more to drop.
            let run = attaches(scalar, after: kept.last) ? attached + 1 : 0
            let row = isFlag(scalar) ? flags + 1 : 0
            if run <= maxAttachedRun, row <= maxFlagRun {
                kept.append(scalar)
                (attached, flags) = (run, row)
                continue
            }
            dropped = true
            // A joiner left at the cut would join what follows onto the run.
            guard kept.last == zeroWidthJoiner else { continue }
            while kept.last == zeroWidthJoiner { kept.removeLast() }
            (attached, flags) = runs(endingIn: kept)
        }
        return dropped ? String(kept) : text
    }

    /// The attached run and the flags that `kept` ends in.
    private static func runs(endingIn kept: String.UnicodeScalarView) -> (attached: Int, flags: Int) {
        var attached = 0
        var index = kept.endIndex
        while index > kept.startIndex {
            let at = kept.index(before: index)
            let previous = at > kept.startIndex ? kept[kept.index(before: at)] : nil
            guard attaches(kept[at], after: previous) else { break }
            attached += 1
            index = at
        }
        return (attached, kept.reversed().prefix(while: isFlag).count)
    }

    private static func isFlag(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F1E6...0x1F1FF).contains(scalar.value)
    }

    /// Marks, extenders, joiners, runs of prepending signs or leading jamo, jamo vowels and finals,
    /// pictures after a joiner and two spacing vowel letters.
    package static func attaches(_ scalar: Unicode.Scalar, after previous: Unicode.Scalar?) -> Bool {
        let value = scalar.value
        if value < 0x300 { return false }
        if prepended.contains(value), previous.map({ prepended.contains($0.value) }) == true { return true }
        let properties = scalar.properties
        if previous == zeroWidthJoiner, properties.isEmoji || properties.generalCategory == .otherSymbol { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: break
        }
        if properties.isGraphemeExtend || properties.isEmojiModifier || scalar == zeroWidthJoiner { return true }
        if value == 0x0E33 || value == 0x0EB3 { return true }
        if isLeadingJamo(value) { return previous.map { isLeadingJamo($0.value) } ?? false }
        return (0x1160...0x11FF).contains(value) || (0xD7B0...0xD7FF).contains(value)
    }

    /// Grapheme_Cluster_Break=Prepend, which the standard library does not expose; one attaches to another.
    private static let prepended: Set<UInt32> = [
        0x0600, 0x0601, 0x0602, 0x0603, 0x0604, 0x0605, 0x06DD, 0x070F, 0x0890, 0x0891, 0x08E2, 0x0D4E,
        0x110BD, 0x110CD, 0x111C2, 0x111C3, 0x113D1, 0x1193F, 0x11941, 0x11A3A, 0x11A84, 0x11A85, 0x11A86,
        0x11A87, 0x11A88, 0x11A89, 0x11D46, 0x11F02,
    ]

    private static let zeroWidthJoiner: Unicode.Scalar = "\u{200D}"

    private static func isLeadingJamo(_ value: UInt32) -> Bool {
        (0x1100...0x115F).contains(value) || (0xA960...0xA97F).contains(value)
    }

    /// What one line break counts for towards `maxPassTextChars`.
    package static let lineBreakUnits = 40

    /// UTF-16 units of `text`, a line break counting `lineBreakUnits` and CRLF as one break.
    package static func drawnUnits(_ text: String) -> Int {
        var units = 0
        var afterReturn = false
        for scalar in text.unicodeScalars {
            if !(afterReturn && scalar == "\n") { units += drawnUnits(scalar) }
            afterReturn = scalar == "\r"
        }
        return units
    }

    package static func drawnUnits(_ scalar: Unicode.Scalar) -> Int {
        if isLineBreak(scalar) { return lineBreakUnits }
        // Thai and Lao vowel sign am.
        return scalar.value == 0x0E33 || scalar.value == 0x0EB3 ? vowelAmUnits : scalar.utf16.count
    }

    private static let vowelAmUnits = 4

    /// `text` within `limit` UTF-16 units, cut between characters and marked with an ellipsis.
    package static func shortened(_ text: String, to limit: Int) -> String {
        text.utf16.count > limit ? cut(prefix(of: text, under: limit)) : text
    }

    /// Ends at a space near the end, then before any digits, so no number is left shorter than it was.
    package static func cut(_ prefix: Substring) -> String {
        var kept = prefix
        let space = kept.unicodeScalars.lastIndex { $0.properties.isWhitespace }
        if let space, kept[space...].utf16.count <= spaceWindow { kept = kept[..<space] }
        while !kept.isEmpty {
            let last = kept.index(before: kept.endIndex)
            guard isPartOfNumber(kept.unicodeScalars[last]) else { break }
            kept = kept[..<last]
        }
        return String(kept) + ellipsis
    }

    /// The whole characters of `text` that leave room for the ellipsis under `limit` UTF-16 units.
    package static func prefix(of text: String, under limit: Int) -> Substring {
        let end = text.utf16.index(text.startIndex, offsetBy: limit - 1)
        // Stepping on and back lands on the start of the character that holds `end`.
        return text[..<text.index(before: text.index(after: end))]
    }

    package static let ellipsis = "\u{2026}"
    private static let spaceWindow = 256

    private static func isPartOfNumber(_ first: Unicode.Scalar) -> Bool {
        let properties = first.properties
        return properties.isWhitespace || numberPunctuation.contains(first)
            || properties.generalCategory == .decimalNumber || properties.generalCategory == .format
    }

    /// Signs and separators written inside numbers, with their Arabic and full-width forms.
    private static let numberPunctuation = Set(
        "-()+./,'\u{2019}\u{060C}\u{066B}\u{066C}\u{FF07}\u{FF08}\u{FF09}\u{FF0B}\u{FF0C}\u{FF0D}\u{FF0E}\u{FF0F}"
            .unicodeScalars)

    package static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    /// Whether `shorteningRuns` would leave `text` as it is.
    package static func hasBoundedRuns(_ text: String) -> Bool {
        shorteningRuns(text).utf8.count == text.utf8.count
    }

    /// Whether no run of combining marks in `text` is longer than `maxMarkRun`. Linear in `text`.
    package static func hasBoundedMarkRuns(_ text: String) -> Bool {
        var run = 0
        for scalar in text.unicodeScalars {
            run = isMark(scalar) ? run + 1 : 0
            if run > maxMarkRun { return false }
        }
        return true
    }

    /// `map[raw]` for a map with ASCII keys, never reading a longer `raw` or taking a non-ASCII equivalent.
    package static func lookup<Value>(_ map: [String: Value], _ raw: String) -> Value? {
        guard raw.utf8.count <= longestLookupKey else { return nil }
        return raw.utf8.allSatisfy { $0 < 0x80 } ? map[raw] : nil
    }

    private static let longestLookupKey = 32

    /// The last three have combining class zero but decompose into marks only.
    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 0x300 { return false }
        return scalar.properties.canonicalCombiningClass.rawValue != 0
            || scalar.value == 0x0F73 || scalar.value == 0x0F75 || scalar.value == 0x0F81
    }
}

extension Pass {
    /// Every field, in the order they are drawn.
    package var allFields: [PassField] {
        let front = frontFields
        return [front.header, front.primary, front.secondary, front.auxiliary, backFields].flatMap { $0 }
    }

    /// Whether the labels and values, looked up in `strings`, stay within `limit` drawn units.
    package func textFits(_ limit: Int, in strings: LocalizedStrings = .empty) -> Bool {
        var units = 0
        for field in allFields {
            units += TextBounds.drawnUnits(strings.lookupOrSelf(field.label) ?? "")
            units += TextBounds.drawnUnits(strings.lookupOrSelf(field.value))
            if units > limit { return false }
        }
        return true
    }

    /// The pass with each field replaced by `transform` of it, in drawing order.
    package func mappingFields(_ transform: (PassField) -> PassField) -> Pass {
        let front = frontFields
        let header = front.header.map(transform)
        let primary = front.primary.map(transform)
        let secondary = front.secondary.map(transform)
        let auxiliary = front.auxiliary.map(transform)
        return Pass(
            type: type, serialNumber: serialNumber, description: description, organizationName: organizationName,
            expirationDate: expirationDate, voided: voided, colors: colors,
            frontFields: PassFields(header: header, primary: primary, secondary: secondary, auxiliary: auxiliary),
            backFields: backFields.map(transform), barcode: barcode, images: images, locales: locales,
            logoText: logoText, transitType: transitType, localizedImages: localizedImages)
    }

    /// Drawable strings under `TextBounds.shorteningRuns`. The barcode message, and what identifies the
    /// pass or a field (serial, organisation, keys), are as they were; import refuses long runs there.
    package func shorteningRuns() -> Pass {
        let text = TextBounds.shorteningRuns
        let fields = mappingFields { field in
            PassField(
                key: field.key, label: field.label.map(text), value: text(field.value),
                textAlignment: field.textAlignment, valueStyle: field.valueStyle)
        }
        return Pass(
            type: type, serialNumber: serialNumber, description: text(description),
            organizationName: organizationName, expirationDate: expirationDate, voided: voided,
            colors: colors, frontFields: fields.frontFields, backFields: fields.backFields,
            barcode: barcode.map {
                Barcode(
                    format: $0.format, message: $0.message, messageEncoding: $0.messageEncoding,
                    altText: $0.altText.map(text))
            },
            images: images, locales: locales, logoText: logoText.map(text), transitType: transitType,
            localizedImages: localizedImages)
    }
}
