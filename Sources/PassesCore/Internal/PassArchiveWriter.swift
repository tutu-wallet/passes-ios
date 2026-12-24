import Crypto
import Foundation

/// The archive behind `PassEncoder`. The parser itself then reads it, so its limits and normalisations are
/// not restated here: what it would refuse or read differently is never returned.
func writePassArchive(_ pass: Pass, config: ParserConfig) -> PassEncodeResult {
    // A locale that holds no image writes no entry.
    let imageLocales = pass.localizedImages.filter { !$0.value.isEmpty }
    let tags = (Array(pass.locales.keys) + Array(imageLocales.keys)).map(\.tag)
    // Before the tags become names, which the ZIP writer limits in bytes.
    if tags.contains(where: { $0.utf16.count > config.maxNameChars }) { return .limitExceeded(.nameLength) }
    guard tags.allSatisfy(isUsableLocaleTag) else { return .invalidLocaleTag }

    // Fixed order: pass.json, manifest.json, images by role, strings by tag, localized images by tag then role.
    let passJson = (name: passJsonFileName, bytes: encodePassJson(pass))
    var members = imageMembers(pass.images, in: "")
    for (locale, strings) in pass.locales.sorted(by: { precedes($0.key.tag, $1.key.tag) }) {
        members.append((name: "\(locale.tag).lproj/pass.strings", bytes: encodeStrings(strings)))
    }
    for (locale, images) in imageLocales.sorted(by: { precedes($0.key.tag, $1.key.tag) }) {
        members += imageMembers(images, in: "\(locale.tag).lproj/")
    }
    // Before any member is hashed for the manifest.
    if let limit = sizeLimit([passJson] + members, config: config) { return .limitExceeded(limit) }
    let manifest = (name: manifestFileName, bytes: encodeManifest([passJson] + members))
    return zipped([passJson, manifest] + members, of: pass, config: config)
}

private typealias Member = (name: String, bytes: Data)

/// The writer's own count and size caps, on every member but the manifest.
private func sizeLimit(_ members: [Member], config: ParserConfig) -> ResourceLimit? {
    if members.count >= config.maxEntries { return .entryCount }
    var total: Int64 = 0
    for member in members {
        if member.bytes.count > config.maxEntryBytes { return .entrySize }
        total += Int64(member.bytes.count)
        if total > config.maxInflatedBytes { return .inflatedSize }
    }
    return nil
}

private func zipped(_ members: [Member], of pass: Pass, config: ParserConfig) -> PassEncodeResult {
    let limits = ZipStreamLimits(
        maxArchiveBytes: config.maxArchiveBytes, maxInflatedBytes: config.maxInflatedBytes,
        maxEntryBytes: config.maxEntryBytes, maxEntries: config.maxEntries)
    var archive = Data()
    let writer = ZipStreamWriter(limits: limits, checksCancellation: false) { archive.append($0) }
    do {
        for member in members { try writer.add(member.name, data: member.bytes) }
        try writer.finish()
    } catch ZipWriteError.limitExceeded(let limit, _) {
        return .limitExceeded(resourceLimit(limit))
    } catch ZipWriteError.zip64Required {
        return .limitExceeded(.archiveSize)
    } catch ZipWriteError.unsafeEntryName, ZipWriteError.duplicateEntryName {
        // Only a locale tag puts pass text in a name.
        return .invalidLocaleTag
    } catch {
        return .unrepresentable
    }
    return readBack(archive, as: pass, config: config)
}

