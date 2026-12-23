import Foundation
import Testing

@testable import PassesCore

/// Archives written by real tools on macOS, each of `empty.txt`, `small.txt`, `large.txt` and
/// `folder/`. `zip-newline.zip` is `zip-file.zip` with a newline appended.
///
/// `ditto -c -k --norsrc --noextattr --noacl --noqtn`; Info-ZIP `zip -r` to a file and, as
/// `zip -r -`, to a pipe; Python `zipfile` to a file and to a non-seekable stream; Java
/// `ZipOutputStream`; Go `archive/zip`.
@Suite("ZIP readers on archives from real tools")
struct ZipToolFixtureTests {
    private static let contents: [String: Data] = [
        "empty.txt": Data(),
        "small.txt": Data("A small file.\n".utf8),
        "large.txt": Data(String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 3000).utf8),
        "folder/": Data(),
    ]

    private func load(_ name: String) throws -> Data {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: "zip", subdirectory: "Fixtures/zip-tools"))
        return try Data(contentsOf: url)
    }

    private func read(_ data: Data) -> (result: ZipReadResult, entries: [String: Data]) {
        let limits = ZipStreamLimits(
            maxArchiveBytes: 1 << 20, maxInflatedBytes: 1 << 20, maxEntryBytes: 1 << 20, maxEntries: 8)
        var entries: [String: Data] = [:]
        let result = ZipStreamReader(limits: limits).read(.data(data)) { entry in
            entries[entry.name] = entry.data
            return .proceed
        }
        return (result, entries)
    }

    private func bundle(_ data: Data) -> BundleReadResult {
        PassBundleReaderFactory.create().read(source: .bytes(data)) { _ in .proceed }
    }

    @Test(arguments: ["ditto", "zip-file", "python-file", "python-stream", "java", "go"])
    func isReadWhole(name: String) throws {
        let data = try load(name)
        let outcome = read(data)
        #expect(outcome.result == .completed(entries: 4))
        #expect(outcome.entries == Self.contents)
        #expect(bundle(data) == .completed(accepted: 0, skipped: 3))
    }

    @Test func appendedNewlineIsAccepted() throws {
        let data = try load("zip-newline")
        let outcome = read(data)
        #expect(outcome.result == .completed(entries: 4))
        #expect(outcome.entries == Self.contents)
        #expect(bundle(data) == .completed(accepted: 0, skipped: 3))
    }

    /// Writing to a pipe, `zip` stores the empty file with a data descriptor.
    @Test func zipToAPipeIsRefusedForItsStoredDescriptor() throws {
        let data = try load("zip-pipe")
        #expect(read(data).result == .rejected(.unsupported(.storedDataDescriptor), entries: 0))
        #expect(bundle(data) == .rejected(reason: .notAZipArchive, accepted: 0, skipped: 0))
    }
}
