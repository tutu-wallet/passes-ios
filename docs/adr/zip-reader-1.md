# zip-reader-1: the streaming ZIP and bundle readers

Status: accepted.

## Context

Android reads the outer layer of a `.pkpasses` bundle with `java.util.zip.ZipInputStream`. Swift
has no ZIP reader, so `ZipStreamReader` reads the format itself and `PassBundleReader` sits on top
of it. The public results and the default caps follow Android. The single-pass parser does not use
this reader.

## Deviations from Android

Stricter, so that a bundle that lost or changed something is not reported as complete:

- A bundle cut off between two entries is refused. Android reports what it read as complete.
- The central directory must list every entry, in order, with the same names, offsets, sizes and
  checksums, and the end record must agree. Android does not read the directory.
- Names that are equal as Swift strings are duplicates, so two Unicode spellings of one name are
  refused. Directory names may not repeat either.
- The central directory and end record describe one archive. The signatures of an end record, a
  ZIP64 end record and a ZIP64 locator may not occur in a central header, its name, extra field,
  comment and attributes included, or in an end record that a comment or padding follows. A central
  header's CRC-32, sizes and offset may spell them, since a reader that searches from the end meets
  the real end record first, with two exceptions for the locator. Its signature may not be 20 bytes
  before the end record, where such a reader looks for one. Nowhere in a central header, those
  fields included, may it be followed by disk number 0 and a disk total of 1, since a reader may
  follow such a locator wherever it finds it. Only NUL and white space (00, 09, 0A, 0D, 20) may
  follow the end record, up to 65,535 bytes with its comment. An entry's own content is not
  searched, since a stored inner archive holds such bytes, so this says nothing of a reader that
  takes a record found there.
- The two headers of an entry must agree on the UTF-8 flag, and a Unicode path extra field must
  repeat the header's name. A UTF-8 name without the flag is accepted.
- A name longer than 1,024 bytes, with a control character (00 to 1F, 7F) or with a leading byte
  order mark is refused. The control character rule also holds in the single-pass parser.
- Attributes, versions and dates are neither compared nor reported, so an entry marked as a link
  or a directory is delivered as the bytes it holds.
- Directory entries have their own ceiling, `maxEntries` or 1,024, whichever is larger, because
  their names are held until the directory is checked. Passing it reports `.entryCount`.
- ZIP64 sizes, encryption, split archives and methods other than stored and DEFLATE are refused.

The same as Android, or close to it:

- A ZIP64 extra field beside ordinary 32-bit sizes is ignored, since some libraries always write
  one. It is refused beside a data descriptor, whose width it would change.
- A stored entry with a data descriptor is refused: nothing marks where it ends. This includes the
  empty file that `zip` writes this way when its output is a pipe.
- An entry over its cap refuses the whole archive, even when its bytes were only to be drained.

Shape:

- DEFLATE is inflated with the system zlib, which reports how much input a stream used. A data
  descriptor starts right there.
- The sink's error type is a typed throw, not `rethrows`: under Swift 6.2 an error thrown through
  the `rethrows` form stopped the process.
- `BundleConfig` is not `Equatable`, because the allowlist is a closure.
