import Foundation
import PassesCore
import Testing

@testable import PassesUI

/// `codeActionWords`: the kernel's words for what a code does, for a photo confirm to draw. Port of
/// Android's `CodeActionWordsTest`.
@Suite("Code action words")
struct CodeActionWordsTests {

    private static let english = PassLocale("en")
    private static let bitcoin = "bc1qar0srrr7xfkvy5l643lydnw9re59gtzzwf5mdq"
    private static let ethereum = "0x71C7656EC7ab88b098defB751B7401B5f6d8976F"

    // MARK: - The words

    @Test func eachKindYieldsItsSentenceAndWhatItQuotes() {
        let expected: [(String, String, String?)] = [
            ("https://adgang.example/kort?id=1", "It opens", "adgang.example"),
            ("tel:+4512345678", "It calls", "+4512345678"),
            ("sms:+4512345678?body=hej", "It texts", "+4512345678"),
            ("mailto:hello@adgang.example?subject=hej", "It emails", "hello@adgang.example"),
            ("geo:55.6761,12.5683", "It opens a map at", "55.6761,12.5683"),
            ("WIFI:T:WPA;S:Adgang Guest;P:hunter2;;", "It joins the Wi-Fi network", "Adgang Guest"),
            ("WIFI:T:WPA;P:hunter2;;", "It joins a Wi-Fi network with no clear name", nil),
            ("bitcoin:\(Self.bitcoin)?amount=1", "It starts a Bitcoin payment to", Self.bitcoin),
            ("ethereum:\(Self.ethereum)", "It starts an Ethereum payment to", Self.ethereum),
            ("magnet:?xt=urn:btih:abc", "It starts a torrent download", nil),
            (
                "market://details?id=com.example.app", "It opens the Play Store at",
                "details?id=com.example.app"
            ),
            ("intent://scan/#Intent;end", "It starts an action in an app:", "intent://scan/#Intent;end"),
            ("foo:bar", "What it does is not recognized:", "foo:bar"),
        ]
        for (payload, sentence, quoted) in expected {
            #expect(sentenceFor(payload) == sentence, "\(payload)")
            #expect(quotedFor(payload) == quoted, "\(payload)")
        }
        // An exhaustive switch names each kind, so a new one cannot go untested.
        let kinds = expected.map { name(QrPayloadClassifier.classify($0.0)) } + [name(.plainText)]
        #expect(Set(kinds).count == 13)
    }

    @Test func aCodeWithNoKnownActionIsNamedByItsFormatAlone() {
        let names: [ScannableFormat: String] = [
            .qr: "QR code", .aztec: "Aztec code", .pdf417: "PDF417", .code128: "Code 128",
            .code39: "Code 39", .ean13: "EAN-13", .upcA: "UPC-A",
        ]
        #expect(names.count == ScannableFormat.allCases.count)
        for format in ScannableFormat.allCases {
            #expect(sentenceFor("1234567890", format) == names[format], "\(format)")
            #expect(quotedFor("1234567890", format) == nil, "\(format)")
        }
    }

    @Test func aLinkIsStatedInEveryFormatThatFlagsItAndInNoOther() {
        for format in ScannableFormat.allCases {
            let stated = format.canCarryActionablePayload() ? "It opens" : sentenceFor("1", format)
            #expect(sentenceFor("https://adgang.example", format) == stated, "\(format)")
        }
    }

    @Test func theWifiPasswordIsNeverInTheWords() {
        let payloads = [
            "WIFI:T:WPA;S:Guest;P:hunter2;;",
            "WIFI:P:hunter2;;",
            "WIFI:S:;P:hunter2;;",
            "wifi:hunter2",
            #"WIFI:S:Guest\;P:hunter2;;"#,
            #"WIFI:P:my\;S:hunter2;;"#,
        ]
        for payload in payloads {
            let words = codeActionWords(payload, format: .qr, locale: Self.english)
            #expect(!"\(words.sentence) \(words.quoted ?? "")".contains("hunter2"), "\(payload)")
        }
    }

    // MARK: - Links: the host a phone opens, or the whole link

