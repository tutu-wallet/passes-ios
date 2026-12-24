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

- `PassFront` and `PassBack` apply no formatting key yet and draw no new field; hosts have the
  formatter (below).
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

## Field values print through one formatter

`formatFieldValue` and `FieldLinkScanner.scanFieldValue` follow passes-android's rules, with what
they format with in one `FieldValueContext`: the user's locale, their time zone and now.

- Date keys apply to a date-time with an offset in years 1583 to 9999. It shows in the context's
  zone, or in the value's own offset where `ignoresTimeZone` is set, where a long or full time
  prints as medium. `isRelative` counts days from `nowEpochMillis`, as far as the locale has a
  word for the day.
- Number keys apply to a JSON number of at most 34 digits each side of the point, in a value of
  at most 64 bytes. `currencyCode` wins over `numberStyle`.
- Numbers round as their style does: decimal keeps three fraction digits, half to even; percent
  none; currency that currency's digits; and the scientific style of two locales, `lo` and `si`,
  prints whole numbers only. So a small value can read as 0, the same as on Android.
- Spelling out applies to whole numbers of at most 15 digits (`12.00` is one). A number with a
  fraction stays as written. So does every number in a locale whose spell-out rules do not give
  100, 101 and -100 three different texts: `bn`, `kn`, `ml`, `or`, `pa`, `te` and `ur` as
  observed on macOS 26. A locale without spelling data prints digits.
- A formatter is given an identifier rebuilt from the locale tag's language, script, region,
  region override, calendar, hour cycle and numbering system. The numbering system is kept only if
  it is a plain digit one, such as `latn`, `arab` or `deva`. Anything else in the tag is dropped,
  variants included, and a tag with no readable language is the root locale.
- The calendar is kept only if it is Gregorian, Buddhist, Chinese, Coptic, either Ethiopic,
  Hebrew, Indian national, one of the four Islamic ones, ISO 8601, Japanese, Persian or Republic
  of China; any other gives the locale's default. Some newer ones print dates without a year.
- Anything else is looked up in `strings`. A formatted value is neither looked up nor scanned. It
  is Foundation's text, which can hold the pass's three currency letters.

A host builds one context per screen from the user's settings and reads now anew when the screen
is drawn again. `scanFieldValue` scans a looked-up value on every call, so a host does not call it
again for a long one at every redraw.

They run on Foundation's `DateFormatter`, `NumberFormatter` and `RelativeDateTimeFormatter` in
place of ICU. Wording, punctuation, spacing and a currency's fraction digits are the OS's and
change with its version. Date tests compare with a formatter built in the test or check parts of
the text. Number, spell-out, currency and relative-word tests pin literals, mostly in `en-US`,
some in `de-DE`, `fr-FR`, `ja-JP` and `sv-SE`, spaces normalised, so an OS change to those shows
as a failure. Differences from Android:

- A date joined to a time takes Apple's joining words: `Dec 5, 2026 at 1:30 AM` where Android
  prints `Dec 5, 2026, 1:30 AM`, and `Tomorrow at 7:30 PM` for `Tomorrow, 7:30 PM`.
- Dates before 1583 stay as written. Foundation and Android's ICU both switch to the Julian
  calendar before 15 October 1582; Android formats those dates.
- A date with an offset written `+HHmm` is formatted, since this parser takes it.
- The zone is a `TimeZone`, so there is no unknown zone id to fall back from.
- A locale with one word for both yesterday and tomorrow shows the date for them.
- Spell-out, locale tags and locales without spell-out follow the rules above.
- A number with more than 38 significant digits stays as written: `Decimal` holds no more.
- A locale tag over 128 bytes reads as the root locale.
- A `nowEpochMillis` so extreme that adding the value's offset would overflow shows the date,
  where Android shows the value as written.
- The 64 formatters are shared by all threads under one lock, not kept per thread.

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
