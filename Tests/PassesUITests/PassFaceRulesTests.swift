import CoreGraphics
import Foundation
import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// The rules the pass face draws by, apart from its views.
@Suite("Pass face rules")
struct PassFaceRulesTests {
    private static let zone = TimeZone(secondsFromGMT: 0) ?? .current
    private static let english = PassLocale("en")

    @Test func anExpiredPassReadsExpiredWithItsDayInTheLocaleAndZone() throws {
        let at = PassInstant(epochMillis: 1_700_000_000_000)
        let words = try #require(expiredWords(.expired(at: at), locale: Self.english, timeZone: Self.zone))
        #expect(words == ExpiredWords(word: "Expired", date: "Nov 14, 2023"))
        #expect(words.onOneLine == "Expired \u{2068}Nov 14, 2023\u{2069}")
        let east = try #require(TimeZone(secondsFromGMT: 14 * 3600))
        let later = expiredWords(.expired(at: at), locale: Self.english, timeZone: east)
        #expect(later?.date == "Nov 15, 2023")
    }

    @Test func aVoidedPassHasNoDateAndACurrentOneNoWords() {
        let words = expiredWords(.voided, locale: Self.english, timeZone: Self.zone)
        #expect(words == ExpiredWords(word: "Voided", date: nil))
        #expect(words?.onOneLine == "Voided")
        #expect(expiredWords(.none, locale: Self.english, timeZone: Self.zone) == nil)
    }

    @Test(arguments: [Int64.min, -1, 253_402_300_800_000, Int64.max])
    func aDateOutOfRangeIsLeftOut(millis: Int64) {
        let state = ExpiredOverlayState.expired(at: PassInstant(epochMillis: millis))
        let words = expiredWords(state, locale: Self.english, timeZone: Self.zone)
        #expect(words == ExpiredWords(word: "Expired", date: nil))
    }

    @Test func aDateOverTheBoundIsLeftOut() {
        #expect(expiredOn(String(repeating: "d", count: 32)).date != nil)
        #expect(expiredOn(String(repeating: "d", count: 33)).date == nil)
    }

    @Test func aWashPairIsTakenFromFourAndAHalfToOne() {
        let white = ArgbColor(argb: 0xFFFF_FFFF)
        #expect(washRefusal(ground: white, ink: ArgbColor(argb: 0xFF76_7676)) == nil)
        #expect(washRefusal(ground: white, ink: ArgbColor(argb: 0xFF77_7777)) != nil)
        #expect(washRefusal(ground: white, ink: ArgbColor(argb: 0xFE00_0000))?.contains("opaque") == true)
        #expect(washRefusal(ground: ArgbColor(argb: 0x0000_0000), ink: white)?.contains("opaque") == true)
        #expect(abs(wcagContrast(white, ArgbColor(argb: 0xFF00_0000)) - 21) < 0.001)
    }

    @Test func theTileLetterIsTheFirstLetterOrDigit() {
        #expect(tileLetter("  \u{200B}(Acme)") == "A")
        #expect(tileLetter("\u{1F34E} \u{2139}\u{FE0F} beta") == "b")
        #expect(tileLetter("e\u{0301}clair") == "\u{00E9}")
        #expect(tileLetter("7 Days") == "7")
        #expect(tileLetter("\u{1F34E} !") == "")
        #expect(tileLetter("o" + String(repeating: "\u{0E49}", count: 40)) == "o")
    }

    @Test func onlyTextThatMayDrawInColourGoesThroughTheInk() {
        #expect(!mayDrawInColour("Gate 12 #*, \u{00E9}\u{4E2D}\u{2068}\u{2026}\u{2069}"))
        for text in ["\u{1F34E}", "\u{263A}\u{FE0F}", "\u{E000}", "\u{0378}", "\u{1F1EA}"] {
            #expect(mayDrawInColour(text))
        }
    }

    @Test func theDisplayFaceJudgesEveryScalarButALineFeed() {
        let letters = DisplayFace(fontName: "F") { $0.properties.isAlphabetic }
        #expect(letters.covers("ab\ncd"))
        #expect(!letters.covers("ab cd"))
        #expect(!letters.covers("ab\r\ncd"))
    }

