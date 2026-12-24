import PassesCore
import PassesUICore
import SwiftUI

/// How much of each of a pass's texts the face draws.
enum FrontText {
    static let valueUnits = 128
    /// A header's label and value, and the `logoText`, each a line or two of a narrow slot.
    static let headerUnits = 64
    static let altTextUnits = 256
    static let fieldsPerRow = 4
    static let headerFields = 3

    /// `text` cut to `limit`; direction isolates left open by the cut are closed inside their own isolate.
    static func cut(_ text: String, to limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        let kept = TextBounds.shortened(text, to: limit).dropLast()
        var open = 0
        for scalar in kept.unicodeScalars {
            if (0x2066...0x2068).contains(scalar.value) { open += 1 }
            if scalar.value == 0x2069, open > 0 { open -= 1 }
        }
        return isolated(kept + String(repeating: "\u{2069}", count: open)) + TextBounds.ellipsis
    }
}

extension Array {
    /// The fields in the rows they are laid out side by side in.
    func rows(of count: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: self.count, by: count).map { self[$0..<Swift.min($0 + count, self.count)] }
    }
}

/// One field as the face has it: the text drawn, cut, and the whole text VoiceOver reads.
struct FaceField: Equatable {
    let label: String?
    let value: String
    let spokenLabel: String?
    let spokenValue: String
    var alignment: PassesCore.TextAlignment

    init(_ field: PassField, strings: LocalizedStrings, context: FieldValueContext, units: Int) {
        let (name, text) = Self.whole(field, strings, context)
        self.init(
            drawn: (name.map { FrontText.cut($0, to: units) }, FrontText.cut(text, to: units)), spoken: (name, text),
            alignment: field.textAlignment)
    }

    /// The field within what `allowance` has left, its label first; nil where that leaves it out.
    init?(
        _ field: PassField, strings: LocalizedStrings, context: FieldValueContext, units: Int,
        allowance: inout TextAllowance
    ) {
        let (name, text) = Self.whole(field, strings, context)
        var label: String?
        if let name {
            guard let taken = allowance.take(name, cap: units) else { return nil }
            label = taken
        }
        guard let value = allowance.take(text, cap: units) else { return nil }
        self.init(drawn: (label, value), spoken: (name, text), alignment: field.textAlignment)
    }

    private init(
        drawn: (label: String?, value: String), spoken: (label: String?, value: String),
        alignment: PassesCore.TextAlignment
    ) {
        (label, value) = drawn
        (spokenLabel, spokenValue) = spoken
        self.alignment = alignment
    }

    private static func whole(
        _ field: PassField, _ strings: LocalizedStrings, _ context: FieldValueContext
    ) -> (label: String?, value: String) {
        let name = strings.lookupOrSelf(field.label).flatMap { $0.isBlank ? nil : $0 }
        return (name, formatFieldValue(field, strings: strings, context: context))
    }

    /// What VoiceOver reads for the field: its label, then its value.
    var speech: (label: String, value: String) {
        spokenLabel.map { ($0, spokenValue) } ?? (spokenValue, "")
    }
}

extension String {
    /// Nothing but white space, as a label or `altText` that says nothing.
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

/// A rectangle past its view's bounds: room for a tall letter, and less than the gap to the next slot, so that
/// marks stacked on a letter never reach it.
struct SlotReach: Shape {
    var above: CGFloat = 8
    var below: CGFloat = 8
    var beside: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        Path(
            CGRect(
                x: rect.minX - beside, y: rect.minY - above, width: rect.width + 2 * beside,
                height: rect.height + above + below))
    }
}

/// Issuer text on the face: inside bidi isolates, so it cannot reorder what is drawn beside it, and cut a
/// little past its own bounds.
struct IssuerText: View {
    let text: String
    let font: Font
    let colors: FaceColors
    let color: Color
    var lines: Int?
    var alignment: SwiftUI.TextAlignment = .leading
    var tracking: CGFloat = 0
    /// What VoiceOver reads, where `text` is cut.
    var spoken: String?

    var body: some View {
        Group {
            if let ink = colors.washInk, mayDrawInColour(text) {
                InOneInk(ink: ink, spoken: spoken ?? text) { plain.foregroundStyle(Color.black) }
            } else {
                plain.foregroundStyle(color)
            }
        }
        .clipShape(SlotReach())
    }

    private var plain: some View {
        Text(verbatim: isolated(text))
            .font(font)
            .tracking(tracking)
            .lineLimit(lines)
            .truncationMode(.tail)
            .multilineTextAlignment(alignment)
            // Its own height whatever is offered, so that only its line limit cuts it.
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: spoken ?? text))
    }
}

/// Every colour the face paints its ground and issuer text with; the code panel and the badge take none.
struct FaceColors: Equatable {
    let ground: Color
    let ink: Color
    let label: Color
    /// Set where the colours are the host's wash, which also takes the colour from images and emoji.
    var washInk: ArgbColor?

    var washed: Bool { washInk != nil }
}
