import Foundation
import Testing

@testable import PassesCore

/// Behavior lock for `QrPayloadClassifier`, port of Android's `QrPayloadClassifierTest`.
/// `allKindArmsAreReachableViaWhen` is `QrPayloadKindTests.armsAreReachableViaSwitch`.
@Suite("QrPayloadClassifier")
struct QrPayloadClassifierTests {

    @Test func emptyStringIsPlainText() {
        #expect(QrPayloadClassifier.classify("") == .plainText)
    }

    @Test func bareNumericStringIsPlainTextNotPhone() {
        // Regression: a 10-digit member number must not be classified as a tel: URI just
        // because its glyphs are dial-able. The scheme rule requires a leading ALPHA and
        // a trailing `:`, so this is locked by construction; the test pins the property.
        #expect(QrPayloadClassifier.classify("1234567890") == .plainText)
    }

    @Test func arbitraryTextWithoutSchemeIsPlainText() {
        #expect(QrPayloadClassifier.classify("hello world") == .plainText)
    }

    @Test func newlineSeparatedTextIsPlainText() {
        // Documented behavior: the classifier does NOT split multi-line payloads; the
        // newline disqualifies the pre-colon prefix as a scheme.
        #expect(QrPayloadClassifier.classify("line1\nline2") == .plainText)
    }

