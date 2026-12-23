/// Classification of a QR code's payload string by its URI scheme (or absence thereof).
///
/// What a scanner phone would interpret a payload as, so a payload it would act on can be put to
/// the user before it is saved (`SECURITY.md`, "What a host must do"). The classification is
/// advisory: nothing is blocked here. `ScannableCardInputValidator` rejects structural hazards,
/// but a code read from a picture may never meet it, so an arm may carry such characters.
///
/// Trust posture per arm:
///
///  - `plainText`: no URI scheme found. Not a promise that nothing happens on scan: a scanner may
///    still act on a `www.` address or a payment code.
///  - `url`: a browser will offer to open it. Phishing and drive-by download risk.
///  - `phone` / `sms`: dialer or messaging app opens, pre-filled. Premium-rate fraud risk.
///  - `mailto`: mail app opens with the recipient pre-filled.
///  - `geo`: maps app opens at coordinates.
///  - `wifi`: the phone offers to join a network. The password is never carried.
///  - `bitcoin` / `ethereum`: a wallet app may prefill a payment. Address substitution risk.
///  - `magnet`: a torrent client may add it.
///  - `market`: the Play Store opens a listing.
///  - `intent`: an arbitrary Android intent URI, shown whole and not dissected.
///  - `unknownScheme`: a well-formed scheme that is not in the recognized roster.
public enum QrPayloadKind: Sendable, Equatable {
    /// No URI scheme detected.
    case plainText

    /// `http` or `https`. `host` is nil where Android's `java.net.URI` finds none before the path,
    /// as for a name past ASCII or one beside a backslash. `raw` is the payload as it was, with no
    /// normalization, IDN or Punycode conversion.
    case url(scheme: String, host: String?, raw: String)

    /// `tel:` payload. `number` is all that follows the scheme, a `?` included: a dialer keeps
    /// the digits after it.
    case phone(number: String)

    /// `sms:` payload. `number` is the raw substring after the scheme, stripped of any `?` query tail.
    case sms(number: String)

    /// `mailto:` payload. `address` is the raw substring after the scheme, stripped of any `?` query tail.
    case mailto(address: String)

    /// `geo:` payload. `coords` is the raw substring after the scheme.
    case geo(coords: String)

    /// `WIFI:`. `ssid` is nil where the payload has no `S:` field, or more than one place a
    /// scanner may read as it. The password is never modelled: a kind reaches UI state,
    /// screenshots and the accessibility tree.
    case wifi(ssid: String?)

    /// `bitcoin:` payment URI. `address` is the bare address, with any `?amount=...` tail stripped.
    case bitcoin(address: String)

    /// `ethereum:` payment URI. `address` is the bare address, with any `?value=...` tail stripped.
    case ethereum(address: String)

    /// `magnet:` torrent link. Raw payload not surfaced: the magnet xt hash is rarely user-meaningful.
    case magnet

    /// Android Play Store URI (`market:` or `market://`). `productId` is whatever follows
    /// the scheme (typically `details?id=com.example`).
    case market(productId: String)

    /// Android intent URI (`intent:`). Carries `raw`: these URIs are too dangerous to
    /// dissect in the preview surface. The user gets a generic "Android intent" warning
    /// and the verbatim string; pretending to parse a structured shape would invite
    /// mis-classification.
    case intent(raw: String)

    /// Some other RFC 3986 scheme. The user should see both `scheme` and `raw`.
    case unknownScheme(scheme: String, raw: String)
}
