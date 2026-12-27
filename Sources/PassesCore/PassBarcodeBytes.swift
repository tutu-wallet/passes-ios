import CoreImage
import Foundation

/// What draws a pass barcode in the declared charset (ADR passes-ui-2): `bytes` for the format's
/// CoreImage generator, else `headedSymbol` for `CIBarcodeGenerator`, else no code.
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

    /// The Aztec or PDF417 symbol of a non-ASCII message declared UTF-8, whose ECI header says so.
    package static func headedSymbol(for barcode: Barcode) -> CIBarcodeDescriptor? {
        let message = barcode.message
        guard !message.unicodeScalars.allSatisfy(\.isASCII),
            BarcodeMessageEncoding.of(barcode.messageEncoding) == .utf8
        else { return nil }
        switch barcode.format {
        case .aztec: return EciSymbols.aztec(message)
        case .pdf417: return EciSymbols.pdf417(message)
        case .qr, .code128: return nil
        }
    }

    package static func isDrawable(_ barcode: Barcode) -> Bool {
        bytes(for: barcode) != nil || headedSymbol(for: barcode) != nil
    }
}
