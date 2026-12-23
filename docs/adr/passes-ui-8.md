# passes-ui-8: An actionable code in front of the user before it is saved

iOS anchor for control C4, and the bound of a code form under C2, in Android's [`SCANNABLE_CARD_THREAT_MODEL.md`](https://github.com/tutu-wallet/passes-android/blob/1b11120/docs/SCANNABLE_CARD_THREAT_MODEL.md) at `1b11120`, which is canonical. The reasons and the accepted residual risks are recorded there and apply in full. The bounds are restated here because the kernel cannot check them, so a host has to find them. Dropping or weakening any of them amends this record.

## What is flagged

Before a card's or a composite document's code is saved in a format that can carry an actionable payload, a code that `QrPayloadKind.requiresCreateConfirmation(format:)` flags is put to the user. The host lets that predicate decide alone. No sheet of its own is needed: the surface that saves the code may do it, as a code form, a photo confirm or a format change. A pass's own barcode is outside this rule.

## Every surface

- Only activating the save control saves, by touch, keyboard, switch or screen reader. Not the text field's Enter or Done key, a code that has just been read, or a surface that closes. An activation made before what is asked below was on screen saves no code, nor does one in the first moment after, which a double tap on the screen before can land in.
- It saves the payload and the format it put to the user: a card's less the white space the validator trims from the ends, a composite's as the decoder read it. When either changes, by typing, a paste, a new reading or another picture, what is asked below starts afresh.
- Nothing the host writes there says what the code does or vouches for it, in words or by a mark of approval.

## A code form

The user types or edits a payload, or checks one that a camera or a shared picture filled in.

- The payload stands on the form as text, whole and wrapped, never cut or shortened with dots. The save acts only once all of it, first line to last, has been on screen, at any length the validator admits and any font scale.
- The save stays behind the validator.

The form may draw the code at its full width with `CompactCodeView` before anything is saved. A code not yet saved has no "Pass type" row, and these bounds stand in:

- It draws the code of the text it shows, in the format it would save, never of an earlier text or format, and only for a payload the card validator accepts, less the white space the validator trims.
- It is entered only from the host's own add and edit actions, or by a picture shared to the app, never by a deep link, shortcut, widget, App Intent or another app, and none of those fills in a payload, format or name.
- A form that edits a stored item is reached only through that item's detail surface.

## A photo confirm

It offers to keep the code found in a picture along with the picture.

- Keeping the code is a choice the user can turn off, and with it off no code is saved. It may start on.
- For every code read from a picture, flagged or not, the kernel's words stand beside the choice: `codeActionWords(_:format:locale:)` for the payload as the decoder read it, the format and the user's locale, `sentence` first and then `quoted`. For a code that is not flagged they name the format and nothing more.
- The words are whole, in view without interaction or scrolling and spoken with the choice, whenever the code can be saved. The host maps no payload to words of its own, cuts nothing, and clips `quoted` to a box of its own, since marks stacked on a letter are drawn past its line. Where the words do not fit, the code is not offered and the picture can still be saved.
- `DocumentImporter.import` offers only a code that `ScannableCardInputValidator` accepts and `BarcodeEncoder` draws. The payload it offers is the decoder's reading, untrimmed, so the host draws none of it as text of its own.
- The confirm draws no code and no payload text of its own.

## A format change

A stored card changes to a format that flags a payload the stored one did not. The kernel's readback of the card in the new format (`ScannableCardScreen`, or `ScannableCodePanel` with its readback on) is whole and on screen when the control that saves it can be used.

Two saves put nothing to the user again: one that changes neither payload nor format, such as a rename, and one that moves a flagged payload to another format that flags it. A format that is only looked at, so that the card opens in it next time, is outside this rule.

## A restore

A card restored from a wallet file, whose payload the user did not type, is put to the user too. One confirmation that lists every flagged code with its scheme and its bidi-isolated payload, as the validator passed it, qualifies; codes the user does not confirm are not saved.

A restored composite keeps its code without being asked only where the kernel's decoder reads the same code, payload and format, from the document's image. `DocumentImporter.restore` applies this, comparing the payload byte for byte, and asks neither the validator nor the encoder, so a backup comes back as it was. This is the accepted exception (Threat 14).

## `BarcodeCreateConfirmSheet`

The sheet meets C4 through `init(payload:format:...)` only: it then shows the sentence and quoted part of `codeActionWords`. The initializer that takes a kind is deprecated, since it cannot show the whole code.

## Tests a host owes

- A code form shows the whole payload at the longest length the validator admits and at twice the font scale; saves nothing before every line of it has been on screen, with the longest payload pasted and the caret at its end; asks that again after a second reading or paste; does not save on the keyboard's Done key, on a reading or on the second tap of a double tap that opened it; writes the payload and format it showed; and says nothing of its own about what the code does.
- Nothing but the host's add and edit actions and a shared picture opens a code form, and nothing else fills one in. A form that edits a stored item opens only from that item's detail surface. A form draws a code only for a payload the card validator accepts, and always for the text and format it shows.
- A photo confirm shows and speaks the kernel's words, whole and before any scroll, whenever the code can be saved, for a flagged code and for one that is not; draws no code beside them; saves no code with the choice off, or on an activation made before the words were there or in the first moment after; clips what they quote to its box; fits the words for a code of ordinary length at twice the font scale; and offers no code the validator refuses, the encoder cannot draw or the words do not fit.
- A format change that newly flags the payload has the kernel's readback on screen when its control can be used, afresh for each format.
- No such surface carries a mark of approval or saves by closing.
- A flagged card code is not saved unconfirmed on restore, and a restored composite keeps a code only where the decoder reads the same one.

## Where iOS differs

- A link whose host holds a character past ASCII has no host, and is quoted whole and raw, as on Android.
- A card's label and payload are limited in UTF-16 units, as on Android. A card saved earlier under a count of characters loads and can be edited, but `createScannableCard` holds it to the limit, a restore included.
- `BarcodeCreateConfirmSheet` is still here. It takes the payload and its format, and writes out what draws nothing by the same rule as `codeActionWords`.
- EAN-13 is drawn with 11 white modules on both sides.
- `restore` compares the payload's bytes, since Swift's `String ==` calls canonically equivalent text equal.
