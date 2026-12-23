import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

@Suite("BarcodeCreateConfirmSheet")
struct BarcodeCreateConfirmSheetTests {

    @Test func plainTextSkipsTheGate() {
        let kind = BarcodeCreateConfirmSheet.barcodeCreateKind(of: .plainText)
        #expect(kind == nil)
    }

    @Test func urlMapsToUrl() {
        let kind = BarcodeCreateConfirmSheet.barcodeCreateKind(
            of: .url(scheme: "https", host: "example.com", raw: "https://example.com/login")
        )
        #expect(kind == .url)
    }

    @Test func phoneMapsToPhone() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .phone(number: "+1")) == .phone)
    }

    @Test func smsMapsToSms() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .sms(number: "+1")) == .sms)
    }

    @Test func mailtoMapsToMailto() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .mailto(address: "x@y")) == .mailto)
    }

    @Test func geoMapsToGeo() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .geo(coords: "0,0")) == .geo)
    }

    @Test func wifiMapsToWifi() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .wifi(ssid: "Acme")) == .wifi)
    }

    @Test func bitcoinMapsToBitcoin() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .bitcoin(address: "bc1")) == .bitcoin)
    }

    @Test func ethereumMapsToEthereum() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .ethereum(address: "0xa")) == .ethereum)
    }

    @Test func magnetMapsToMagnet() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .magnet) == .magnet)
    }

    @Test func marketMapsToMarket() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .market(productId: "id")) == .market)
    }

    @Test func intentMapsToIntent() {
        #expect(BarcodeCreateConfirmSheet.barcodeCreateKind(of: .intent(raw: "intent:#")) == .intent)
    }

    @Test func unknownSchemeMapsToUnknownScheme() {
        let kind = BarcodeCreateConfirmSheet.barcodeCreateKind(
            of: .unknownScheme(scheme: "foo", raw: "foo:bar")
        )
        #expect(kind == .unknownScheme)
    }

    @Test func thePanelWritesHiddenCharactersOutInsideAnIsolate() {
        let kind = QrPayloadKind.intent(raw: "intent:\u{200B}\u{E0001}a\u{2069}b\nc\u{1F600}")
        expectShown(kind, "\u{2068}intent:[U+200B][U+E0001]a[U+2069]b[U+000A]c\u{1F600}\u{2069}")
    }

    @Test func aBidiOverrideFromAPictureIsSpelledOutAndReordersNothing() {
        // The underscore leaves the link no host, so the sheet draws the payload itself.
        let kind = QrPayloadClassifier.classify("\u{202E}https://e_x.example/elpmaxe.knab//:sptth")
        expectShown(kind, "\u{2068}[U+202E]https://e_x.example/elpmaxe.knab//:sptth\u{2069}")
    }

    // The words' rule: blanks by design are spelled; a space and an emoji's selector stay.
    @Test func thePanelWritesOutWhatDrawsNothing() {
        let kind = QrPayloadKind.intent(raw: "a\u{3164}b\u{2800}c\u{00A0}d e\u{2615}\u{FE0F}")
        expectShown(kind, "\u{2068}a[U+3164]b[U+2800]c[U+00A0]d e\u{2615}\u{FE0F}\u{2069}")
    }

    @Test func aKindWithNothingToQuoteDrawsNoPanel() {
        #expect(BarcodeCreateBody.shown(for: .magnet) == nil)
        #expect(BarcodeCreateBody.shown(for: .wifi(ssid: nil)) == nil)
    }

    @MainActor
    @Test func theSheetTakesAPayloadAndItsFormat() {
        // The exact-arity reference fails to compile if any parameter is added, even a defaulted one.
        let locked:
            @MainActor (
                String, ScannableFormat, any UiTelemetryGuard, @escaping () -> Void, @escaping () -> Void
            ) -> BarcodeCreateConfirmSheet =
                BarcodeCreateConfirmSheet.init(payload:format:telemetry:onConfirm:onCancel:)
        _ = locked
    }

    // Source compatibility: a host built against the kind initializer still compiles.
    @available(*, deprecated)
    @MainActor
    @Test func theKindInitializerKeepsItsParameters() {
        let locked:
            @MainActor (
                QrPayloadKind, any UiTelemetryGuard, @escaping () -> Void, @escaping () -> Void
            ) -> BarcodeCreateConfirmSheet =
                BarcodeCreateConfirmSheet.init(payloadKind:telemetry:onConfirm:onCancel:)
        _ = locked
    }

    private static let targetless = [
        "mailto:?to=x@y.example", "sms:?addresses=+4590012345", "bitcoin:?lightning=lnbc1abc",
        "WIFI:S:;;", "tel:", "geo: ",
    ]

    @Test func givenThePayloadTheSheetShowsTheKernelsWords() {
        let locale = PassLocale("en")
        let payloads =
            Self.targetless + ["https://a.example/x", "WIFI:T:WPA;P:x;;", "magnet:?xt=urn:btih:a", "LOCKER 42"]
        for payload in payloads {
            for format: ScannableFormat in [.qr, .code128] {
                let drawn = BarcodeCreateBody.words(
                    for: QrPayloadClassifier.classify(payload), code: (payload, format), locale: locale)
                let kernel = codeActionWords(payload, format: format, locale: locale)
                #expect(drawn.sentence == kernel.sentence, "\(payload)")
                #expect(drawn.quoted == kernel.quoted, "\(payload)")
            }
        }
    }

    @Test func withoutThePayloadNoPanelIsBlank() {
        for payload in Self.targetless {
            let drawn = BarcodeCreateBody.words(
                for: QrPayloadClassifier.classify(payload), code: nil, locale: PassLocale("en"))
            #expect(drawn.quoted == "Part of this code is not shown.", "\(payload)")
        }
        #expect(
            BarcodeCreateBody.message(for: .wifi(ssid: " "))
                == BarcodeCreateBody.message(for: .wifi(ssid: nil)))
    }

    // An unflagged code draws its words and buttons too; telemetry reports only a flagged one.
    @MainActor
    @Test func theSheetPaintsForAnUnflaggedCode() throws {
        for (payload, format) in [("LOCKER 42", ScannableFormat.qr), ("tel:1", .code128)] {
            let sheet = BarcodeCreateConfirmSheet(
                payload: payload, format: format, telemetry: NoopUiTelemetryGuard(), onConfirm: {}, onCancel: {})
            #expect(sheet.gateKind == nil)
            let image = try paint(sheet)
            #expect(image.height > 80, "\(payload) paints no sheet")
        }
        let flagged = BarcodeCreateConfirmSheet(
            payload: "tel:1", format: .qr, telemetry: NoopUiTelemetryGuard(), onConfirm: {}, onCancel: {})
        #expect(flagged.gateKind == .phone)
    }

    // The painted sheet, so a body that left the payload unread fails.
    @MainActor
    @Test func thePayloadReachesThePaintedSheet() throws {
        func height(_ payload: String) throws -> Int {
            try paint(
                BarcodeCreateConfirmSheet(
                    payload: payload, format: .qr, telemetry: NoopUiTelemetryGuard(), onConfirm: {}, onCancel: {})
            ).height
        }
        let long = "mailto:?to=" + String(repeating: "x@y.example,", count: 20)
        #expect(try height(long) > height("mailto:x@y.example") + 40)
    }

    @MainActor
    private func paint(_ sheet: BarcodeCreateConfirmSheet) throws -> CGImage {
        let renderer = ImageRenderer(content: sheet.frame(width: 360))
        return try #require(renderer.cgImage)
    }

    private func expectShown(_ kind: QrPayloadKind, _ expected: String) {
        let shown = BarcodeCreateBody.shown(for: kind)
        #expect(shown.map { Array($0.unicodeScalars) } == Array(expected.unicodeScalars))
    }
}
