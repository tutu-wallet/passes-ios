# pass-text-limits-1: where the pass text limits differ from passes-android

The limits and their defaults are passes-android's, except for these.

- `pass.json` may hold 4,096 object keys in total (`ParserConfig.maxJsonKeys`).
- A JSON key or archive entry name may be 1,024 bytes.
- A key may hold 30 combining marks in a row.
- A translated name over 256 units, or with a line break, is not used.
- `logoText` is a name under 256 units. Like the organisation and description, it is not part of
  the 65,536-unit total, which bounds the text the field lists multiply.
- A pass may hold 256 fields, all its lists together (`ParserConfig.maxFields`).
- Their labels and values may hold 65,536 units, a line break counting 40 and a vowel sign am 4 (`ParserConfig.maxPassTextChars`).
- An over-long run in a serial number, organisation name or field key refuses the pass.
- Over-long runs of attaching scalars or regional indicators are shortened in drawable text.
- A value gives at most 64 links, and an address holding or running on to an ellipsis is none.
- The front draws 128 units of a label, 128 of a value, and eight fields to a row.
- A repeated `.strings` key counts towards the entry and text limits each time.
- Rows stored earlier are held to the default limits as they load, long text shortened.
- A non-ASCII barcode declared UTF-8 draws no Aztec code past 1,869 bytes and no PDF417 past 1,084 (`passes-ui-2`).