    @Test func aSlotDecodesAtTwiceItsPixelsAndNeverOverTheDefault() {
        #expect(FaceSlot.bounds(109, 34, scale: 3) == ImageRenderBounds(maxWidthPx: 654, maxHeightPx: 204))
        let most = ImageRenderBounds.default
        #expect(FaceSlot.bounds(375, 144, scale: 100) == most)
        #expect(FaceSlot.bounds(375, 144, scale: .nan) == most)
        #expect(FaceSlot.bounds(1, 1, scale: 0) == ImageRenderBounds(maxWidthPx: 1, maxHeightPx: 1))
    }

    @Test func slotsTakeTheirShapesFromTheHeaderWithinLimits() {
        #expect(FaceSlot.logoWidth(solidPng(0, 68, 68)) == 34)
        #expect(FaceSlot.logoWidth(solidPng(0, 500, 10)) == FaceSlot.logoMaxWidth)
        #expect(FaceSlot.logoWidth(solidPng(0, 1, 100)) == FaceSlot.logoMinWidth)
        #expect(FaceSlot.logoWidth(ImageBytes(bytes: Data([1]))) == 34)
        #expect(FaceSlot.thumbnailSize(ImageBytes(bytes: Data([1]))) == FaceSlot.thumbnail)
        #expect(FaceSlot.thumbnailSize(solidPng(0, 10, 10)) == CGSize(width: 80, height: 80))
    }

    @Test func aStripRulesOutABackgroundAndThumbnailForEveryLocale() {
        let art = solidPng(0, 2, 2)
        let pass = Pass(
            type: .eventTicket, serialNumber: "S", description: "D", organizationName: "O", colors: PassColors(),
            frontFields: PassFields(), backFields: [], images: [.background: art, .thumbnail: art],
            localizedImages: [PassLocale("de"): [.strip: art]])
        #expect(pass.faceImage(.background, locale: Self.english, scale: 2) == nil)
        #expect(pass.faceImage(.thumbnail, locale: Self.english, scale: 2) == nil)
        #expect(pass.faceImage(.strip, locale: Self.english, scale: 2) == art)
    }

    @Test func aLongValueIsCutForTheFaceAndReadWhole() {
        let context = FieldValueContext(locale: Self.english, timeZone: Self.zone, nowEpochMillis: 0)
        let long = String(repeating: "word ", count: 800)
        let cut = FaceField(
            PassField(key: "k", label: long, value: long), strings: .empty, context: context,
            units: FrontText.headerUnits)
        #expect(cut.value.utf16.count <= FrontText.headerUnits + 4)
        #expect((cut.label?.utf16.count ?? 0) <= FrontText.headerUnits + 4)
        #expect(cut.speech.value == long)
    }
}

