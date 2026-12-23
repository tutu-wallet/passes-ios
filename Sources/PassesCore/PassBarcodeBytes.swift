import Foundation

/// The bytes a CoreImage generator is given for a pass barcode, or nil to draw no code: the declared
/// charset's own, except where a symbol without an ECI header cannot carry them (ADR passes-ui-2).
package enum PassBarcodeBytes {
    package static func bytes(for barcode: Barcode) -> Data? {
        let message = barcode.message
        guard !message.isEmpty else { return nil }
        // ASCII has the same bytes in every charset issuers use.
        if message.unicodeScalars.allSatisfy(\.isASCII) { return Data(message.utf8) }
        guard let declared = BarcodeMessageEncoding.of(barcode.messageEncoding) else { return nil }
        switch (declared, barcode.format) {
        // Without a header readers recognise UTF-8 in QR only, and take the others for ISO-8859-1.
        case (.utf8, .qr): return Data(message.utf8)
        case (.iso88591, .qr), (.iso88591, .aztec), (.iso88591, .pdf417):
            return message.data(using: .isoLatin1)
        default: return nil
        }
    }
}
