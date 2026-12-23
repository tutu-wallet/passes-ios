import Foundation

/// The single choke point that turns a raw `ScannableCardCreateInput` into a trusted
/// `ScannableCard`. Existence of a `ScannableCard` value asserts that this validator approved
/// it (the artifact's initializer is `internal` so no other path can mint one).
///
/// The `id` and `createdAt` parameters are caller-provided because PassesCore does not mint
/// IDs (see `ScannableCardId`'s doc — storage assigns them) and the clock is injected so
/// tests are deterministic. The validator only judges field content; it does not allocate
/// identity or time.
///
/// Fail-fast: returns the first violation found. Label trimmed first (a whitespace-only
/// label is empty for users), then payload (trim, empty, bidi/control, length, charset,
/// structural). Both trimmed values land on the resulting `ScannableCard`. Lengths are
/// UTF-16 code units, as on Android.
public enum ScannableCardInputValidator {
    /// Display-friendly cap. Long enough for any realistic card name, short enough to render.
    public static let maxLabelLength: Int = 64

    public static func validate(
        input: ScannableCardCreateInput,
        id: ScannableCardId,
        createdAt: PassInstant
    ) -> ScannableCardCreateResult {
        validate(
            input: input, id: id, createdAt: createdAt,
            decodeOnly: ScannableFormatConstraints.decodeOnly)
    }

    /// `validate` for a card already in storage, with lengths counted in `Character`s as they were
    /// when it was saved, so that no stored card stops loading.
    package static func revalidateStored(
        input: ScannableCardCreateInput,
        id: ScannableCardId,
        createdAt: PassInstant
    ) -> ScannableCardCreateResult {
        validate(
            input: input, id: id, createdAt: createdAt,
            decodeOnly: ScannableFormatConstraints.decodeOnly, labelLength: \.count, payloadLength: \.count)
    }

    /// `validate` for an edit of `stored`: a field left as it was keeps the count it was saved
    /// under, and a changed one meets the caps.
    package static func validate(
        edit input: ScannableCardCreateInput,
        of stored: ScannableCard,
        id: ScannableCardId,
        createdAt: PassInstant
    ) -> ScannableCardCreateResult {
        func length(since old: String) -> (String) -> Int {
            { $0.utf8.elementsEqual(old.utf8) ? $0.count : $0.utf16.count }
        }
        return validate(
            input: input, id: id, createdAt: createdAt,
            decodeOnly: ScannableFormatConstraints.decodeOnly,
            labelLength: length(since: stored.label), payloadLength: length(since: stored.payload))
    }

    /// Test seam: `decodeOnly` is injectable so the refusal mechanism stays testable
    /// while the production set is empty (Android's "the decode-refusal test must not go
    /// vacuous when the filtered set empties" rule).
    static func validate(
        input: ScannableCardCreateInput,
        id: ScannableCardId,
        createdAt: PassInstant,
        decodeOnly: Set<ScannableFormat>,
        labelLength: (String) -> Int = \.utf16.count,
        payloadLength: (String) -> Int = \.utf16.count
    ) -> ScannableCardCreateResult {
        // Decode-only formats are refused before the field checks: the format is unusable
        // regardless of what was typed (wpass-pl7.1 lesson). Storage rehydrates rows
        // through this validator too, so decode-only deliberately gates reads as well —
        // a row demoted to decode-only drops from the list rather than rendering blank.
        if decodeOnly.contains(input.format) {
            return .unsupportedFormat(format: input.format)
        }
        let trimmedLabel = input.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rejection = validateLabel(trimmedLabel, labelLength) {
            return .invalidLabel(reason: rejection)
        }

        let trimmedPayload = input.payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rejection = validatePayload(trimmedPayload, format: input.format, payloadLength) {
            return .invalidPayload(reason: rejection)
        }

        return .success(
            card: ScannableCard(
                id: id,
                payload: trimmedPayload,
                format: input.format,
                label: trimmedLabel,
                createdAt: createdAt
            )
        )
    }

    private static func validateLabel(
        _ label: String, _ length: (String) -> Int
    ) -> LabelRejection? {
        if label.isEmpty { return .empty }
        // Bidi/control check before length so a 200-char string of bidi marks reports the
        // hazardous content, not just its size.
        for scalar in label.unicodeScalars {
            if isFormatChar(scalar) { return .containsBidiChar }
            if isControlChar(scalar) { return .containsControlChar }
        }
        if length(label) > maxLabelLength {
            return .tooLong(actual: length(label), max: maxLabelLength)
        }
        return nil
    }

    private static func validatePayload(
        _ payload: String,
        format: ScannableFormat,
        _ length: (String) -> Int
    ) -> PayloadRejection? {
        if payload.isEmpty { return .empty }
        // Bidi/control check before length/charset so the error tells the user "your input
        // contains a hidden character," not "U+0000 is not in the EAN-13 charset."
        for scalar in payload.unicodeScalars {
            if isFormatChar(scalar) { return .containsBidiChar }
            if isControlChar(scalar) { return .containsControlChar }
        }
        // Fixed-length symbologies (EAN-13, UPC-A): exact-length check surfaces wrongLength
        // for both too-short AND too-long inputs, so the consumer never has to choose between
        // tooLong and wrongLength for the same logical mistake. Variable-length symbologies
        // use the soft cap and emit tooLong.
        if let required = ScannableFormatConstraints.requiredLength(format) {
            if length(payload) != required {
                return .wrongLength(actual: length(payload), required: required, format: format)
            }
        } else {
            let max = ScannableFormatConstraints.maxPayloadLength(format)
            if length(payload) > max {
                return .tooLong(actual: length(payload), max: max)
            }
        }
        for char in payload where !ScannableFormatConstraints.isAllowedChar(format: format, char: char) {
            return .wrongCharset(format: format, offendingChar: char)
        }
        return ScannableFormatConstraints.validateStructural(format: format, payload: payload)
    }

    /// Unicode general category Cf (Format). Mirrors Kotlin's `CharCategory.FORMAT`. Catches
    /// bidi controls (U+202A..U+202E etc.) without enumerating individual codepoints.
    private static func isFormatChar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .format
    }

    /// Unicode general category Cc (Control). Mirrors Kotlin's `Char.isISOControl()`, which is
    /// defined as the Cc category (U+0000..U+001F and U+007F..U+009F).
    private static func isControlChar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control
    }
}
