# passes-ui-10: The pass face

`PassFront` draws the face passes-android draws. Android's [ADR 0003](https://github.com/tutu-wallet/passes-android/blob/bb87e19/docs/adr/0003-passes-ui-theming.md), the amendment "`PassFront` draws the issuer's face" with its parts and residual risks, and sections 5 and 6 of its [`TRUST_CLAIMS.md`](https://github.com/tutu-wallet/passes-android/blob/bb87e19/passes-ui/TRUST_CLAIMS.md), are canonical. This record holds what differs.

## What a host passes

- `imageCache` on `PassFront`, `nil` by default. It holds what the face's decodes produced or refused.
- The time zone dates print in is the environment's `timeZone`, on `PassFront`, `PassBack` and `ExpiredOverlay`, so a host sets it with `.environment(\.timeZone, zone)`. The clock is `nowEpochMillis` on `PassFront` and `PassBack`.
- `passesTheme(_:displayFace:)` takes a `DisplayFace`: the PostScript name of a registered font, its letter spacing in ems and a predicate over scalars.
- `ExpiredBadgeStyle` requires `washGround` and `washInk`, opaque and at least 4.5 to 1, and traps on a pair that is not. With no theme the wash is a fixed light grey and near-black.

## Where iOS differs

- **Text is cut.** A label or value is cut to 128 UTF-16 units, a header's and `logoText` to 64. Every issuer text but a code's `altText` also has a line limit: one for a header's and two at the accessibility sizes, two for `logoText` and labels, six for a field's value and twelve at the accessibility sizes. `altText`, at most 256 units, wraps inside the code's panel as on Android, since it is what a user reads out or types when a code will not scan. Android cuts header text alone. VoiceOver reads the whole label and value.
- **One allowance for the face's text.** The labels, values and `logoText` drawn hold at most 2,048 units together, spent in reading order: later fields are cut short, then left out, and a kernel ellipsis under the last row says that some were. A host that wants all of them lists `pass.frontFields`. The signed name, the badge, the expired label and the code are outside it.
- **The back stands in a vertical scroll.** `PassBack` makes its rows as they are scrolled to, holds marks to their row and is clipped to its bounds. Its height is an estimate until it has been scrolled through, so a host does not measure it or size a sheet by it.
- **A code's `altText`** is drawn in black alone, so that no colour glyph stands on the panel.
- **The badge** takes a thin outline in its text colour where its ground is under 1.5 to 1 from the face's, or lies on a background image.
- **Columns follow the type size.** Secondary and auxiliary fields stand four to a row, two from `xxLarge` and one at the accessibility sizes. At those sizes the signed name and the badge stand over the whole header, where Android draws the header first, so that no header moves either; each header field has a row of its own; a route's two ends stack, a thumbnail goes under its value and the signed name may wrap.
- **A route's two ends** keep one size. While both fit beside the line, each takes its own width; only then, or when they wrap, is each held to half. Their labels have a row of their own.
- **Display sizes** are the system's large title, title and second title, with 44 points ahead of them on a route of two ends. The lone primary of a boarding pass starts at large title.
- **The route's pictogram** is a system symbol.
- **A washed strip's field is white.** Where the first primary field stands on a decoded strip, its text and label are white and no pixel of the slot is lighter than `#767676`, on which white reads at 4.5 to 1: a lighter pixel is held to that grey, a darker one is left as it is, and a transparent one shows the wash's ground, held the same way. A light strip therefore loses its detail, and a colour glyph over the strip comes out light where it is dark. With no picture, and for what of a long value runs on under the slot, the text stays in the wash's ink; a field that draws no text leaves the strip as it was. What is given up: where an issuer's strip is a dark grey and its text white, the slot looks as on a current pass, and the expired or voided label and every other text carry the state. Android draws the whole field in the wash ink on the strip's own greys.
- **A washed face's colour glyphs** are drawn through the ink by masking it with the glyph's darkness, as Android's filter does.
- **Shape.** The face is clipped to its rounded rectangle and takes taps only there.
- **A smaller height from the host** cuts the face below, as on Android: the face is laid out at its own height, so a height offer cuts no line out of a value. A view under the face that takes all the height it is offered, a scroll view or a colour in the same column, counts as such a bound.
- **The expired date** is Foundation's medium date; it is left out before 1970, past 9999 and over 32 units.

## As on Android

The header keeps the room of two title lines at the smaller sizes, so that no `logoText` moves the badge. A pass that states no background colour is drawn on the system's opaque surface, so that nothing of the host shows through it.

## No tallest height

Android bounds the height of a face and a back because Compose refuses to lay out past a limit and throws. SwiftUI has no such limit, so no bound is taken.
