# passes-ui-7: Colour carries no trust meaning

iOS anchor for the colour rules in Android's [`SCANNABLE_CARD_THREAT_MODEL.md`](https://github.com/tutu-wallet/passes-android/blob/1b11120/docs/SCANNABLE_CARD_THREAT_MODEL.md) at `1b11120`, section "colour carries no trust meaning, for any class", which is canonical. `passes-ui-6` holds the rules for a host's list.

It replaces an earlier rule that a pass file's `backgroundColor` is read and never rendered.

## Colour carries no trust meaning, for any class

The colour of an item's face or pass tile has one of four sources, and none depends on signature status:

- **Class colour.** A host may colour any item by its class and let the user reassign it. Documents and scannable cards take one like every other class.
- **Issuer colour.** A pass tile may take the pass file's `backgroundColor`, as `PassFront` takes `Pass.colors` for its face. It is read from the file alone and is the same for a signed pass and an unsigned one. On a list it stays inside the pass tile, so a file cannot recolour the pass mark into its background or restyle host text.
- **Palette tint.** While the host has no `backgroundColor` from the file, a pass tile may take a tint in place of its class colour, never in place of the file's colour or one the user picked. The palette is the fixed set the host draws its class and user colours from. The tint is a deterministic function of the file's `serialNumber` and `organizationName`, as the file states them before any `pass.strings` lookup, and of nothing else: no other field, nothing from the signature or certificate, no status. For any one `organizationName` it spreads passes over the palette by `serialNumber`, so no colour belongs to a claimed issuer. It counts as derived from the file and stays inside the pass tile.
- **Expired wash.** The pass tile of an expired or voided pass may take one wash of the host's, the same for every such pass, in place of any of the others. It depends on expiry and the `voided` flag alone. The state is stated in the item's text, in host words outside the tile, never by the wash alone.

**The verified-band confusion class (C1/C2) stays closed:**

1. No item colour presents as verified. No list item of any class carries a signature affordance (`passes-ui-6`, condition 1). The only colours keyed to a status are that of `PassFront`'s badge, which stays on the badge, and, on an import surface, that of the control that saves the pass (`passes-ui-6`).
2. Signature status is stated in words, off the list: on `PassFront`'s badge, on an import surface, on a surface shown straight after a save, or in the host's row on the detail surface. Text, not chrome, so a colour cannot imitate it.
3. No item colour attests a provenance. A class colour is a default the user can override. Any pass file can declare an issuer's colour, and a file supplies both inputs of a palette tint. Nothing may be inferred from any of them.

**Kernel surface.** `ScannableCardScreen(faceTint:)` and `DocumentView(faceTint:)` let the consumer tint the card face without reimplementing these surfaces. Both are presentation-only:

- The tint reaches the card face only; the panel behind a code stays literally white in both themes and the rasterised page renders identically tinted or not.
- Neither parameter can suppress the barcode, the payload readback or the document. `ScannableCardSurfaceLockTests` and `DocumentSurfaceLockTests` pin the two initialisers' parameter shapes, `QuietZonePaintTests` that the barcode survives a tint and `ScannableCardNoCaptionTests` that the readback does.
- Ink on a tinted card face derives from the tint's luminance at >= 4.5:1, so an opaque tint cannot hide the label or the readback.
- With no tint, the card screen draws no face (label above, payload on the white code panel), and the document frame takes the host's `DocumentSemantics.frameBackground`. That colour and the banner colours, `fullScreenBannerBackground` and `fullScreenBannerForeground`, are bound by the colour rules above. Android's card screen draws a face in the theme's surface colour there, and its document views fail outside a theme where iOS draws a neutral placeholder.
- The kernel stores no colour. No `ScannableCard` or `Document` model or storage column carries one; which colour an item wears is consumer state.
- Both arms decide "is this a tint" through the shared `faceIsTinted` predicate (`PassesUICore.FaceTint`, pinned by `FaceTintTests`), so a fully transparent tint falls back to the untinted default on either arm.

**Out of bounds without amending this record:** an item colour, face tint or pass tile colour chosen or varied by signature status, verification outcome or signing identity, in the kernel or on a host's list; one chosen or varied by an identity the pass file claims, except a palette tint on that pass's own tile; a colour from a pass file, or derived from one, outside `PassFront` and that pass's tile; a colour field on the scannable card or document models or their storage tables; a `faceTint`, or any colour parameter, reaching the code panel or the page render.

## Lists: the host's own

The kernel ships no list item, tile or lane. A host's list stands on the five conditions of `passes-ui-6`, with items of the host's own making. A kernel list surface amends both records.

No code is drawn on a list, from a payload or from a pass's barcode (`passes-ui-6`, condition 4). `CompactCodeView` is for a small preview off the list, or a code form's own code, and takes only a payload, a format and a spoken description.

## Documents on a list (Android ADR 0005 D1.C / D1.L mirrors)

- **D1.C:** a document takes a class colour like every other class. The class is told by the class label and the "Pass type" row, never by colour.
- **D1.L:** a host may list documents together with the other classes under `passes-ui-6`, provided documents never masquerade as passes in the model. Its item draws no page, and no image but the list thumbnail in its document tile (`passes-ui-6`, condition 4).
