import PassesUICore
import SwiftUI

/// A code on a literally white panel with `text` under it, drawn in a slot of `codeSize`.
/// No host paint (foreground style, tint, selection) and no pass colour reaches it.
struct CodePanel<Code: View>: View {
    let codeSize: (CGFloat, CGFloat)
    let text: String?
    let codeDescription: String
    let code: Code

    init(
        codeSize: (CGFloat, CGFloat),
        text: String?,
        codeDescription: String,
        @ViewBuilder code: () -> Code
    ) {
        self.codeSize = codeSize
        self.text = text
        self.codeDescription = codeDescription
        self.code = code()
    }

    var body: some View {
        let speech = CodePanelStyle.speech(codeDescription: codeDescription, text: text)
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(codeSize.0 / codeSize.1, contentMode: .fit)
                .frame(idealWidth: codeSize.0, maxWidth: codeSize.0)
                .overlay { code }
                .padding(.horizontal, CodePanelStyle.codeInset)
                // The code takes its size before the readback does.
                .layoutPriority(1)
            if let text {
                readback(text)
                    .padding(.top, CodePanelStyle.codeInset)
            }
        }
        .padding(.top, CodePanelStyle.codeInset)
        .padding(.bottom, text == nil ? CodePanelStyle.codeInset : CodePanelStyle.textFoot)
        .frame(maxWidth: .infinity)
        .background(CodePanelStyle.surface)
        // Also cuts the readback at the panel's edge, so marks stacked on it draw on nothing around it.
        .clipShape(RoundedRectangle(cornerRadius: CodePanelStyle.radius))
        .accessibilityIgnoresInvertColors(true)
        // One item: what the code is, then the payload when it shows.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: speech.label))
        .accessibilityValue(Text(verbatim: speech.value ?? ""))
    }

    /// Pins the paint, marking, case and line limit a host can set; its type size still reaches the text.
    private func readback(_ text: String) -> some View {
        CutBelow {
            Text(verbatim: isolated(text))
                .font(CodePanelStyle.readbackFont)
                .fontDesign(.monospaced)
                .fontWeight(.regular)
                .italic(false)
                .bold(false)
                .underline(false)
                .strikethrough(false)
                .kerning(0)
                .tracking(0)
                .baselineOffset(0)
                .foregroundStyle(CodePanelStyle.ink)
                .textCase(nil)
                .lineSpacing(0)
                .lineLimit(nil)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // Under a host's text selection a highlight would paint its tint on the panel.
                .textSelection(.disabled)
                .padding(.horizontal, CodePanelStyle.textInset)
        }
        // The cut sits below the code's quiet zone, so a mark rising from the text never enters it.
        .clipped()
    }
}

/// Lays its one child out at its natural height and gives it no more room than it is offered,
/// so a height squeeze cuts the child instead of its siblings.
private struct CutBelow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? natural.width,
            height: min(natural.height, max(0, proposal.height ?? natural.height)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
            proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// The panel's fixed paint and metrics, outside the generic view so tests can read them.
enum CodePanelStyle {
    /// What VoiceOver reads: the label says what the code is, the value is the payload when it shows.
    static func speech(codeDescription: String, text: String?) -> (label: String, value: String?) {
        (codeDescription, text.map(isolated))
    }

    /// Literally white, never a theme token or a tint.
    @MainActor static let surface = ScannableCardScreen.scanCodePanel
    /// Fixed black, never a theme token or a pass colour.
    static let ink = Color.black

    static let radius: CGFloat = 12
    /// Quiet zone on every side of the code: CoreImage bakes little margin into the raster.
    @MainActor static let codeInset = ScannableCardScreen.codeQuietZone
    static let textFoot: CGFloat = 12
    static let textInset: CGFloat = 12
    static let readbackFont = Font.system(.callout, design: .monospaced)
}
