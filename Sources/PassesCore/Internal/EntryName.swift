/// Structural zip-slip check: `..` / `.` segments, absolute paths, backslashes, drive letters,
/// control characters, empty names or segments. Judged per Unicode scalar. Nothing here touches the file system.
internal func isUnsafeEntryName(_ name: String) -> Bool {
    let scalars = name.unicodeScalars
    // Trailing slashes are dropped so a directory entry such as "en.lproj/" passes.
    var end = scalars.endIndex
    while end != scalars.startIndex, scalars[scalars.index(before: end)] == "/" {
        scalars.formIndex(before: &end)
    }
    let canonical = scalars[..<end]
    let hasUnsafeSegment = canonical.split(separator: "/", omittingEmptySubsequences: false)
        .contains { $0.isEmpty || $0.elementsEqual(["."]) || $0.elementsEqual([".", "."]) }
    let isWindowsAbsolute = scalars.dropFirst().first == ":"
    let hasControl = scalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    return hasControl || canonical.isEmpty || hasUnsafeSegment || canonical.contains("\\") || isWindowsAbsolute
}