/// The allowance for the face's text stands far past what a real pass states.
@Suite("Pass face allowance")
struct PassFaceAllowanceTests {
    private static let german: [(label: String, value: String)] = [
        ("Voraussichtliche Abflugzeit", "Donnerstag, 24. Dezember 2026, 18:45 Uhr"),
        ("Buchungsreferenz", "QX7K2M"),
        ("Flugsteig", "Terminal 1, Bereich Z, Flugsteig Z58"),
        (
            "Abflughafen",
            "Frankfurt am Main Internationaler Flughafen, Terminal 1, Abflughalle B, Schalter 401 bis 456"
        ),
        (
            "Zielflughafen",
            "Berlin Brandenburg Willy Brandt, Terminal 2, Anschluss an die Flughafen-Express-Züge im Untergeschoss"
        ),
        (
            "Fluggastname",
            "Professorin Doktor Maximiliane Elisabeth Schwarzenberger-Oberndörfer"
        ),
        (
            "Sitzplatznummer",
            "34 C, Gang, Notausgangsreihe mit zusätzlicher Beinfreiheit im hinteren Kabinenbereich"
        ),
        ("Beförderungsklasse", "Premium-Economy-Komfortklasse"),
        (
            "Gepäckbestimmungen",
            "Zwei Gepäckstücke bis 23 kg und ein Handgepäckstück bis 8 kg. Sondergepäck bitte vorab anmelden."
        ),
        (
            "Vielfliegernummer",
            "992 004 118 273 645, Senator-Status mit Zugang zu allen Lounges im Sicherheitsbereich"
        ),
        (
            "Einstiegsgruppe",
            "Gruppe 2, Fensterplätze zuerst, bitte halten Sie Ihren Ausweis beim Einsteigen bereit"
        ),
        (
            "Umsteigeverbindung",
            "Weiterflug nach Hamburg um 21:10 Uhr ab Flugsteig A12, Gepäck wird bis zum Ziel durchgeleitet"
        ),
        (
            "Hinweis zur Mitnahme",
            "Flüssigkeiten nur in Behältern bis 100 ml in einem durchsichtigen, wiederverschließbaren Beutel mitführen."
        ),
        (
            "Kundendienst",
            "Rund um die Uhr erreichbar unter +49 30 1234567, per E-Mail oder an jedem Serviceschalter im Terminal"
        ),
        (
            "Allgemeine Beförderungsbedingungen",
            "Nicht übertragbar. Umbuchung bis zwei Stunden vor Abflug gegen Gebühr möglich, Erstattung der Steuern "
                + "und Flughafenentgelte auf Antrag."
        ),
    ]
    private static let japanese: [(label: String, value: String)] = [
        ("出発予定時刻", "2026年12月24日（木）午後6時45分"),
        ("予約番号", "QX7K2M"),
        ("搭乗口", "第2ターミナル 本館南側 62番搭乗口"),
        ("出発空港", "東京国際空港（羽田空港）第2ターミナル"),
        ("到着空港", "新千歳空港 国内線旅客ターミナルビル"),
        ("ご搭乗者氏名", "山田 太郎 様"),
        ("座席番号", "34C 通路側 非常口座席"),
        ("ご利用クラス", "プレミアムクラス"),
        ("手荷物のご案内", "お預けの手荷物は合計100キログラムまで、機内持ち込みは10キログラムまでです。"),
        ("お得意様番号", "992 004 118 273 645"),
        ("搭乗グループ", "グループ2（窓側のお客様から）"),
        ("乗り継ぎ便", "函館行き 21時10分発 12番搭乗口からご搭乗ください"),
        ("保安検査のご注意", "液体物は100ミリリットル以下の容器に入れ、透明な袋にまとめてお持ちください。"),
        ("お問い合わせ", "年中無休で承ります 0570-000-000。空港の各カウンターでもご相談いただけます。"),
        (
            "運送約款に関するご案内",
            "本券はご本人様に限り有効です。出発時刻の二時間前まで所定の手数料にて変更を承ります。税金と空港使用料は申請により払い戻しいたします。お客様のご都合による場合を除き手数料はかかりません。"
        ),
    ]

    /// Three header fields, two primary, four secondary and six auxiliary.
    private func fields(_ texts: [(label: String, value: String)]) -> PassFields {
        let all: [PassField] = texts.enumerated().map {
            PassField(key: "\($0.offset)", label: $0.element.label, value: $0.element.value)
        }
        return PassFields(
            header: Array(all[0..<3]), primary: Array(all[3..<5]), secondary: Array(all[5..<9]),
            auxiliary: Array(all[9..<15]))
    }

    @Test func aFieldPastTheAllowanceIsRecordedAsLeftOut() throws {
        let context = FieldValueContext(locale: PassLocale("en"), timeZone: .gmt, nowEpochMillis: 0)
        let full = (0..<16).map { PassField(key: "\($0)", value: String(repeating: "v", count: 128)) }
        let texts = { (fields: [PassField]) in
            let pass = FacePass(secondary: fields).pass
            return FaceTexts(pass: pass, logoText: nil, strings: .empty, values: context)
        }
        #expect(texts(full).secondary.count == 16 && !texts(full).leftOut)
        let past = texts(full + [PassField(key: "k", value: "x")])
        #expect(past.secondary.count == 16 && past.leftOut)
    }

