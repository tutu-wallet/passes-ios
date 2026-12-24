# passes-ui-6: The host's list, the surfaces near it and the trust-presentation boundary

The kernel ships no list item, tile or lane for any class. This ADR says what a host's list must hold, what two surfaces near it may borrow from it, how an import surface and the surface after a save state a pass's status, and where the trust-presentation boundary sits. Colour rules are in `passes-ui-7`.

It is the iOS anchor for Android's [`SCANNABLE_CARD_THREAT_MODEL.md`](https://github.com/tutu-wallet/passes-android/blob/1b11120/docs/SCANNABLE_CARD_THREAT_MODEL.md) at `1b11120`, which is canonical: the sections "the consumer's list", "a tile off the list", "a pkpass's signature status in the host's Details section" and "the status words on an import surface and straight after a save". The reasons, the accepted residual risks and the tests a host owes are recorded there and apply in full. The conditions are restated here because the kernel cannot check any of them, so a host has to find them. Where iOS differs, this record says so. Dropping or weakening any condition or bound here amends this record too.

## Terms

- **List item:** one entry in a host's list, in whatever shape the host draws it.
- **Class label:** the host's own name for an item's class ("PDF", "QR CODE"), distinct from any name the user or the file supplies.
- **Pass tile:** the one bounded, clipped region of a pass's item that may show an image and a colour from the pass file.
- **Document tile:** the one bounded, clipped region of a document's item that may show its list thumbnail and a colour.
- **List thumbnail:** what `PassRepository.loadDocumentListThumbnail` returns for a document, a PNG inside 600 x 800.
- **Pass mark:** the host's mark for the class "pass", condition 3.

## The host's list

A list may interleave the classes or keep each in its own section. An archive, or any other in-app view whose items open their detail surfaces, is one of the host's lists and owes the same. A widget is not one. An in-app view that lists stored items and opens none owes conditions 1 to 4. The host builds its items itself, and a kernel list surface amends this record and `passes-ui-7`. All five conditions hold together:

1. **No signature or verified affordance on any item of any class.** Signature status stays off the list, in words and in marks.
2. **Every user-created and document item carries its class label.** It is visible without interaction and never truncated, displaced or covered by text from the user, a file or an issuer. The item's accessibility label names the class.
3. **Every pass item carries the pass mark, and no other item draws it anywhere.**
   - It is one glyph or word, the same on every pass item whatever the file or the user supplies.
   - It depicts the class, never approval: no tick, shield, seal or other sign of approval, and nothing that varies with signature status.
   - It is visible without interaction, at 3:1 contrast or better against the surface it sits on, in every appearance.
   - It is drawn in host colours on the host's surface, with host surface between it and the pass tile on every side, at a position that holds only host-drawn content on every item of every class. No supplied text displaces or covers it.
   - It may be hidden from VoiceOver. Either way, the item's accessibility label names its `PassType`, in words the host uses for no other class.
4. **No item draws artifact imagery, one image in a tile apart.** That image is a pass tile's, from the pass file, or a document tile's, the document's list thumbnail. No item draws a code from a payload or a pass's barcode, a page or a document's image from anything else, or an image the user picks to decorate it. `CompactCodeView` is for a small preview off the list, or a code form's own code (`SECURITY.md`). A pass item may have a pass tile, and an item of another class a tile of its own:
   - *What a tile shows.* One of the colours `passes-ui-7` allows, with at most a letter or a glyph on it. The letter may come from the item's title. A pass tile may show one image from the pass file on that colour, and a document tile the document's list thumbnail. All of it is decoration: no class, identity or state, expiry included, is carried by a tile alone.
   - *The pass tile's image.* It is taken from the pass file alone and is the same at every signature status. It is drawn by the kernel's `BoundedImage` and by nothing else: the host hands its bytes to no platform image codec and no image loader. `BoundedImage` reads PNG only, in Swift (`passes-ui-9`).
   - *The document tile's image.* It is what `PassRepository.loadDocumentListThumbnail` returns and nothing else, under the same conditions for every document, PDF, image and composite alike: never `loadDocumentThumbnail`, a page raster, the original bytes or a page rendered live, and no picture of the host's own, after an import or a restore. It is a PNG the kernel encoded from its own raster, inside 600 x 800, drawn by `BoundedImage` and by nothing else; one stored by an earlier build can keep its file's colour profile. Where it returns nil, as for an image stored before schema 11 whose raster is larger than that box, the tile shows its colour, as it does while loading and after a refusal. A composite's tile shows its photo, and no code from its payload.
   - *Its bounds.* The host passes `ImageRenderBounds` near twice the tile's size in pixels, for either kind of tile.
   - *The cache.* A host that keeps a `PassImageCache` clears it once a deleted entry's row and its removal sheet have both left the screen.
   - *Where.* Each tile has a size and position fixed by the host, the same on every item of its class. No pixel or colour from the pass file, or derived from it, reaches outside the pass tile, and both are the same at every signature status. No pixel of a document reaches outside its document tile. The tile's touch area stays inside it too.
   - *What stays outside.* The pass mark, the class label, the item's text and its controls sit on the host's surface in host colours.
