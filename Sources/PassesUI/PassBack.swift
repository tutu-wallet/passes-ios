import PassesCore
import SwiftUI

/// Renders the back of a pass: the list of `Pass.backFields`, with detected
/// URLs, phone numbers, and email addresses rendered as tappable affordances.
/// Tapping fires the matching callback with the parsed `SecurityIntent`;
/// PassesUI never invokes the host's outbound action directly.
///
/// Values print as `formatFieldValue` gives them for `locale`, the environment's `timeZone` and
/// `nowEpochMillis`; a value its style formatted is not scanned for links.
///
/// The three callbacks are not defaulted - see ADR 0003 D5. A host that forgets
/// to wire one is a compile error, not a runtime swallow.
///
/// Mirror of Android's `is.walt.passes.ui.PassBack`.
public struct PassBack: View {
    let pass: Pass
    let onUrlIntent: (B3UrlIntent) -> Void
    let onPhoneIntent: (PhoneIntent) -> Void
    let onEmailIntent: (EmailIntent) -> Void
    let telemetry: any UiTelemetryGuard
    let locale: PassLocale
    let nowEpochMillis: Int64

    @Environment(\.timeZone) private var timeZone

    public init(
        pass: Pass,
        onUrlIntent: @escaping (B3UrlIntent) -> Void,
        onPhoneIntent: @escaping (PhoneIntent) -> Void,
        onEmailIntent: @escaping (EmailIntent) -> Void,
        telemetry: any UiTelemetryGuard,
        locale: PassLocale = PassLocale("en"),
        nowEpochMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.pass = pass
        self.onUrlIntent = onUrlIntent
        self.onPhoneIntent = onPhoneIntent
        self.onEmailIntent = onEmailIntent
        self.telemetry = telemetry
        self.locale = locale
        self.nowEpochMillis = nowEpochMillis
    }

    public var body: some View {
        let strings = pass.resolveLocalizedStrings(preferred: locale)
        let context = FieldValueContext(locale: locale, timeZone: timeZone, nowEpochMillis: nowEpochMillis)
        LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(Array(pass.backFields.enumerated()), id: \.offset) { _, field in
                BackFieldRow(
                    field: field,
                    strings: strings,
                    context: context,
                    source: SourceField(of: field, organizationName: pass.organizationName, in: strings),
                    onUrlIntent: onUrlIntent,
                    onPhoneIntent: onPhoneIntent,
                    onEmailIntent: onEmailIntent
                )
                // Marks stacked on a letter stay within the row's own reach.
                .clipShape(SlotReach())
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .onAppear {
            telemetry.onPassBackOpened(type: pass.type)
        }
    }
}

private struct BackFieldRow: View {
    let field: PassField
    let strings: LocalizedStrings
    let context: FieldValueContext
    let source: SourceField
    let onUrlIntent: (B3UrlIntent) -> Void
    let onPhoneIntent: (PhoneIntent) -> Void
    let onEmailIntent: (EmailIntent) -> Void

    var body: some View {
        let displayLabel = strings.lookupOrSelf(field.label)
        // Not memoized as Android's `remember` does: the scan is linear and its regexes cached.
        let scanned = FieldLinkScanner.scanFieldValue(field, strings: strings, context: context, source: source)
        let displayValue = scanned.text
        let spans = scanned.links
        VStack(alignment: .leading, spacing: 4) {
            if let lbl = displayLabel, !lbl.isEmpty {
                Text(lbl)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if spans.isEmpty {
                Text(displayValue)
                    .font(.body)
            } else {
                BackFieldClickableText(
                    text: displayValue,
                    spans: spans,
                    onUrlIntent: onUrlIntent,
                    onPhoneIntent: onPhoneIntent,
                    onEmailIntent: onEmailIntent
                )
            }
        }
    }
}

extension SourceField {
    /// What a security sheet says of `field`, its label and the organisation both read as names.
    init(of field: PassField, organizationName: String, in strings: LocalizedStrings) {
        self.init(
            fieldKey: field.key, fieldLabel: strings.lookupName(field.label),
            organizationName: strings.lookupName(organizationName))
    }
}

/// SwiftUI does not ship a direct equivalent of Compose's `ClickableText` (per-
/// offset click handler with annotated spans). Render the text via
/// `AttributedString`, wrapping link substrings in `.link` attributes whose
/// scheme encodes the intent index; `Environment.openURL` is intercepted so
/// taps surface as the matching `SecurityIntent` callback rather than opening
/// an external app. See `docs/adr/passes-ui-3.md`.
private struct BackFieldClickableText: View {
    let text: String
    let spans: [LinkSpan]
    let onUrlIntent: (B3UrlIntent) -> Void
    let onPhoneIntent: (PhoneIntent) -> Void
    let onEmailIntent: (EmailIntent) -> Void

    var body: some View {
        Text(attributed)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    guard url.scheme == "x-walt-passes-ui",
                        let idx = Int(url.host ?? ""),
                        idx >= 0, idx < spans.count
                    else {
                        return .systemAction
                    }
                    switch spans[idx].intent {
                    case .url(let i): onUrlIntent(i)
                    case .phone(let i): onPhoneIntent(i)
                    case .email(let i): onEmailIntent(i)
                    }
                    return .handled
                })
    }

    private var attributed: AttributedString { backFieldAttributedValue(text, spans: spans) }
}

/// Marks each span at its own offsets. Searching for the span's text instead would put a
/// repeated link (a URL that prefixes another, a phone inside a URL) on the first copy.
func backFieldAttributedValue(_ text: String, spans: [LinkSpan]) -> AttributedString {
    var result = AttributedString(text)
    for (i, span) in spans.enumerated() {
        let nsRange = NSRange(location: span.start, length: span.endExclusive - span.start)
        guard let attrRange = Range(nsRange, in: result) else { continue }
        if let linkURL = URL(string: "x-walt-passes-ui://\(i)") {
            result[attrRange].link = linkURL
        }
        result[attrRange].underlineStyle = .single
        result[attrRange].font = .body.weight(.medium)
    }
    return result
}
