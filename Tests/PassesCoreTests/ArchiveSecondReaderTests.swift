#if os(macOS)
import Foundation
import Testing

@testable import PassesCore

/// Readers that are not this package's, on one archive with both methods and a name beyond ASCII.
@Suite("Written archives in the system's ZIP tools")
struct ArchiveSecondReaderTests {
    private func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func unzipAndDittoReadEveryEntry() throws {
        let entries: [(name: String, data: Data, compression: ZipCompression)] = [
            ("stored.bin", Data((0..<70_000).map { UInt8(truncatingIfNeeded: $0) }), .stored),
            ("en.lproj/pass.strings", Data(String(repeating: "\"a\" = \"b\";\n", count: 100).utf8), .deflated),
            ("日本-é.txt", Data("text".utf8), .deflated),
            ("ß/日本.bin", Data("more".utf8), .stored),
            ("empty", Data(), .stored),
        ]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var archive = Data()
        let writer = ZipStreamWriter(
            limits: ZipStreamLimits(
                maxArchiveBytes: 1 << 20, maxInflatedBytes: 1 << 20, maxEntryBytes: 1 << 20, maxEntries: 10)
        ) { archive.append($0) }
        for entry in entries { try writer.add(entry.name, data: entry.data, compression: entry.compression) }
        try writer.finish()
        let zip = root.appendingPathComponent("archive.zip")
        try archive.write(to: zip)

        let unzipped = root.appendingPathComponent("unzip")
        let dittoed = root.appendingPathComponent("ditto")
        #expect(try run("/usr/bin/unzip", ["-qq", zip.path, "-d", unzipped.path]) == 0)
        #expect(try run("/usr/bin/ditto", ["-x", "-k", zip.path, dittoed.path]) == 0)
        for entry in entries {
            for out in [unzipped, dittoed] {
                let same = (try? Data(contentsOf: out.appendingPathComponent(entry.name))) == entry.data
                #expect(same, "\(out.lastPathComponent) \(entry.name.unicodeScalars.map(\.value))")
            }
        }
    }
}
#endif