5. **The detail surface states what the item is.** A user-created or document item opens a detail surface that carries the host's "Pass type" row, the only provenance signal there: no kernel card or document surface draws one. The row names the artifact class in the host's own words ("PDF", "Scanned"), never in words from the user or a file, and never as a kind of pass. It may sit in a collapsed Details section on that surface; host chrome may add to it, never replace it. For a document, D5.T in Android's [`0005-pdf-document-support.md`](https://github.com/tutu-wallet/passes-android/blob/1b11120/docs/adr/0005-pdf-document-support.md) is the source of the rule, of the accepted residual risk of a full-screen document and of the tests. A pass item opens a detail surface that states its signature status in words: on `PassFront`'s badge, or in the words of `signatureStatusWords` under the bounds in `SECURITY.md`.

**Why a pass mark.** A pass item shows the issuer's text and may wear the issuer's colour. Without a mark, a pass is told apart only by what it lacks, and issuer content can supply that. The mark is the one part of the item that nothing in the file can draw, move or remove.

**What stays possible.** A title can print a class word, verified wording or another organisation's name, a pass tile can wear that organisation's colour, and an unsigned pass looks on the list like the signed one it copies. The host draws no verified mark there for it to imitate, a signed and an unsigned pass render the same item, and only the detail surface tells them apart. A document that is a picture of a pass keeps its class label and has no pass mark. A pass tile's image can draw a tick, a seal, a code or another organisation's logo: the list does not tell an unsigned pass wearing one from the signed original. A document tile can depict the same things, a whole pass included, under its class label and no pass mark. A code depicted in either tile may be scanned from the list, without the detail surface being opened. A tile's picture is a reduced sample, so it need not match the document as opened.

### Where iOS is stricter than Android

Android's document tile shows the document's one stored thumbnail, which for an image stored by an earlier kernel is its whole raster, up to 2048 px a side. Here an image's stored thumbnail stays its display raster, the list thumbnail is a second picture, and a tile does not show a raster larger than the list box. Allowing it amends this record.

Android lets a pass tile's image take `ImageRenderBounds.Default` or tighter. Here a tile never takes `.default`: a view holds its decoded image for as long as it lives, outside any cache and after `clear()`, and at `.default` that is up to 14.7 MB a tile. Allowing it amends this record.

## A tile off the list

Two surfaces that are not lists may show an entry with its tile:

- a **removal sheet**, which asks whether to remove one stored entry of any class, opened from the list or from that entry's detail surface;
- a **bundle confirm**, whose rows name the passes of a `.pkpasses` bundle before any of them is saved.

Every entry on either meets conditions 1 to 4, class label and pass mark included, and the colour rules of `passes-ui-7`. The tile's size and position are the surface's own, the same for every entry of a class. Condition 5 is not asked, because nothing on an entry there opens it. On both, supplied text is bidi-isolated and clipped to its own lines, and neither covers nor displaces the question or its answers. The question carries no supplied text and is the same for every entry of a class.

