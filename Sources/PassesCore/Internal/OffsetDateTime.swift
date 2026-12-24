/// What `parseOffsetDateTimeMillis` reads, with the year and offset as the text states them.
package struct OffsetDateTime: Sendable, Equatable {
    package let epochMillis: Int64
    package let offsetSeconds: Int64
    package let year: Int64
}

/// Epoch milliseconds of what `java.time.OffsetDateTime.parse` accepts, and of an offset written `+HHmm`;
/// truncated, Gregorian for every year, and `nil` for anything else or past `Int64`.
internal func parseOffsetDateTimeMillis(_ text: String) -> Int64? {
    parseOffsetDateTime(text)?.epochMillis
}

package func parseOffsetDateTime(_ text: String) -> OffsetDateTime? {
    guard text.utf8.count <= longestForm else { return nil }
    var reader = DateReader(bytes: Array(text.utf8))
    guard let date = reader.date(), reader.skip("T", "t"), let time = reader.timeOfDay(),
        let offset = reader.offsetSeconds(), reader.atEnd,
        let millis = epochMillis(seconds: date.epochDay * 86_400 + time.seconds - offset, nanos: time.nanos)
    else { return nil }
    return OffsetDateTime(epochMillis: millis, offsetSeconds: offset, year: date.year)
}

private func epochMillis(seconds: Int64, nanos: Int64) -> Int64? {
    // Before 1970 the whole second above is scaled, so the smallest value does not overflow on the way.
    let above = seconds < 0 && nanos > 0
    let (scaled, overflow) = (above ? seconds + 1 : seconds).multipliedReportingOverflow(by: 1000)
    let (millis, overflowed) = scaled.addingReportingOverflow(nanos / 1_000_000 - (above ? 1000 : 0))
    return overflow || overflowed ? nil : millis
}

private struct DateReader {
    let bytes: [UInt8]
    private var position = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    var atEnd: Bool { position == bytes.count }

    mutating func skip(_ accepted: Unicode.Scalar...) -> Bool {
        guard position < bytes.count, accepted.contains(where: { UInt8(ascii: $0) == bytes[position] })
        else { return false }
        position += 1
        return true
    }

    /// Between `count.lowerBound` and `count.upperBound` ASCII digits, and how many were read.
    private mutating func digits(_ count: ClosedRange<Int>) -> (value: Int64, count: Int)? {
        var value: Int64 = 0
        var read = 0
        while read < count.upperBound, position < bytes.count, (0x30...0x39).contains(bytes[position]) {
            value = value * 10 + Int64(bytes[position] - 0x30)
            position += 1
            read += 1
        }
        return read >= count.lowerBound ? (value, read) : nil
    }

    private mutating func two(upTo limit: Int64) -> Int64? {
        guard let number = digits(2...2), number.value <= limit else { return nil }
        return number.value
    }

    /// Four digits, or a sign and more: `+` only past four, `-` never on zero.
    private mutating func year() -> Int64? {
        let plus = skip("+")
        let minus = !plus && skip("-")
        guard let number = digits(4...10), number.value <= 999_999_999 else { return nil }
        if plus { return number.count > 4 ? number.value : nil }
        if minus { return number.value == 0 ? nil : -number.value }
        return number.count == 4 ? number.value : nil
    }

    mutating func date() -> (epochDay: Int64, year: Int64)? {
        guard let year = year(), skip("-"), let month = two(upTo: 12), skip("-"), let day = two(upTo: 31),
            month >= 1, day >= 1, day <= daysIn(month: month, of: year)
        else { return nil }
        // Counted in 400-year eras from 1 March, so the leap day ends its year.
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return (era * 146_097 + dayOfEra - 719_468, year)
    }

    private func daysIn(month: Int64, of year: Int64) -> Int64 {
        switch month {
        case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// `HH:mm`, then optionally `:ss` and a fraction of up to nine digits, which may be empty.
    mutating func timeOfDay() -> (seconds: Int64, nanos: Int64)? {
        guard let hour = two(upTo: 23), skip(":"), let minute = two(upTo: 59) else { return nil }
        var second: Int64 = 0
        var nanos: Int64 = 0
        if skip(":") {
            guard let value = two(upTo: 59) else { return nil }
            second = value
            if skip("."), let fraction = digits(0...9) {
                nanos = fraction.value
                for _ in fraction.count..<9 { nanos *= 10 }
            }
        }
        return (hour * 3600 + minute * 60 + second, nanos)
    }

    /// `Z`, or `+HH`, `+HHmm`, `+HH:mm` or `+HH:mm:ss` up to 18 hours either way.
    mutating func offsetSeconds() -> Int64? {
        if skip("Z", "z") { return 0 }
        let plus = skip("+")
        guard plus || skip("-"), let hour = two(upTo: 18) else { return nil }
        var total = hour * 3600
        if skip(":") {
            guard let minute = two(upTo: 59) else { return nil }
            total += minute * 60
            if skip(":") {
                guard let second = two(upTo: 59) else { return nil }
                total += second
            }
        } else if !atEnd {
            guard let minute = two(upTo: 59) else { return nil }
            total += minute * 60
        }
        guard total <= 18 * 3600 else { return nil }
        return plus ? total : -total
    }
}

/// A signed ten-digit year, seconds with nine fraction digits and an offset with seconds.
private let longestForm = 45