    @Test @MainActor func aFaceThatLeftAFieldOutShowsAnEllipsisUnderItsLastRow() throws {
        let full: [PassField] = (0..<16).map { _ in field(String(repeating: "v", count: 128), label: nil) }
        let whole = try face(FacePass(secondary: full))
        let past = try face(FacePass(secondary: full + [field("x", label: nil)]))
        #expect(past.height > whole.height + 8)
        let rows = (whole.height - 18)..<(past.height - 18)
        #expect(past.count(of: 0x101010, rows: rows) > 0)
    }

    @Test(arguments: PassType.allCases)
    func aFullRealPassIsCutByThePerFieldLimitsAlone(type: PassType) {
        let context = FieldValueContext(locale: PassLocale("de"), timeZone: .gmt, nowEpochMillis: 0)
        for texts in [Self.german, Self.japanese] {
            let front = fields(texts)
            let pass = Pass(
                type: type, serialNumber: "S", description: "D", organizationName: "O", colors: PassColors(),
                frontFields: front, backFields: [])
            let logoText = "Deutsche Fernverkehrsgesellschaft"
            let drawn = FaceTexts(pass: pass, logoText: logoText, strings: .empty, values: context)
            let alone = { (stated: [PassField], units: Int) in
                stated.map { FaceField($0, strings: .empty, context: context, units: units) }
            }
            let route = type == .boardingPass ? 2 : front.primary.count
            #expect(drawn.logoText?.drawn == logoText)
            #expect(drawn.header == alone(front.header, FrontText.headerUnits))
            #expect(drawn.primary == alone(Array(front.primary.prefix(route)), FrontText.valueUnits))
            #expect(drawn.secondary == alone(front.secondary, FrontText.valueUnits))
            #expect(drawn.auxiliary == alone(front.auxiliary, FrontText.valueUnits))
        }
    }
}

/// What the other surfaces take from the face's rules.
@Suite("Pass face surfaces")
@MainActor struct PassFaceSurfaceTests {
    @Test func theBackPrintsAStyledValueAsTheFormatterGivesIt() throws {
        let style = FieldValueStyle(dateStyle: .medium)
        let styled = PassField(key: "k", label: "L", value: "2026-03-05T23:30:00+00:00", valueStyle: style)
        let zone = try #require(TimeZone(secondsFromGMT: 0))
        let context = FieldValueContext(locale: PassLocale("en"), timeZone: zone, nowEpochMillis: 0)
        let printed = formatFieldValue(styled, strings: .empty, context: context)
        let back = { (field: PassField) in
            let pass = FacePass(back: [field]).pass
            let view = PassBack(
                pass: pass, onUrlIntent: { _ in }, onPhoneIntent: { _ in }, onEmailIntent: { _ in },
                telemetry: NoopUiTelemetryGuard(), nowEpochMillis: 0)
            return try pixels(view.environment(\.timeZone, zone).background(Color.white))
        }
        let first = try back(styled)
        #expect(first.box { $0 != FaceShot.Color(0xFFFFFF) } != nil, "nothing was drawn")
        let second = try back(PassField(key: "k", label: "L", value: printed))
        #expect(first == second)
    }

    @Test func aDateOnTheFaceIsTheDayInTheEnvironmentsZone() throws {
        var content = FacePass()
        content.expires = 1_700_000_000_000
        let pass = content.pass
        let shot = { (hours: Int) in
            let front = PassFront(
                pass: pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard(),
                nowEpochMillis: 1_800_000_000_000)
            let zone = TimeZone(secondsFromGMT: hours * 3600) ?? .current
            return try pixels(front.environment(\.timeZone, zone))
        }
        #expect(try shot(0) != shot(14))
    }

    @Test func thePillGivesTheDate() throws {
        let pill = { (millis: Int64) in
            let state = ExpiredOverlayState.expired(at: PassInstant(epochMillis: millis))
            return try pixels(ExpiredOverlay(state: state).frame(height: 100))
        }
        #expect(try pill(1_700_000_000_000) != pill(1_600_000_000_000))
    }
}
