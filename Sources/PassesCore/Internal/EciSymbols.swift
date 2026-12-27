import CoreImage
import Foundation

/// Aztec and PDF417 symbols whose ECI header announces their bytes as UTF-8, which CoreImage's own
/// generators cannot write. Codewords are built here, `CIBarcodeGenerator` draws them. Nil: too long.
enum EciSymbols {
    /// ECI assignment 000026, UTF-8.
    private static let utf8Assignment = 26

    // MARK: - Aztec (ISO/IEC 24778)

    /// The most bytes a 32-layer symbol holds beside its headers and 33% error correction.
    private static let aztecMaxBytes = 1869
    private static let aztecCorrectionPercent = 33

    static func aztec(_ message: String) -> CIAztecCodeDescriptor? {
        guard let bytes = bytes(of: message, atMost: aztecMaxBytes) else { return nil }
        let bits = aztecBits(bytes)
        let correctionBits = bits.count * aztecCorrectionPercent / 100 + 11
        // Compact symbols of 1 to 4 layers, then full ones from 4.
        for (isCompact, layers) in (1...4).map({ (true, $0) }) + (4...32).map({ (false, $0) }) {
            let capacity = ((isCompact ? 88 : 112) + 16 * layers) * layers
            let wordSize = layers <= 2 ? 6 : layers <= 8 ? 8 : layers <= 22 ? 10 : 12
            let room = capacity - capacity % wordSize - correctionBits
            // Stuffing only adds bits, so a symbol too small without it is not tried.
            if bits.count > room { continue }
            let words = stuffedWords(bits, wordSize: wordSize)
            // A compact symbol's mode message counts at most 64 words.
            if isCompact && words.count > 64 { continue }
            if words.count * wordSize > room { continue }
            return CIAztecCodeDescriptor(
                payload: packed(words, wordSize: wordSize), isCompact: isCompact, layerCount: layers,
                dataCodewordCount: words.count)
        }
        return nil
    }

    /// The ECI flag, then every byte under one binary shift.
    private static func aztecBits(_ bytes: [UInt8]) -> [Bool] {
        var bits: [Bool] = []
        func put(_ value: Int, _ width: Int) {
            for shift in stride(from: width - 1, through: 0, by: -1) { bits.append(value >> shift & 1 == 1) }
        }
        // Punctuation shift, FLG, two digits; a digit's code is its value plus 2.
        put(0, 5)
        put(0, 5)
        put(2, 3)
        put(utf8Assignment / 10 + 2, 4)
        put(utf8Assignment % 10 + 2, 4)
        put(31, 5)
        if bytes.count <= 31 {
            put(bytes.count, 5)
        } else {
            put(0, 5)
            put(bytes.count - 31, 11)
        }
        for byte in bytes { put(Int(byte), 8) }
        return bits
    }

    /// Words of `wordSize` bits, none all ones or all zeros: a stuffed bit ends such a run.
    private static func stuffedWords(_ bits: [Bool], wordSize: Int) -> [Int] {
        let allButLast = (1 << wordSize) - 2
        var words: [Int] = []
        var start = 0
        while start < bits.count {
            var word = 0
            // Past the end the last word is filled with ones.
            for index in start..<start + wordSize {
                word = word << 1 | (index >= bits.count || bits[index] ? 1 : 0)
            }
            if word & allButLast == allButLast {
                words.append(allButLast)
                start += wordSize - 1
            } else if word & allButLast == 0 {
                words.append(word | 1)
                start += wordSize - 1
            } else {
                words.append(word)
                start += wordSize
            }
        }
        return words
    }

