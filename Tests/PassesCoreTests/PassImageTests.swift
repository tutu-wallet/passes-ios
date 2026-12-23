import Foundation
import Testing

@testable import PassesCore

/// Which archive entries become pass images, and which one `pickImage` draws.
@Suite("Pass images")
struct PassImageTests {
    private let png = pngBytes(width: 2, height: 2)

    private func parse(_ files: [ZipBuilder.File], config: ParserConfig = ParserConfig()) -> ParseResult {
        let payload = [ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())] + files
        let archive = PkpassFixtures.unsignedArchive(payload: payload)
        return PassParserFactory.create(config: config).parse(source: .bytes(Data(archive)))
    }

    private func parsed(_ files: [ZipBuilder.File], config: ParserConfig = ParserConfig()) throws -> ParsedPass {
        let result = parse(files, config: config)
        guard case .success(let parsed) = result else {
            Issue.record("not parsed: \(result)")
            throw Refused()
        }
        return parsed
    }

    private struct Refused: Error {}

    private func limit(_ limit: ResourceLimit) -> ParseResult {
        .malformed(reason: .resourceLimitExceeded(limit: limit))
    }

    @Test func onlyAReadablePngIsKept() throws {
        var wrongLength = png
        wrongLength[11] = 12
        let result = try parsed([
            ZipBuilder.File("icon.png", png),
            ZipBuilder.File("logo.png", [0xFF, 0xD8, 0xFF, 0xE0]),
            ZipBuilder.File("strip.png", Array(png.prefix(28))),
            ZipBuilder.File("footer.png", []),
            ZipBuilder.File("thumbnail.png", wrongLength),
            ZipBuilder.File("en.lproj/logo.png", [1, 2, 3]),
            ZipBuilder.File("other.png", [1]),
        ])
        #expect(Set(result.pass.images.keys) == [.icon])
        #expect(result.pass.localizedImages.isEmpty)
    }

    @Test func localizedImagesAreKeptByLocaleAndRole() throws {
        let result = try parsed([
            ZipBuilder.File("de.lproj/logo@2x.png", png),
            ZipBuilder.File("fr.lproj/STRIP.PNG", png),
            ZipBuilder.File("a.lproj/b/logo.png", png),
            ZipBuilder.File("images/logo.png", png),
            ZipBuilder.File(".lproj/logo.png", png),
            ZipBuilder.File("de.LPROJ/icon.png", png),
        ])
        #expect(result.pass.images.isEmpty)
        #expect(Set(result.pass.localizedImages.keys) == [PassLocale("de"), PassLocale("fr")])
        #expect(Set(result.pass.localizedImages[PassLocale("de")]!.keys) == [.logoRetina])
        #expect(result.pass.localizedImages[PassLocale("fr")]?[.strip] == ImageBytes(bytes: Data(png)))
    }

    @Test func theNameFoldIsAsciiOnly() throws {
        let result = try parsed([ZipBuilder.File("bac\u{212A}ground.png", png)])
        #expect(result.pass.images.isEmpty)
    }

    @Test func tagsThatAreOnlyCanonicallyEqualStayApart() throws {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        let result = try parsed([
            ZipBuilder.File("\(composed).lproj/logo.png", png),
            ZipBuilder.File("\(decomposed).lproj/icon.png", png),
        ])
        #expect(result.pass.localizedImages.count == 2)
        #expect(PassLocale(composed) != PassLocale(decomposed))
    }

    @Test func aLocalizedPngOverThePixelCapFailsThePass() {
        let big = pngBytes(width: 5000, height: 5000)
        #expect(parse([ZipBuilder.File("en.lproj/logo.png", big)]) == limit(.imagePixelCount))
    }

    @Test func imageLocalesCountWithStringsLocalesEachOnce() throws {
        let config = ParserConfig(maxLocaleCount: 2)
        let strings = ZipBuilder.File("en.lproj/pass.strings", #""a" = "b";"#)
        let kept = try parsed(
            [strings, ZipBuilder.File("en.lproj/logo.png", png), ZipBuilder.File("de.lproj/logo.png", png)],
            config: config)
        #expect(kept.pass.localizedImages.count == 2)
        // Counted before the PNG test.
        let over = [strings, ZipBuilder.File("de.lproj/logo.png", png), ZipBuilder.File("fr.lproj/logo.png", [1])]
        #expect(parse(over, config: config) == limit(.localeCount))
    }

    @Test func anImageLocaleTagIsHeldToTheNameCap() {
        let tag = String(repeating: "x", count: ParserConfig.defaultMaxNameChars + 1)
        #expect(parse([ZipBuilder.File("\(tag).lproj/logo.png", png)]) == limit(.nameLength))
    }

    private func pass(
        top: [ImageRole] = [], localized: [String: [ImageRole]] = [:]
    ) -> Pass {
        let images = { (roles: [ImageRole], source: String) in
            Dictionary(uniqueKeysWithValues: roles.map { ($0, ImageBytes(bytes: Data("\(source) \($0)".utf8))) })
        }
        return Pass(
            type: .generic, serialNumber: "s", description: "d", organizationName: "o", colors: PassColors(),
            frontFields: PassFields(), backFields: [], images: images(top, "top"),
            localizedImages: Dictionary(
                uniqueKeysWithValues: localized.map { (PassLocale($0.key), images($0.value, $0.key)) }))
    }

    private func picked(_ pass: Pass, _ locale: String = "en", density: Double = 1) -> String? {
        pass.pickImage(kind: .logo, locale: PassLocale(locale), density: density)
            .flatMap { String(bytes: $0.bytes.bytes, encoding: .utf8) }
    }

    @Test(arguments: [
        (0.5, "logo"), (1.0, "logo"), (1.5, "logoRetina"), (2.0, "logoRetina"), (2.625, "logoSuperRetina"),
        (4.0, "logoSuperRetina"), (Double.nan, "logo"), (Double.infinity, "logoSuperRetina"), (-1.0, "logo"),
    ])
    func theSmallestScaleAtOrAboveTheDensity(density: Double, role: String) {
        let all = pass(top: [.logo, .logoRetina, .logoSuperRetina, .icon])
        #expect(picked(all, density: density) == "top \(role)")
    }

    @Test func elseTheLargestBelowIt() {
        #expect(picked(pass(top: [.logo, .logoRetina]), density: 3) == "top logoRetina")
    }

    @Test func aTopLevelImageOfTheKindComesFirst() {
        let both = pass(top: [.logo], localized: ["en": [.logoSuperRetina]])
        #expect(picked(both, density: 3) == "top logo")
    }

    @Test func theLocaleChainRunsOverTheLocalesThatHaveTheKind() {
        let localized = pass(
            top: [.icon], localized: ["de-AT": [.icon], "de": [.logo], "en": [.logo], "fr": [.logo]])
        #expect(picked(localized, "fr") == "fr logo")
        #expect(picked(localized, "de-AT") == "de logo")
        #expect(picked(localized, "de_CH") == "de logo")
        #expect(picked(localized, "it") == "en logo")
        #expect(picked(pass(localized: ["sv": [.logo], "nb": [.logo]]), "it") == "nb logo")
        #expect(picked(pass(localized: ["sv": [.icon]]), "sv") == nil)
        #expect(picked(pass(), "en") == nil)
    }

    @Test func everyRoleStatesItsKindAndScale() {
        for kind in ImageKind.allCases {
            #expect(ImageRole.allCases.filter { $0.kind == kind }.map(\.scale).sorted() == [1, 2, 3])
        }
    }
}
