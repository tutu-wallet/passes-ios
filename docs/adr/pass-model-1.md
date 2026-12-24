# pass-model-1: the pass model, and where it differs from passes-android

`Pass` carries `logoText`, `transitType`, `localizedImages` and, on each field, a
`FieldValueStyle`, read as passes-android reads them. A field value is its text in `pass.json`
(`12.50` stays `12.50`, a boolean is `true` or `false`), and `expirationDate` takes the forms
`java.time.OffsetDateTime.parse` takes on JDK 17, and one more. Schema 10 adds
`pass_localized_images`.

## Numbers as written

`JSONSerialization` keeps no number text. `pass.json` is parsed a second time with every number
written as a string, and only field values are read from that parse. The bytes of every key and
the structure are the same in both. Swift takes U+212A, U+037E and U+1FEF for `K`, `;` and a
backtick where `NSString` does not, so keys holding them could resolve differently; no key the
decoder reads holds one, which a test pins. Trees that differ in shape refuse the pass.

## Differences

- Nothing applies the formatting keys yet, and `PassFront` and `PassBack` draw no new field.
- `expirationDate` also takes an offset without a colon (`+0530`), which common tools write and
  Android refuses.
- A pass stored earlier keeps its number text as it was then, such as `12.5`, until imported again.
- Storage holds the currency-code, locale and tag limits on localized images and styles as rows
  load, and the PNG and pixel-count rule on every stored image.
- Of two equal keys in `pass.json`, `JSONSerialization` keeps the first and Android's parser the
  last.
- A `.strings` key still matches by Swift string equality, which treats canonical equivalents as
  equal. Locale tags, enum names and image file names match scalar for scalar.
- An Android device's own `java.time` can be older than JDK 17 and take fewer offset forms.

## Expiry forms this refuses that were accepted before

A pass carrying one of these is now refused whole:

- a one-digit month, day, hour, minute, second or offset part (`2013-4-24`, `+5`, `+05:3`)
- a two-digit year, or a five-digit one without a sign (`02013`)
- a day its month does not have (`2013-02-29`, `2013-04-31`), and `24:00:00`
- an offset past 18:00 or with minute 60, seconds without colons (`+053015`), or `.` between
  hours and minutes (`+05.30`)
- `UTC` or `GMT` for the offset
- a space before, inside or after the text, and text after the offset (`ZZ`, `+05:30:`)
- more than nine fraction digits

## Encoding

`PassEncoder` writes a `Pass` as an unsigned `.pkpass`, as passes-android's does, with these
differences.

- The parser reads the archive back before it is returned, under the caller's `ParserConfig` with
  unsigned archives accepted. A limit it reports is the result's limit.
- Where Android normalises or drops part of a `Pass`, the result is `.unrepresentable`: a currency
  code that is not upper case or is past the fourth, a transit type off a boarding pass or none on
  one, an image that is no PNG, a locale with no image in `localizedImages`, text the parser would
  shorten and a colour outside 24 bits. No pass loaded from storage holds any of these.
- A barcode the parser drops, a non-ASCII message declared in a charset it does not know, is written
  unchanged and `.success` says `barcodeIsRead: false`. A pass stored by an earlier version can hold
  one. Its message and alt text are still held to their limits.
- `JSONSerialization` drops one leading U+FEFF from a JSON string, so a string that begins with one
  is written with one more. A JSON reader that keeps both sees the text with one U+FEFF too many.
- The barcode is written both as `barcode` and as the only member of `barcodes`.
- In `.strings` only NUL is written as `\U0000`; other control characters are written raw, and tab,
  line feed, carriage return, quote and backslash escaped. Keys are in byte order.
- An expiry has a fraction only when its milliseconds are not zero.