    @Test func httpsUrlExposesSchemeHostAndRaw() {
        let raw = "https://walt.is/example"
        #expect(
            QrPayloadClassifier.classify(raw) == .url(scheme: "https", host: "walt.is", raw: raw))
    }

    @Test func httpUrlExposesSchemeHostAndRaw() {
        let raw = "http://example.com/path?q=1"
        #expect(
            QrPayloadClassifier.classify(raw) == .url(scheme: "http", host: "example.com", raw: raw))
    }

    @Test func httpsUrlWithUserInfoUsesAuthorityHost() {
        let raw = "https://user:pass@host.example/"
        guard case .url(_, let host, let rawOut) = QrPayloadClassifier.classify(raw) else {
            Issue.record("expected url kind")
            return
        }
        #expect(host == "host.example")
        #expect(rawOut == raw)
    }

    @Test func httpsUrlWithMixedScriptHostnameClassifiesWithoutCrash() {
        // Cyrillic er and Greek gamma in a Latin-looking name: no homoglyph detection, no IDN
        // conversion, and no host, so a surface draws `raw`.
        let raw = "https://\u{043F}\u{0430}\u{03B3}pal.com/"
        #expect(QrPayloadClassifier.classify(raw) == .url(scheme: "https", host: nil, raw: raw))
    }

    @Test func punycodeHostnameIsLeftVerbatim() {
        let raw = "https://xn--80ak6aa92e.com/"
        guard case .url(_, let host, let rawOut) = QrPayloadClassifier.classify(raw) else {
            Issue.record("expected url kind")
            return
        }
        #expect(host == "xn--80ak6aa92e.com")
        #expect(rawOut == raw)
    }

    @Test func aLinkIsReadByItsHostWhateverItsPathHolds() {
        // The parser refuses each of these as a whole, for a character that says nothing of the host.
        for path in ["/a b", "/  ", "/|x", "/##", "?q=|", "#a#b"] {
            let raw = "https://bank.example@attacker.example" + path
            #expect(
                QrPayloadClassifier.classify(raw)
                    == .url(scheme: "https", host: "attacker.example", raw: raw), "\(raw)")
        }
    }

    @Test func aLinkWhoseHostCannotBeReadIsStillALink() {
        // A browser may open each of these, so none is a scheme that is not recognised.
        let unreadable = [
            "https://attacker.example\\@bank.example",
            "https://bank.example\t@attacker.example/",
            "https://b\u{00FC}cher.example/",
            "https:attacker.example",
            "http://",
        ]
        for raw in unreadable {
            let scheme = String(raw.prefix { $0 != ":" })
            #expect(QrPayloadClassifier.classify(raw) == .url(scheme: scheme, host: nil, raw: raw), "\(raw)")
        }
    }

    @Test func telUriIsPhone() {
        #expect(QrPayloadClassifier.classify("tel:+15551234567") == .phone(number: "+15551234567"))
    }

    @Test func telUriKeepsWhatFollowsAQuestionMark() {
        // RFC 3966 gives `?` no meaning, and a dialer drops it and dials the digits on both sides.
        #expect(QrPayloadClassifier.classify("tel:112?0900123456") == .phone(number: "112?0900123456"))
    }

    @Test func smsUriStripsQueryTail() {
        #expect(
            QrPayloadClassifier.classify("sms:+15551234567?body=hi") == .sms(number: "+15551234567"))
    }

    @Test func mailtoUriStripsQueryTail() {
        #expect(
            QrPayloadClassifier.classify("mailto:a@b.com?subject=hello")
                == .mailto(address: "a@b.com"))
    }

    @Test func geoUriExposesCoords() {
        #expect(
            QrPayloadClassifier.classify("geo:37.7749,-122.4194")
                == .geo(coords: "37.7749,-122.4194"))
    }

    @Test func wifiUriExposesSsidButNeverPassword() {
        let kind = QrPayloadClassifier.classify("WIFI:T:WPA;S:my-network;P:hunter2;;")
        #expect(kind == .wifi(ssid: "my-network"))
        // Belt-and-suspenders: no field on the result carries the password substring.
        #expect(!String(describing: kind).contains("hunter2"))
    }

    @Test func wifiUriWithoutSsidReturnsNilSsid() {
        #expect(QrPayloadClassifier.classify("WIFI:T:nopass;;") == .wifi(ssid: nil))
    }

    @Test func wifiUriWithEscapedSemicolonInSsidUnescapes() {
        // SSID is `weird;name`: escaped `\;` yields a literal `;`, not a field end.
        let kind = QrPayloadClassifier.classify(#"WIFI:S:weird\;name;T:WPA;P:secret;;"#)
        #expect(kind == .wifi(ssid: "weird;name"))
        #expect(!String(describing: kind).contains("secret"))
    }

    @Test func wifiNameIsNotReadWhereScannersMayDisagreeOnIt() {
        let ambiguous = [
            "WIFI:T:nopass;s:Guest;S:attacker;;",
            "WIFI:T:nopass; S:attacker;S:Guest;;",
            "WIFI:X:S:attacker;T:nopass;S:Guest;;",
            "WIFI:S:Guest;S:attacker;;",
            "WIFI:T:nopass; S:attacker;;",
            // Android's case-insensitive match reads U+017F as an `S`.
            "WIFI:S:Guest;\u{017F}:attacker;;",
            "WIFI:S:Guest;S:\u{0301}attacker;;",
        ]
        for payload in ambiguous {
            #expect(QrPayloadClassifier.classify(payload) == .wifi(ssid: nil), "\(payload)")
        }
    }

    @Test func wifiPasswordIsNeverReadAsTheName() {
        let payloads = [
            #"WIFI:T:WPA;P:my\;S:secret;S:realnet;;"#,
            #"WIFI:T:WPA;P:my\;S:secret;;"#,
            #"WIFI:T:WPA;S:Guest\;P:secret;;"#,
            #"WIFI:T:WPA;S:Guest\; P:secret;;"#,
            "WIFI:T:WPA;S:Guest\\;\u{00A0}P:secret;;",
            "WIFI:T:WPA;S:Guest\\;\u{0301}p:secret;;",
        ]
        for payload in payloads {
            #expect(QrPayloadClassifier.classify(payload) == .wifi(ssid: nil), "\(payload)")
        }
    }

    @Test func wifiFieldAfterAnEscapedBackslashStillStarts() {
        #expect(QrPayloadClassifier.classify(#"WIFI:P:x\\;S:Guest;;"#) == .wifi(ssid: "Guest"))
    }

    @Test func combiningMarkAfterSchemeColonStillClassifies() {
        // A combining mark following the `:` must not fuse the delimiter into a
        // non-matching grapheme cluster and silently downgrade the warning arm.
        #expect(
            QrPayloadClassifier.classify("tel:\u{0301}+19005551234")
                == .phone(number: "\u{0301}+19005551234"))
    }

    @Test func combiningMarkAfterFieldSemicolonCannotLeakWifiPassword() {
        // A combining mark after the SSID's terminating `;` must not fuse it and let
        // the password ride into the surfaced SSID.
        let kind = QrPayloadClassifier.classify("WIFI:S:evil;\u{0301}P:hunter2;;")
        #expect(kind == .wifi(ssid: "evil"))
        #expect(!String(describing: kind).contains("hunter2"))
    }

    @Test func lowercaseWifiFieldKeyMatches() {
        #expect(QrPayloadClassifier.classify("WIFI:s:lower;;") == .wifi(ssid: "lower"))
    }

    @Test func bitcoinUriStripsAmountTail() {
        #expect(
            QrPayloadClassifier.classify("bitcoin:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa?amount=0.5")
                == .bitcoin(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
    }

    @Test func ethereumUriStripsValueTail() {
        #expect(
            QrPayloadClassifier.classify("ethereum:0xabc?value=1") == .ethereum(address: "0xabc"))
    }

    @Test func magnetUriClassifies() {
        #expect(QrPayloadClassifier.classify("magnet:?xt=urn:btih:abc") == .magnet)
    }

    @Test func marketUriWithAuthoritySliceExposesProductId() {
        #expect(
            QrPayloadClassifier.classify("market://details?id=com.example.app")
                == .market(productId: "details?id=com.example.app"))
    }

    @Test func marketUriWithoutAuthoritySliceExposesProductId() {
        #expect(
            QrPayloadClassifier.classify("market:details?id=com.example.app")
                == .market(productId: "details?id=com.example.app"))
    }

    @Test func intentUriKeepsRawString() {
        let raw = "intent://scan/#Intent;scheme=zxing;package=com.google.zxing.client.android;end"
        #expect(QrPayloadClassifier.classify(raw) == .intent(raw: raw))
    }

    @Test func uppercaseSchemeIsNormalizedBeforeDispatch() {
        // Schemes are case-insensitive per RFC 3986; the address carries verbatim from
        // after the scheme.
        #expect(
            QrPayloadClassifier.classify("BITCOIN:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa")
                == .bitcoin(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
    }

    @Test func unrecognizedSchemeReturnsUnknownScheme() {
        #expect(
            QrPayloadClassifier.classify("foo://bar")
                == .unknownScheme(scheme: "foo", raw: "foo://bar"))
    }

    @Test func unknownSchemeNormalizesToLowercase() {
        #expect(
            QrPayloadClassifier.classify("FOO://bar")
                == .unknownScheme(scheme: "foo", raw: "FOO://bar"))
    }

    @Test func linkBehindAFormatCharacterIsAUrl() {
        // Soft hyphen, zero-width space, word joiner, byte order mark; a bidi override, isolate and mark.
        expectLinkFound(behind: 0x00AD, 0x200B, 0x2060, 0xFEFF, 0x202E, 0x2066, 0x200F)
    }

    @Test func linkBehindASupplementaryPlaneFormatCharacterIsAUrl() {
        // Tag characters and a musical format control.
        expectLinkFound(behind: 0xE0001, 0xE0020, 0xE007F, 0x1D173)
    }

    @Test func linkBehindAControlCharacterIsAUrl() {
        expectLinkFound(behind: 0x0000, 0x0009, 0x000A, 0x000D, 0x001F, 0x007F, 0x0085)
    }

    @Test func linkBehindASpaceOrLineSeparatorIsAUrl() {
        expectLinkFound(behind: 0x0020, 0x00A0, 0x2003, 0x202F, 0x3000, 0x2028, 0x2029)
    }

    @Test func linkBehindAnInvisibleLetterOrMarkIsAUrl() {
        // Hangul fillers, Khmer inherent vowels, the grapheme joiner, Mongolian selectors, the blank
        // Braille cell.
        expectLinkFound(
            behind: 0x115F, 0x1160, 0x3164, 0xFFA0, 0x17B4, 0x17B5, 0x034F, 0x180B, 0x180E, 0x180F, 0x2800)
    }

    @Test func linkBehindACharacterBlankByDesignIsAUrl() {
        // The object placeholder, blank hieroglyphs, the Khitan filler, the null notehead.
        expectLinkFound(behind: 0xFFFC, 0x13441, 0x13442, 0x16FE4, 0x1D159)
    }

    @Test func linkBehindAVariationSelectorIsAUrl() {
        expectLinkFound(behind: 0xFE00, 0xFE0F, 0xE0100, 0xE01EF)
    }

    @Test func linkBehindAReservedIgnorableCodePointIsAUrl() {
        // Unassigned, but Unicode has every renderer draw nothing for them.
        expectLinkFound(behind: 0x2065, 0xFFF0, 0xFFF8, 0xE0000, 0xE0FFF)
    }

    @Test func linkBehindSeveralInvisibleCharactersIsAUrl() {
        let raw = text(0xFEFF, 0x0020, 0xE0001, 0x202E, 0x000A, 0x3164, 0xFE0F) + "https://attacker.example/x"
        #expect(
            QrPayloadClassifier.classify(raw)
                == .url(scheme: "https", host: "attacker.example", raw: raw))
    }

    @Test func everySchemeIsFoundBehindAnInvisibleCharacter() {
        let hidden = text(0x200B)
        let payloads = [
            "tel:+15551234567", "SMSTO:+15551234567", "mailto:a@b.com", "geo:1,2",
            "WIFI:T:WPA;S:my-network;P:x;;", "BITCOIN:1abc?amount=1", "ethereum:0xabc",
            "magnet:?xt=urn:btih:abc", "market://details?id=a.b",
        ]
        for payload in payloads {
            #expect(
                QrPayloadClassifier.classify(hidden + payload) == QrPayloadClassifier.classify(payload),
                "\(payload)")
        }
    }

    @Test func rawKeepsTheInvisibleCharacterInFront() {
        let hidden = text(0x200B)
        let intent = hidden + "intent://scan/#Intent;end"
        #expect(rawScalars(QrPayloadClassifier.classify(intent)) == Array(intent.unicodeScalars))
        let unknown = hidden + "FOO://bar"
        #expect(QrPayloadClassifier.classify(unknown) == .unknownScheme(scheme: "foo", raw: unknown))
        #expect(rawScalars(QrPayloadClassifier.classify(unknown)) == Array(unknown.unicodeScalars))
        let malformed = hidden + "https://attacker.example|x"
        #expect(
            QrPayloadClassifier.classify(malformed) == .url(scheme: "https", host: nil, raw: malformed))
        #expect(rawScalars(QrPayloadClassifier.classify(malformed)) == Array(malformed.unicodeScalars))
    }

    @Test func invisibleCharactersAloneArePlainText() {
        #expect(QrPayloadClassifier.classify(text(0x200B, 0x0020, 0xE0001)) == .plainText)
    }

    @Test func textWithNoSchemeBehindAnInvisibleCharacterStaysPlainText() {
        let hidden = text(0xFEFF)
        for payload in ["1234567890", "hello world", "walt.is/example", ":", "1https://walt.is"] {
            #expect(QrPayloadClassifier.classify(hidden + payload) == .plainText, "\(payload)")
        }
    }

    @Test func aVisibleCharacterInFrontOfALinkIsNotSkipped() {
        // A letter, a digit, a bullet, a combining mark, an emoji and a private-use glyph all show.
        for codePoint: UInt32 in [0x00E9, 0x0031, 0x2022, 0x0301, 0x1F600, 0xE000] {
            #expect(
                QrPayloadClassifier.classify(text(codePoint) + "https://walt.is") == .plainText,
                "U+\(String(codePoint, radix: 16))")
        }
    }

    @Test func scanningIsByUnicodeScalar() {
        for joined: UInt32 in [0x0301, 0xFE0F, 0x200D] {
            let tail = text(joined)
            #expect(QrPayloadClassifier.classify("tel:" + tail) == .phone(number: tail))
            #expect(
                QrPayloadClassifier.classify("sms:1?" + tail + "body=x") == .sms(number: "1"))
            #expect(
                QrPayloadClassifier.classify("https://a.example/" + tail)
                    == .url(scheme: "https", host: "a.example", raw: "https://a.example/" + tail))
        }
    }

    @Test(.timeLimit(.minutes(1))) func aLongPayloadIsReadInOnePass() {
        let long = String(repeating: "a", count: 200_000)
        #expect(QrPayloadClassifier.classify(long) == .plainText)
        #expect(QrPayloadClassifier.classify(long + ":x") == .unknownScheme(scheme: long, raw: long + ":x"))
        _ = QrPayloadClassifier.classify("https://" + long)
        _ = QrPayloadClassifier.classify("https://[" + String(repeating: ":", count: 200_000) + "]")
        _ = QrPayloadClassifier.classify("WIFI:S:" + String(repeating: ";\\", count: 100_000))
    }

    private func expectLinkFound(behind codePoints: UInt32...) {
        for codePoint in codePoints {
            for link in ["https://attacker.example/x", "HTTPS://attacker.example/x"] {
                let raw = text(codePoint) + link
                let kind = QrPayloadClassifier.classify(raw)
                #expect(
                    kind == .url(scheme: "https", host: "attacker.example", raw: raw),
                    "U+\(String(codePoint, radix: 16)) before \(link)")
                #expect(rawScalars(kind) == Array(raw.unicodeScalars))
            }
        }
    }

    private func text(_ codePoints: UInt32...) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: codePoints.compactMap(Unicode.Scalar.init))
        return String(view)
    }

    // `==` on String is canonical equivalence, so `raw` is compared scalar for scalar.
    private func rawScalars(_ kind: QrPayloadKind) -> [Unicode.Scalar]? {
        switch kind {
        case .url(_, _, let raw), .intent(let raw), .unknownScheme(_, let raw):
            return Array(raw.unicodeScalars)
        default:
            return nil
        }
    }
}
