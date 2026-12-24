import PassesCore
import Testing

@testable import PassesUI

/// A translated name past the name limit, or with a line break, gives way to the pass's own text.
@Suite("Translated names")
struct PassNameLookupTests {
    private static let limit = ParserConfig.defaultMaxNameChars

    private func strings(_ entry: String) -> LocalizedStrings {
        LocalizedStrings(entries: ["org": entry, "label": entry])
    }

    @Test func aTranslationAtTheLimitIsUsedAndOneOverIsNot() {
        let atLimit = String(repeating: "n", count: Self.limit)
        #expect(strings(atLimit).lookupName("org") == atLimit)
        #expect(strings(atLimit + "n").lookupName("org") == "org")
        #expect(strings(atLimit + "n").lookupOrSelf("org") == atLimit + "n")
    }

    @Test(arguments: ["\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"])
    func aTranslationWithALineBreakIsNotUsed(lineBreak: String) {
        #expect(strings("a\(lineBreak)b").lookupName("org") == "org")
    }

    @Test func identityAndSheetsUseThePassesOwnTextInstead() {
        let long = strings(String(repeating: "n", count: Self.limit + 1))
        let identity = resolvePassDisplayIdentity(organizationName: "org", userLabel: nil, localizedStrings: long)
        #expect(identity == resolvePassDisplayIdentity(organizationName: "org", userLabel: nil))
        let field = PassField(key: "k", label: "label", value: "v")
        let source = SourceField(of: field, organizationName: "org", in: long)
        #expect(source == SourceField(fieldKey: "k", fieldLabel: "label", organizationName: "org"))
        let short = SourceField(of: field, organizationName: "org", in: strings("Name"))
        #expect(short == SourceField(fieldKey: "k", fieldLabel: "Name", organizationName: "Name"))
        #expect(long.lookupOrSelf(field.label)?.utf16.count == Self.limit + 1)
    }
}
