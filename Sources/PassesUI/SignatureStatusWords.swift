import PassesCore

/// The kernel's words for `status`, drawn whole by a host that shows no `PassFront` badge.
/// `locale` is the user's, never one a pass supplies; only English exists so far.
public func signatureStatusWords(_ status: SignatureStatus, locale: PassLocale) -> String {
    signatureWords(for: locale).of(status)
}

/// One language's words for a pass's signature status, a string per `SignatureStatus`.
struct SignatureWords: Equatable {
    let appleVerified: String
    let selfSigned: String
    let certChainIncomplete: String
    let unsigned: String

    func of(_ status: SignatureStatus) -> String {
        switch status {
        case .appleVerified: return appleVerified
        case .selfSigned: return selfSigned
        case .certChainIncomplete: return certChainIncomplete
        case .unsigned: return unsigned
        }
    }
}

/// Every locale's fallback.
let englishSignatureWords = SignatureWords(
    appleVerified: "Verified, Apple-issued certificate",
    selfSigned: "Unverified, self-signed",
    certChainIncomplete: "Unverified, certificate not confirmed",
    unsigned: "Unverified, no signature"
)

// Compiled in, not a string resource, so no host resource can replace a word.
let signatureWordsByLanguage: [String: SignatureWords] = ["en": englishSignatureWords]

/// The words for the language of `locale`, compared exactly, else English.
func signatureWords(
    for locale: PassLocale,
    in table: [String: SignatureWords] = signatureWordsByLanguage
) -> SignatureWords {
    table[locale.language] ?? englishSignatureWords
}

extension PassLocale {
    /// The tag up to its first `-` or `_`, as written.
    var language: String {
        String(String.UnicodeScalarView(tag.unicodeScalars.prefix { $0 != "-" && $0 != "_" }))
    }
}
