import Testing

@testable import PassesUI

@Suite("SecuritySheets hero extraction")
struct SecurityHeroTests {

    @Test func phoneHeroCollapsesAdjacentSpaces() {
        #expect(phoneHero("  +44  20  7946  0958  ") == "+44 20 7946 0958")
    }

    @Test func emailHostHeroExtractsHostPortion() {
        #expect(emailHostHero("support@phisher.example") == "phisher.example")
    }

    @Test func emailHostHeroIsAbsentForIllFormed() {
        #expect(emailHostHero("not-an-email") == nil)
    }

    @Test func emailHostHeroSplitsAtTheFirstAtSign() {
        let hero = emailHostHero("a@\u{0301}b.example@c.example") ?? ""
        #expect(Array(hero.unicodeScalars) == Array("\u{0301}b.example@c.example".unicodeScalars))
    }

    @Test func emailHostHeroHandlesTrailingAt() {
        // "@" at end has no host portion; there is none to show.
        #expect(emailHostHero("trailing@") == nil)
    }
}