private func readBack(_ archive: Data, as pass: Pass, config: ParserConfig) -> PassEncodeResult {
    var unsigned = config
    unsigned.acceptUnsignedArchives = true
    switch DefaultPassParser(config: unsigned).parse(source: .bytes(archive)) {
    case .success(let parsed):
        if parsed.pass == pass { return .success(archive, barcodeIsRead: true) }
        guard let barcode = pass.barcode, isDroppedForItsCharset(barcode), parsed.pass == pass.withoutBarcode()
        else { return .unrepresentable }
        // The parser checks no text of a barcode it drops.
        if (barcode.altText?.utf16.count ?? 0) > config.maxNameChars { return .limitExceeded(.nameLength) }
        if barcode.message.utf16.count > config.maxValueChars { return .limitExceeded(.valueLength) }
        return .success(archive, barcodeIsRead: false)
    case .malformed(.resourceLimitExceeded(let limit)): return .limitExceeded(limit)
    default: return .unrepresentable
    }
}

/// The parser's rule, for a declared name it would otherwise keep.
private func isDroppedForItsCharset(_ barcode: Barcode) -> Bool {
    barcode.messageEncoding.utf16.count <= ParserConfig.defaultMaxNameChars
        && !BarcodeMessageEncoding.allows(barcode.message, declaredAs: barcode.messageEncoding)
}

extension Pass {
    fileprivate func withoutBarcode() -> Pass {
        Pass(
            type: type, serialNumber: serialNumber, description: description, organizationName: organizationName,
            expirationDate: expirationDate, voided: voided, colors: colors, frontFields: frontFields,
            backFields: backFields, images: images, locales: locales, logoText: logoText, transitType: transitType,
            localizedImages: localizedImages)
    }
}

private func resourceLimit(_ limit: ZipLimit) -> ResourceLimit {
    switch limit {
    case .archiveSize: return .archiveSize
    case .entryCount, .directoryEntryCount: return .entryCount
    case .entrySize: return .entrySize
    case .inflatedSize: return .inflatedSize
    }
}

/// One `.lproj` segment the extractor, manifest and ZIP writer take. A leading U+FEFF is refused here,
/// although the parser accepts such a tag from a folder name that begins with two.
private func isUsableLocaleTag(_ tag: String) -> Bool {
    !tag.isEmpty && !tag.utf8.contains(UInt8(ascii: "/")) && tag.unicodeScalars.first != "\u{FEFF}"
        && !isUnsafeEntryName("\(tag).lproj") && TextBounds.hasBoundedMarkRuns(tag)
}

private func precedes(_ first: String, _ second: String) -> Bool {
    first.utf8.lexicographicallyPrecedes(second.utf8)
}

private func imageMembers(_ images: [ImageRole: ImageBytes], in directory: String) -> [Member] {
    ImageRole.allCases.compactMap { role in
        guard let image = images[role], let basename = tableName(of: role, in: roleByBasename) else { return nil }
        return (name: directory + basename, bytes: image.bytes)
    }
}

/// SHA-1 of each member, as the format has it; an integrity index and no signature.
private func encodeManifest(_ members: [Member]) -> Data {
    jsonObject(
        members.map { member in
            let hex = Insecure.SHA1.hash(data: member.bytes).flatMap(hexDigits)
            return (member.name, jsonString(utf8String(hex)))
        })
}

/// Keys in byte order. Only NUL is written as a code, so the file holds no byte the UTF-16 sniff counts.
private func encodeStrings(_ strings: LocalizedStrings) -> Data {
    var out: [UInt8] = []
    func quoted(_ text: String) {
        out.append(UInt8(ascii: "\""))
        for byte in text.utf8 {
            switch byte {
            case 0x00: out.append(contentsOf: #"\U0000"#.utf8)
            case 0x09: out.append(contentsOf: #"\t"#.utf8)
            case 0x0A: out.append(contentsOf: #"\n"#.utf8)
            case 0x0D: out.append(contentsOf: #"\r"#.utf8)
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), byte])
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
    for (key, value) in strings.entries.sorted(by: { precedes($0.key, $1.key) }) {
        quoted(key)
        out.append(contentsOf: " = ".utf8)
        quoted(value)
        out.append(contentsOf: ";\n".utf8)
    }
    return Data(out)
}
