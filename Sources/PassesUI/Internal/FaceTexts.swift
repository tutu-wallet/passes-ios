import PassesCore

/// What the face has left to draw of a pass's text, in UTF-16 units; the kernel's words are outside it.
struct TextAllowance {
    /// Far past the front of a real pass.
    static let face = 2048
    /// A text that would be cut shorter than this is left out.
    static let shortest = 16

    private(set) var left = face

    /// `text` within `cap` and what is left, or nil once too little is left, as it then is for all that follows.
    mutating func take(_ text: String, cap: Int) -> String? {
        let limit = min(cap, left)
        let units = text.utf16.count
        if units <= limit {
            left -= units
            return text
        }
        guard limit >= Self.shortest else {
            left = 0
            return nil
        }
        left -= limit
        return FrontText.cut(text, to: limit)
    }
}

/// The pass's text as the face draws it: the allowance is spent in reading order, so that later fields are cut
/// short and then left out.
struct FaceTexts {
    let logoText: (drawn: String, whole: String)?
    let header: [FaceField]
    let primary: [FaceField]
    let secondary: [FaceField]
    let auxiliary: [FaceField]
    /// Whether the allowance left a field out, which the face then marks.
    let leftOut: Bool

    init(pass: Pass, logoText: String?, strings: LocalizedStrings, values: FieldValueContext) {
        var allowance = TextAllowance()
        self.logoText = logoText.flatMap { whole in
            allowance.take(whole, cap: FrontText.headerUnits).map { ($0, whole) }
        }
        var missed = false
        let take = { (fields: ArraySlice<PassField>, units: Int) -> [FaceField] in
            fields.compactMap {
                let drawn = FaceField($0, strings: strings, context: values, units: units, allowance: &allowance)
                missed = missed || drawn == nil
                return drawn
            }
        }
        let front = pass.frontFields
        header = take(front.header.prefix(FrontText.headerFields), FrontText.headerUnits)
        // A boarding pass draws its route's two ends alone.
        let drawn = pass.type == .boardingPass ? 2 : front.primary.count
        primary = take(front.primary.prefix(drawn), FrontText.valueUnits)
        secondary = take(front.secondary[...], FrontText.valueUnits)
        auxiliary = take(front.auxiliary[...], FrontText.valueUnits)
        leftOut = missed
    }
}
