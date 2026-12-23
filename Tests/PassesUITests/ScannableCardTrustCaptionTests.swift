import Testing

@testable import PassesUI

@Suite("ScannableCardTrustCaption")
struct ScannableCardTrustCaptionTests {

    @Test func captionTextIsLiteralCreatedByYou() {
        // The wording is the load-bearing part of SCANNABLE_CARD_THREAT_MODEL.md
        // C2; a contributor changing this string is making a security-policy edit
        // and this assertion forces the conversation.
        #expect(ScannableCardTrustCaption.captionText == "Created by you")
    }
}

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
