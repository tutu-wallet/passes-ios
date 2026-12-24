import Foundation

// JSON written in the order given, so equal input gives equal bytes. Each function returns one whole value.
func jsonString(_ text: String) -> Data {
    var out: [UInt8] = [UInt8(ascii: "\"")]
    // `JSONSerialization` drops one leading U+FEFF from a string, so one more is written for it to drop.
    if text.unicodeScalars.first == "\u{FEFF}" { out.append(contentsOf: "\u{FEFF}".utf8) }
    for byte in text.utf8 {
        switch byte {
        case 0x00...0x1F:
            out.append(contentsOf: "\\u00".utf8)
            out.append(contentsOf: hexDigits(byte))
        case UInt8(ascii: "\""), UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), byte])
        default: out.append(byte)
        }
    }
    out.append(UInt8(ascii: "\""))
    return Data(out)
}

/// The two lower-case hex digits of `byte`.
func hexDigits(_ byte: UInt8) -> [UInt8] {
    let digits = Array("0123456789abcdef".utf8)
    return [digits[Int(byte >> 4)], digits[Int(byte & 0xF)]]
}

func jsonArray(_ values: [Data]) -> Data {
    Data("[".utf8) + Data(values.joined(separator: Data(",".utf8))) + Data("]".utf8)
}

func jsonObject(_ members: [(String, Data)]) -> Data {
    let written = members.map { jsonString($0.0) + Data(":".utf8) + $0.1 }
    return Data("{".utf8) + Data(written.joined(separator: Data(",".utf8))) + Data("}".utf8)
}

private let jsonTrue = Data("true".utf8)

/// The name a parser table reads as `value`.
func tableName<Value: Equatable>(of value: Value, in table: [String: Value]) -> String? {
    table.first { $0.value == value }?.key
}

/// The `pass.json` part of a `Pass`, with the names the decoder's tables read.
func encodePassJson(_ pass: Pass) -> Data {
    var root: [(String, Data)] = [("formatVersion", Data("1".utf8))]
    func put(_ key: String, _ text: String?) {
        if let text { root.append((key, jsonString(text))) }
    }
    put("serialNumber", pass.serialNumber)
    put("description", pass.description)
    put("organizationName", pass.organizationName)
    put("logoText", pass.logoText)
    put("expirationDate", pass.expirationDate.map { isoDateTime($0.epochMillis) })
    if pass.voided { root.append(("voided", jsonTrue)) }
    put("foregroundColor", pass.colors.foreground.map(rgbFunction))
    put("backgroundColor", pass.colors.background.map(rgbFunction))
    put("labelColor", pass.colors.label.map(rgbFunction))
    if let barcode = pass.barcode {
        // Both spellings, for readers that know only `barcode`.
        let node = encodeBarcode(barcode)
        root.append(("barcode", node))
        root.append(("barcodes", jsonArray([node])))
    }
    if let style = tableName(of: pass.type, in: styleKeyToType) { root.append((style, encodeStyle(pass))) }
    return jsonObject(root)
}

private func encodeStyle(_ pass: Pass) -> Data {
    var node: [(String, Data)] = []
    if pass.type == .boardingPass, let transit = pass.transitType.flatMap({ tableName(of: $0, in: transitTypeMap) }) {
        node.append(("transitType", jsonString(transit)))
    }
    let lists = [
        ("headerFields", pass.frontFields.header), ("primaryFields", pass.frontFields.primary),
        ("secondaryFields", pass.frontFields.secondary), ("auxiliaryFields", pass.frontFields.auxiliary),
        ("backFields", pass.backFields),
    ]
    for (key, fields) in lists where !fields.isEmpty {
        node.append((key, jsonArray(fields.map(encodeField))))
    }
    return jsonObject(node)
}

private func encodeField(_ field: PassField) -> Data {
    var node: [(String, Data)] = [("key", jsonString(field.key))]
    func put(_ key: String, _ text: String?) {
        if let text { node.append((key, jsonString(text))) }
    }
    put("label", field.label)
    put("value", field.value)
    if field.textAlignment != .natural {
        put("textAlignment", tableName(of: field.textAlignment, in: textAlignmentMap))
    }
    let style = field.valueStyle
    if style.dateStyle != .none { put("dateStyle", tableName(of: style.dateStyle, in: dateStyleMap)) }
    if style.timeStyle != .none { put("timeStyle", tableName(of: style.timeStyle, in: dateStyleMap)) }
    if style.isRelative { node.append(("isRelative", jsonTrue)) }
    if style.ignoresTimeZone { node.append(("ignoresTimeZone", jsonTrue)) }
    put("numberStyle", style.numberStyle.flatMap { tableName(of: $0, in: numberStyleMap) })
    put("currencyCode", style.currencyCode)
    return jsonObject(node)
}

private func encodeBarcode(_ barcode: Barcode) -> Data {
    var node: [(String, Data)] = []
    if let format = tableName(of: barcode.format, in: barcodeFormatMap) { node.append(("format", jsonString(format))) }
    node.append(("message", jsonString(barcode.message)))
    node.append(("messageEncoding", jsonString(barcode.messageEncoding)))
    if let altText = barcode.altText { node.append(("altText", jsonString(altText))) }
    return jsonObject(node)
}

private func rgbFunction(_ color: ColorValue) -> String {
    "rgb(\(color.rgb >> 16 & 0xFF),\(color.rgb >> 8 & 0xFF),\(color.rgb & 0xFF))"
}

/// `millis` since 1970 in UTC, in the form `parseOffsetDateTimeMillis` reads, for every `Int64`.
private func isoDateTime(_ millis: Int64) -> String {
    func floored(_ value: Int64, _ divisor: Int64) -> (Int64, Int64) {
        let (quotient, remainder) = value.quotientAndRemainder(dividingBy: divisor)
        return remainder < 0 ? (quotient - 1, remainder + divisor) : (quotient, remainder)
    }
    let (seconds, fraction) = floored(millis, 1000)
    let (days, secondOfDay) = floored(seconds, 86_400)
    // Gregorian date from a day count, in 400-year eras from 1 March.
    let (era, dayOfEra) = floored(days + 719_468, 146_097)
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shiftedMonth = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
    let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
    let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
    // Four digits, or a sign and more.
    let sign = year < 0 ? "-" : year > 9999 ? "+" : ""
    let digits = String(abs(year))
    let paddedYear = sign + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    let whole = String(
        format: "-%02lld-%02lldT%02lld:%02lld:%02lld", month, day, secondOfDay / 3600, secondOfDay / 60 % 60,
        secondOfDay % 60)
    return paddedYear + whole + (fraction == 0 ? "" : String(format: ".%03lld", fraction)) + "Z"
}
