import PassesCore
import Testing

@testable import PassesUI

/// `requiresCreateConfirmation(format:)`: the one predicate for which codes are put to the user.
@Suite("Requires create confirmation")
struct RequiresCreateConfirmationTests {

    private static let flagged: [QrPayloadKind] = [
        .url(scheme: "https", host: "a.example", raw: "https://a.example"), .phone(number: "+1"),
        .sms(number: "+1"), .mailto(address: "x@y"), .geo(coords: "0,0"), .wifi(ssid: "Acme"),
        .wifi(ssid: nil), .bitcoin(address: "bc1"), .ethereum(address: "0xa"), .magnet,
        .market(productId: "id"), .intent(raw: "intent:#"),
        .unknownScheme(scheme: "foo", raw: "foo:bar"),
    ]

    @Test func everyKindButPlainTextIsFlaggedOnAByteCapableFormat() {
        for format: ScannableFormat in [.qr, .pdf417, .aztec] {
            for kind in Self.flagged {
                #expect(kind.requiresCreateConfirmation(format: format), "\(kind) \(format)")
            }
            #expect(!QrPayloadKind.plainText.requiresCreateConfirmation(format: format), "\(format)")
        }
    }

    @Test func nothingIsFlaggedOnALinearFormat() {
        for format: ScannableFormat in [.code128, .ean13, .upcA, .code39] {
            for kind in Self.flagged + [.plainText] {
                #expect(!kind.requiresCreateConfirmation(format: format), "\(kind) \(format)")
            }
        }
        #expect(ScannableFormat.allCases.count == 7)
    }
}
