import PassesCore
import PassesUICore

/// What a code does: the kernel's `sentence`, then what it `quoted` from the payload, isolated and
/// hidden characters written out. A class, so printing it shows nothing of the payload.
public final class CodeActionWords: Sendable {
    public let sentence: String
    public let quoted: String?

    init(sentence: String, quoted: String?) {
        self.sentence = sentence
        self.quoted = quoted
    }
}

/// What a photo confirm draws whole beside the choice to keep a code (`SECURITY.md`, "What a host
/// must do"). A code that needs no confirmation is named by its format.
///
/// `payload` is as the decoder read it, `locale` the user's and never one a pass supplies; only
/// English exists so far. The host draws `sentence`, then `quoted` in a box that clips it.
public func codeActionWords(
    _ payload: String, format: ScannableFormat, locale: PassLocale
) -> CodeActionWords {
    let words = codeWords(for: locale)
    let kind = QrPayloadClassifier.classify(payload)
    guard kind.requiresCreateConfirmation(format: format) else {
        return CodeActionWords(sentence: words.name(of: format), quoted: nil)
    }
    return CodeActionWords(
        sentence: words.action(of: kind),
        quoted: quotedPart(of: kind, payload: payload).map(isolated))
}