- *Removal sheet.* It is a window of its own, no part of the surface under it. Where its tile draws from a `PassImageCache`, it counts as a row of the entry: the cache is cleared after it has gone too.
- *Bundle confirm.* Every pass it would save has a row, reached by scrolling at most. It shows no pass's face, so it is no import surface, and its rows state no status. A row's tile takes a colour as a pass tile does, and shows no image from the file, so none is decoded before the user answers. The host may say that the bundle holds passes that are unverified, or that would replace a stored pass of a better status. It never says or implies that any is verified or comes from the organisation it names, and draws no mark of approval anywhere on the surface.

Any other surface that draws a tile, or an entry there that opens something, amends this record.

## The status words on an import surface and straight after a save

Two surfaces off the detail surface may show a pass's face without `PassFront`'s badge and state its status in the words `signatureStatusWords` returns: an **import surface**, where the pass is not saved yet, and an **after-save surface**, which shows a pass straight after its save. On both:

- the words are in view without interaction or scrolling, above the face or where the face's height cannot move them. On iOS the host clips `PassFront` to its shape (`SECURITY.md`), so nothing on the face is drawn over them;
- supplied text outside the face is bidi-isolated and clipped to its own lines, and neither covers nor displaces the words or the answers;
- apart from the words, nothing the host writes reads as verified, and it draws no tick, shield, seal or other mark of approval on the surface or in a window opened from it. An explanation, below, may say what the words mean.

On an import surface the control that saves the pass may differ by status in its style and its label, since the words are in view at every status. The label states no status, an unverified pass's control never looks more affirming than a verified one's, what the control does is the same, and the bounds above hold for it too. Nothing else there varies by status but the explanation control below. Android lets the whole import confirm differ.

**An explanation beside the words.** A control beside the words may open an explanation of them in a window of its own:

- The words stay whole and in view, as one accessibility element whose label is the words and nothing else. Where the words are the control, the icon is hidden from VoiceOver and what a tap does is said as a hint or an action. An icon that is a control of its own has a label that says there is more to read and names no status.
- The icon says there is more to read, and looks the same wherever it shows.
- The explanation adds to the words and never replaces, softens or contradicts them. It is the host's sentence, the same at every status that has the control, with no text or image from the file. It never says or implies that a pass comes from the organisation it names.
- Opening or closing it neither saves nor declines the pass.
- On an import surface the control shows at every unverified status or at none, and never for a verified pass, whose confirm draws nothing in its place.

**A pass shown straight after its save.** It informs and asks nothing, and a host need not have it:

- It is entered only straight after the save, on the pass that save stored, never from the list, a link, a shortcut, a widget or a notification. An import that stored anything besides that one pass has none.
- It states the stored status in the words, above the face, at every status. Everything else on it is the same at every status: whether it shows, its title, layout, icons, controls and announcements, and the colour and style of the words. An explanation control, if it has one, shows at every status, with one text that is true at each.
- "Saved" is said in words, never by a mark of approval.
- Outside the face it shows no text or image from the pass, and no user label.
- It leads only to that pass's detail surface or out. Only the user closes it, and going back from the detail surface does not reach it.

An after-save surface does not count as stating the status before a save: a host routes no pass, by its status, to a save path that states none before saving.

## Trust-presentation boundary

A consumer detail that composes kernel primitives (`BarcodeView`) inside its own ticket card instead of mounting `PassFront` takes over two signals, signature status and expiry:

- **Kernel-guaranteed only where the kernel view is mounted with its defaults:** the signature badge and `ExpiredOverlay` inside `PassFront`, each suppressible only through its bounded opt-out, after which the host discloses the state itself.
- **Consumer-owned when composing primitives directly:** a trust caption stating signature status in the words `signatureStatusWords` returns for the kernel's `SignatureStatus` classification (never a stronger claim than the classification supports; a self-signed pass is signed), and an expired treatment derived from the pass's own dates. A consumer that wants kernel-guaranteed status presentation mounts `PassFront`.

On every card and document surface provenance is the host's, in its "Pass type" row (`SECURITY.md`).
