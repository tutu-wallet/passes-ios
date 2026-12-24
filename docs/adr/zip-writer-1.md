# zip-writer-1: the ZIP writer

Status: accepted.

## Context

Swift has no ZIP writer. `PassEncoder` needs one for a `.pkpass`, and the writer must also serve
archives larger than memory. `ZipStreamWriter` is the counterpart of `ZipStreamReader`
(`zip-reader-1`) and takes the same `ZipStreamLimits`.

## Format

- The writer only appends. Its caller gives it a sink, and offsets count from the first byte the
  sink receives, whatever was written there before.
- Entries are written in the order they are added. Nothing is sorted.
- A stored entry has its size and CRC-32 in the local header and no data descriptor, so a reader of
  local headers alone can read it. A stored entry is therefore read once before its header and once
  after, and a different size or CRC-32 the second time refuses the archive.
- A deflated entry is followed by a signed data descriptor. A file whose size or modification time
  changed while it was deflated is refused.
- Names are flagged UTF-8. Every entry is dated 1980-01-02 12:00, made by version 2.0 on Unix as an
  ordinary file of mode 0644, so that tools take the names as UTF-8. No extra field. The same
  entries give the same bytes; DEFLATE output may differ between versions of the system zlib.
- No comment, save one space on the last central header where that header would otherwise put the
  signature of a ZIP64 locator 20 bytes before the end record. Any checksum, size or offset is
  written.
- No ZIP64, encryption or directory entries. A 65,535th entry, or a size or archive of 4 GiB less
  one byte, is refused as `zip64Required`.

## Refusals and limits

- A name is refused by the reader's rules: empty, absolute, a `.`, `..` or empty segment, a
  backslash, a drive letter, a control character, a leading byte order mark, over 1,024 bytes, or
  equal as a Swift string to an earlier one. A name ending in `/` is refused too.
- `maxEntries`, `maxEntryBytes`, `maxInflatedBytes` (entry sizes before compression, summed) and
  `maxArchiveBytes` (every byte written) are inclusive. They are checked before bytes reach the
  sink, with the central directory for the entries so far counted in, so `finish` cannot fail on
  them and the sink is never taken over the limit. Only an archive with no entry can be refused at
  `finish`. An error names the limit and the entry's index, counting `add` calls from zero, never its
  name.
- A symbolic link is not followed. Only the last part of a path is held to this.

## Failure

A refusal that sent the sink nothing leaves the writer open, with nothing of that entry held against
a name or a cap: a bad or duplicate name, a file that cannot be read or changed before its header,
and every limit. A stored entry is checked completely before its header. A deflated entry that may
pass `maxArchiveBytes`, by the most DEFLATE can make of it, is deflated once to learn its size before
anything is sent.

The writer is closed, and every later call refused as `closed`, after a `CancellationError`, an error
from the sink (both thrown on unchanged), and any failure once bytes of an entry went out. Two such
failures cannot be undone: a deflated file that fails or changes while it is read, and a stored file
whose bytes differ on the second read. Cancellation is checked between 32 KiB pieces.

## What a host must do

- Treat the archive as written only when `finish` returns. Until then the sink holds an incomplete
  archive with entry content in it, and the writer deletes nothing: the host discards it, and also
  removes a file left by a process that ended part way.
- Write to a temporary file with the protection class the content needs, synchronise it, then move
  it into place.
- Require the central directory when reading, as `ZipStreamReader` does. A reader of local headers
  alone cannot tell an unfinished archive from a complete one, and one that searches from the end
  can find the end record of a ZIP stored inside it.
- Do not change a file while it is being added, and use one writer from one thread at a time.
- Use ASCII entry names of the host's own making. Names that differ only in case are two entries
  here and clash when extracted to a file system that ignores case.