    /// The words end to end, most significant bit first.
    private static func packed(_ words: [Int], wordSize: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: (words.count * wordSize + 7) / 8)
        var position = 0
        for word in words {
            for shift in stride(from: wordSize - 1, through: 0, by: -1) {
                if word >> shift & 1 == 1 { bytes[position / 8] |= 0x80 >> (position % 8) }
                position += 1
            }
        }
        return Data(bytes)
    }

    // MARK: - PDF417 (ISO/IEC 15438)

    /// The most bytes whose codewords fit the largest symbol of the shape below.
    private static let pdfMaxBytes = 1084
    /// Error correction level 3.
    private static let pdfCorrectionWords = 16

    static func pdf417(_ message: String) -> CIPDF417CodeDescriptor? {
        guard let bytes = bytes(of: message, atMost: pdfMaxBytes) else { return nil }
        let data = pdfDataWords(bytes)
        guard let (rows, columns) = pdfShape(holding: 1 + data.count + pdfCorrectionWords) else { return nil }
        // The first word counts itself, the data and the padding.
        let length = rows * columns - pdfCorrectionWords
        var words = [length] + data
        words += repeatElement(900, count: length - words.count)
        words += pdfCorrection(words)
        // The descriptor takes each codeword as 16 bits, low byte first.
        let payload = Data(words.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        return CIPDF417CodeDescriptor(
            payload: payload, isCompact: false, rowCount: rows, columnCount: columns)
    }

    /// ECI, then byte compaction: each six bytes as five base-900 words, the rest one each.
    private static func pdfDataWords(_ bytes: [UInt8]) -> [Int] {
        let whole = bytes.count - bytes.count % 6
        var words = [927, utf8Assignment, whole == bytes.count ? 924 : 901]
        for start in stride(from: 0, to: whole, by: 6) {
            var value = bytes[start..<start + 6].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var group = [Int](repeating: 0, count: 5)
            for index in group.indices.reversed() {
                group[index] = Int(value % 900)
                value /= 900
            }
            words += group
        }
        words += bytes[whole...].map { Int($0) }
        return words
    }

    /// The smallest symbol holding `count` codewords at 2.7 to 3.5 wide to 1 high, rows three modules
    /// high: the shape of CoreImage's own, from which the render floor derives.
    private static func pdfShape(holding count: Int) -> (rows: Int, columns: Int)? {
        var best: (rows: Int, columns: Int)?
        for columns in 1...30 {
            // With its quiet zone of 2 modules on each side.
            let width = 17 * columns + 73
            let rows = max(3, (count + columns - 1) / columns, (width * 10 - 36) / 105)
            guard rows <= 90, rows * columns <= 928, width * 10 >= (rows * 3 + 4) * 27 else { continue }
            if let best, best.rows * best.columns <= rows * columns { continue }
            best = (rows, columns)
        }
        return best
    }

    /// The generator polynomial's coefficients below its leading 1, over GF(929) with 3 as root.
    private static let pdfGenerator: [Int] = {
        var coefficients = [1]
        var root = 1
        for _ in 0..<pdfCorrectionWords {
            root = root * 3 % 929
            coefficients.append(0)
            for index in stride(from: coefficients.count - 1, to: 0, by: -1) {
                coefficients[index] = (coefficients[index] + (929 - root) * coefficients[index - 1]) % 929
            }
        }
        return Array(coefficients.dropFirst())
    }()

    private static func pdfCorrection(_ words: [Int]) -> [Int] {
        var remainder = [Int](repeating: 0, count: pdfCorrectionWords)
        for word in words {
            let factor = (word + remainder[0]) % 929
            for index in remainder.indices {
                let next = index + 1 < remainder.count ? remainder[index + 1] : 0
                remainder[index] = (next + 929 - factor * pdfGenerator[index] % 929) % 929
            }
        }
        return remainder.map { (929 - $0) % 929 }
    }

    /// The UTF-8 bytes, unread past `limit`.
    private static func bytes(of message: String, atMost limit: Int) -> [UInt8]? {
        guard !message.isEmpty, message.utf8.dropFirst(limit).isEmpty else { return nil }
        return Array(message.utf8)
    }
}