    @Test func aLinkIsQuotedByTheHostItOpens() {
        let hosts = [
            ("https://bank.example@evil.example", "evil.example"),
            ("https://bank.example:443@evil.example/login", "evil.example"),
            ("https://bank.example%2F@evil.example", "evil.example"),
            ("https://evil.example#@bank.example", "evil.example"),
            ("https://evil.example?@bank.example", "evil.example"),
            ("https://evil.example:8443/x", "evil.example"),
            ("https://192.168.0.1/x", "192.168.0.1"),
            ("https://[::1]:8080/x", "[::1]"),
            ("https://xn--pple-43d.example/", "xn--pple-43d.example"),
            ("https://evil.example./x", "evil.example"),
            ("HTTPS://EVIL.EXAMPLE/X", "evil.example"),
            ("https://bank.example@evil.example/a b", "evil.example"),
            ("https://bank.example@evil.example/##", "evil.example"),
            ("https://bank.example\u{2215}login@evil.example/|", "evil.example"),
        ]
        for (link, host) in hosts {
            #expect(sentenceFor(link) == "It opens", "\(link)")
            #expect(quotedFor(link) == host, "\(link)")
        }
    }

    @Test func aLinkWithNoReadableHostIsQuotedWhole() {
        let tail = "/" + String(repeating: "a", count: 200)
        let links = [
            "https://\u{0430}pple.example" + tail,
            "https://b\u{00FC}cher.example" + tail,
            "https://a@b@evil.example" + tail,
            "https://%65vil.example" + tail,
            "https://evil.example\\@bank.example" + tail,
            "https:evil.example" + tail,
            "https:///evil.example" + tail,
            "http://",
        ]
        for link in links {
            #expect(sentenceFor(link) == "It opens", "\(link)")
            #expect(quotedFor(link) == link, "\(link)")
        }
    }

    // MARK: - What is quoted

    @Test func whatSaysWhereACodeLeadsIsNeverCut() {
        let long = String(repeating: "1", count: 300)
        let host = String(repeating: "a.", count: 100) + "evil.example"
        let intent = "intent:#Intent;x=\(long);S.browser_fallback_url=https://evil.example;end"
        let whole = [
            ("https://\(host)/x", host),
            ("tel:\(long)", long),
            ("sms:\(long)", long),
            ("smsto:+4512345678:\(long)", "+4512345678:\(long)"),
            ("mailto:\(long)@a.example", "\(long)@a.example"),
            ("geo:1,2?q=\(long)", "1,2?q=\(long)"),
            ("WIFI:S:\(long);;", long),
            ("bitcoin:\(long)", long),
            ("ethereum:\(long)", long),
            ("market://details?x=\(long)&id=com.evil.app", "details?x=\(long)&id=com.evil.app"),
            (intent, intent),
        ]
        for (payload, quoted) in whole {
            #expect(quotedFor(payload) == quoted, "\(payload)")
        }
    }

    @Test func aQueryThatCanLeadElsewhereHasTheWholePayloadQuoted() {
        let payloads = [
            "bitcoin:\(Self.bitcoin)?amount=1&lightning=lnbc1evil",
            "bitcoin:\(Self.bitcoin)?r=https://evil.example/pay",
            "bitcoin:\(Self.bitcoin)?%6cightning=lnbc1evil",
            "ethereum:\(Self.ethereum)@1/transfer?address=0xbad&uint256=1e9",
            "ethereum:\(Self.ethereum)?address=0xbad",
            "sms://open?addresses=+4590012345&body=YES",
            "mailto:hello@bank.example?to=evil@evil.example",
            "mailto:hello@bank.example?subject=x&BCC=evil@evil.example",
            "mailto:hello@bank.example?subject=x%26to=evil@evil.example",
            "mailto:a@b.example?subjectto=x",
            "mailto:a@a.example?\u{0301}to=b@b.example",
            "mailto:a@a.example?subject=x&\u{FE0F}bcc=b@b.example",
        ]
        for payload in payloads {
            #expect(quotedFor(payload) == payload, "\(payload)")
        }
    }

    @Test func aQueryThatCannotLeadElsewhereIsLeftOut() {
        let parts = [
            ("bitcoin:\(Self.bitcoin)?amount=1&label=a&message=b", Self.bitcoin),
            ("ethereum:\(Self.ethereum)@1?value=1e18&gas=1", "\(Self.ethereum)@1"),
            ("mailto:hello@adgang.example?subject=a&body=b", "hello@adgang.example"),
        ]
        for (payload, part) in parts {
            #expect(quotedFor(payload) == part, "\(payload)")
        }
    }

    @Test func aNumberIsQuotedWithAllADialerWouldKeep() {
        #expect(quotedFor("tel:112?0900123456") == "112?0900123456")
        let sms = "sms:+4511111111:\(String(repeating: "a", count: 51)),+45900123456?body=YES"
        #expect(quotedFor(sms)?.hasSuffix(",+45900123456") == true)
    }

    @Test func textWithAnUnknownSchemeIsCutBetweenWordsAndSaysSo() {
        let rest = String(repeating: " words that nobody needs to read", count: 10)
        let x60 = String(repeating: "x", count: 60)
        let x42 = String(repeating: "x", count: 42)

        #expect(
            quotedFor("Note: the door is at the back of the house, ring twice" + rest)
                == "Note: the door is at the back of the house, ring\u{2026}")
        #expect(quotedFor("Note: " + x60 + rest) == "Note:\u{2026}")
        #expect(quotedFor("foo:" + x60 + rest) == "foo:" + x60 + "\u{2026}")
        #expect(quotedFor("Note: " + x42) == "Note: " + x42)
    }

    // Android counts UTF-16 units, so a two-unit character fills two of the 48.
    @Test func theQuoteIsMeasuredInUtf16Units() {
        let wide = String(repeating: "\u{1F600}", count: 21)
        #expect(quotedFor("Note: \(wide) tail") == "Note: \(wide)\u{2026}")
        #expect(quotedFor("Note:  " + String(repeating: "x", count: 60)) == "Note:\u{2026}")
    }

    @Test func anAddressOrLinkUnderAnUnknownSchemeIsNeverShortened() {
        let host = String(repeating: "a.", count: 100)
        let payloads = [
            "litecoin:ltc1qw508d6qejxtdg4y5r3zarvary0c5xw7kgmn4n9",
            "bitcoincash:qpm2qsznhks23z7629mms6cwef74vcwvy22gdx6a",
            "foo://\(host)evil.example/",
            "foo:open?url=https%3A%2F%2F\(host)evil.example",
            "Note: read more than forty-eight characters of this at https://evil.example/ now",
        ]
        for payload in payloads {
            #expect(quotedFor(payload) == payload, "\(payload)")
        }
    }

    @Test func blanksAroundTextDoNotPushItOutOfTheQuote() {
        let blanks = String(repeating: " ", count: 60)
        #expect(quotedFor(blanks + "foo:bar" + blanks) == "foo:bar")
    }

    @Test func aHiddenCharacterIsWrittenOutAndNoneActs() {
        #expect(quotedFor("tel:123\u{202E}456") == "123[U+202E]456")
        #expect(quotedFor("https://evil.example\u{200B}/") == "https://evil.example[U+200B]/")
        // A blank by design: it leaves a gap, or nothing at all.
        #expect(quotedFor("tel:+45\u{3164}123") == "+45[U+3164]123")
        // What gives an emoji its colours stays, and so does a space.
        #expect(quotedFor("WIFI:S:Caf\u{00E9} \u{2615}\u{FE0F};;") == "Caf\u{00E9} \u{2615}\u{FE0F}")
        #expect(quotedFor("WIFI:S:Guest\u{2029}It is safe;;") == "Guest[U+2029]It is safe")
        #expect(quotedFor("foo:\u{E0001}") == "foo:[U+E0001]")
    }

    @Test func aLineFeedInAQuotedPayloadIsWrittenOut() {
        #expect(quotedFor("foo:a\nb") == "foo:a[U+000A]b")
        #expect(quotedFor("intent:x\r\ny") == "intent:x[U+000D][U+000A]y")
    }

    @Test func anEmojiInAQuotedPayloadStaysWhole() {
        let payload = "foo:a\u{1F600}b"
        #expect(quotedFor(payload).map { Array($0.unicodeScalars) } == Array(payload.unicodeScalars))
    }

    @Test func theQuotedPartIsIsolatedAndAPayloadCannotCloseTheIsolate() throws {
        let fsi: Unicode.Scalar = "\u{2068}"
        let pdi: Unicode.Scalar = "\u{2069}"
        let payloads = [
            "tel:1\u{2069}2", "WIFI:S:a\u{2069}\u{2068};;",
            "foo:" + String(repeating: "x\u{2069}", count: 100), "https://a.example",
        ]
        for payload in payloads {
            let words = codeActionWords(payload, format: .qr, locale: Self.english)
            let quoted = Array(try #require(words.quoted).unicodeScalars)
            #expect(quoted.first == fsi, "\(payload)")
            #expect(quoted.last == pdi, "\(payload)")
            var inside = String.UnicodeScalarView()
            inside.append(contentsOf: quoted.dropFirst().dropLast())
            #expect(!FieldLinkScanner.containsRenderingHazard(String(inside)), "\(payload)")
        }
    }

    @Test func aSentenceThatWaitsForAQuoteNeverGetsABlankOne() {
        let nameless = [
            "tel:", "sms: ", "mailto:?subject=x", "geo:", "bitcoin:?amount=1", "ethereum:", "market:",
        ]
        for payload in nameless {
            #expect(quotedFor(payload) == payload, "\(payload)")
        }
        for blank in [" ", "\u{3164}", "\u{2800}"] {
            let payload = "WIFI:S:\(blank);P:x;;"
            #expect(sentenceFor(payload) == "It joins a Wi-Fi network with no clear name")
            #expect(quotedFor(payload) == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aLongPayloadIsReadInOnePass() {
        let long = String(repeating: "a", count: 200_000)
        for payload in [
            "foo:" + long, "https://" + long, "bitcoin:x?" + long,
            "mailto:x?" + String(repeating: "&", count: 200_000), "tel:" + long,
            "tel:" + String(repeating: "\u{202E}", count: 200_000),
        ] {
            _ = codeActionWords(payload, format: .qr, locale: Self.english)
        }
    }

    // MARK: - The locale

    @Test func englishIsTheOnlyLanguageTheKernelHasToday() {
        // A second language changes every document that says English is the only one.
        #expect(Set(codeWordsByLanguage.keys) == ["en"])
        #expect(codeWordsByLanguage["en"] == englishCodeWords)
    }

    @Test func aLocaleTheKernelHasNoWordsForGetsEnglish() {
        for tag in ["en-GB", "da-DK", "", "-", "\u{202E}xx"] {
            let words = codeActionWords("foo:bar", format: .qr, locale: PassLocale(tag))
            #expect(words.sentence == "What it does is not recognized:", "tag '\(tag)'")
        }
    }

    @Test func aTagIsMatchedByItsLanguageWhateverItsRegionOrScript() {
        let other = CodeWords(
            url: "1", phone: "2", sms: "3", mailto: "4", geo: "5", wifiNamed: "6", wifiUnnamed: "7",
            bitcoin: "8", ethereum: "9", magnet: "10", market: "11", intent: "12", unknownScheme: "13",
            qr: "14", aztec: "15", pdf417: "16", code128: "17", code39: "18", ean13: "19", upcA: "20")
        let table = ["xx": other, "en": englishCodeWords]
        for tag in ["xx", "xx-YY", "xx_YY", "xx-Latn-YY"] {
            #expect(codeWords(for: PassLocale(tag), in: table) == other, "\(tag)")
        }
        for tag in ["XX", "yy-xx", "en-GB", ""] {
            #expect(codeWords(for: PassLocale(tag), in: table) == englishCodeWords, "\(tag)")
        }
    }

    // MARK: - The shape

    @Test func theWordsComeFromOneFunctionOfAPayloadAFormatAndALocale() throws {
        let _: (String, ScannableFormat, PassLocale) -> CodeActionWords = codeActionWords
        // Besides this file only the confirm sheet, which draws them, names the function or result.
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("../../Sources").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        try #require(!files.isEmpty)
        let naming = try files.filter {
            try String(contentsOf: $0, encoding: .utf8).lowercased().contains("codeactionwords")
        }
        #expect(
            naming.map(\.lastPathComponent).sorted() == ["BarcodeCreateConfirmSheet.swift", "CodeActionWords.swift"])
        let words = try #require(naming.first { $0.lastPathComponent == "CodeActionWords.swift" })
        let source = try String(contentsOf: words, encoding: .utf8)
        #expect(source.components(separatedBy: "func ").count == 2)
        // The one initializer is the internal one, so a host cannot build the words.
        #expect(source.components(separatedBy: "init(").count == 2)
        #expect(!source.contains("public init"))
    }

    @Test func theTextOfTheWordsIsNotTheirsToPrint() {
        let words = codeActionWords("tel:12345", format: .qr, locale: Self.english)
        #expect(!String(describing: words).contains("12345"))
        #expect(!String(reflecting: words).contains("12345"))
    }

    // MARK: - Helpers

    private func sentenceFor(_ payload: String, _ format: ScannableFormat = .qr) -> String {
        codeActionWords(payload, format: format, locale: Self.english).sentence
    }

    /// What is quoted, without its isolates.
    private func quotedFor(_ payload: String, _ format: ScannableFormat = .qr) -> String? {
        guard let quoted = codeActionWords(payload, format: format, locale: Self.english).quoted else {
            return nil
        }
        var inside = String.UnicodeScalarView()
        inside.append(contentsOf: quoted.unicodeScalars.dropFirst().dropLast())
        return String(inside)
    }

    private func name(_ kind: QrPayloadKind) -> String {
        switch kind {
        case .plainText: return "plainText"
        case .url: return "url"
        case .phone: return "phone"
        case .sms: return "sms"
        case .mailto: return "mailto"
        case .geo: return "geo"
        case .wifi: return "wifi"
        case .bitcoin: return "bitcoin"
        case .ethereum: return "ethereum"
        case .magnet: return "magnet"
        case .market: return "market"
        case .intent: return "intent"
        case .unknownScheme: return "unknownScheme"
        }
    }
}
