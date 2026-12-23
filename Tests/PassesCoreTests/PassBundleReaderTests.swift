import Foundation
import Testing

@testable import PassesCore

private typealias Entry = ZipFixture.Entry

private func file(_ name: String, _ text: String = "x") -> Entry {
    Entry(name, [UInt8](text.utf8), deflated: true)
}

private func zeros(_ name: String, _ count: Int) -> Entry {
    Entry(name, [UInt8](repeating: 0, count: count), deflated: true)
}

/// Records every entry the reader hands over; optionally stops after `stopAfter` entries.
private struct Recording {
    var result: BundleReadResult = .completed(accepted: 0, skipped: 0)
    var entries: [BundleEntry] = []

    var names: [String] { entries.map(\.name) }
    var accepted: [String: Data] {
        let pairs = entries.compactMap { entry -> (String, Data)? in
            if case .accepted(let name, _, let bytes) = entry { return (name, bytes) }
            return nil
        }
        return Dictionary(pairs) { first, _ in first }
    }
    var skippedNames: [String] {
        entries.compactMap { if case .skipped(let name, _) = $0 { return name } else { return nil } }
    }
}

private func read(_ source: PassSource, _ config: BundleConfig = BundleConfig(), stopAfter: Int = .max) -> Recording {
    var recording = Recording()
    recording.result = PassBundleReaderFactory.create(config: config).read(source: source) { entry in
        recording.entries.append(entry)
        return recording.entries.count >= stopAfter ? .stop : .proceed
    }
    return recording
}

private func read(_ entries: [Entry], _ config: BundleConfig = BundleConfig(), stopAfter: Int = .max) -> Recording {
    read(.bytes(Data(ZipFixture.zip(entries))), config, stopAfter: stopAfter)
}

private func rejected(_ reason: BundleRejection, accepted: Int = 0, skipped: Int = 0) -> BundleReadResult {
    .rejected(reason: reason, accepted: accepted, skipped: skipped)
}

@Suite("PassBundleReader")
struct PassBundleReaderTests {
    @Test func deliversPkpassEntriesInOrderWithBytes() {
        let out = read([file("a.pkpass", "AAA"), file("b.pkpass", "BB"), file("c.pkpass", "C")])
        #expect(out.result == .completed(accepted: 3, skipped: 0))
        #expect(out.names == ["a.pkpass", "b.pkpass", "c.pkpass"])
        #expect(out.entries.map(\.ordinal) == [0, 1, 2])
        #expect(out.accepted["b.pkpass"] == Data("BB".utf8))
    }

    @Test func emptyBundleCompletes() {
        #expect(read([]).result == .completed(accepted: 0, skipped: 0))
    }

    @Test func nonZipAndEmptyBytesAreRefused() {
        for bytes in [Data("not a zip".utf8), Data()] {
            let out = read(.bytes(bytes))
            #expect(out.result == rejected(.notAZipArchive))
            #expect(out.entries.isEmpty)
        }
    }

    @Test func directoriesAreSilentAndTakeNoOrdinalOrEntrySlot() {
        let out = read(
            [Entry("passes/"), file("a.pkpass"), Entry("documents/"), file("b.pkpass")], BundleConfig(maxEntries: 2))
        #expect(out.result == .completed(accepted: 2, skipped: 0))
        #expect(out.names == ["a.pkpass", "b.pkpass"])
        #expect(out.entries.map(\.ordinal) == [0, 1])
    }

    @Test func directoriesAreNeverGivenToTheAllowlistOrSink() {
        let everything = BundleEntryAllowlist { name in
            #expect(!name.hasSuffix("/"))
            return true
        }
        let out = read([Entry("d/", [1]), file("a")], BundleConfig(allowlist: everything))
        #expect(out.names == ["a"])
    }

    @Test func directoriesPastTheirOwnCeilingAreRefused() {
        let ceiling = DefaultPassBundleReader.minimumDirectoryAllowance
        let directories = (0...ceiling).map { Entry("\($0)/") }
        #expect(read(Array(directories.dropLast())).result == .completed(accepted: 0, skipped: 0))
        #expect(read(directories).result == rejected(.limitExceeded(limit: .entryCount)))
    }

    @Test func otherEntriesAreReportedSkipped() {
        let out = read([file("a.pkpass"), file("extra.json"), file("b.pkpass")])
        #expect(out.result == .completed(accepted: 2, skipped: 1))
        #expect(out.names == ["a.pkpass", "extra.json", "b.pkpass"])
        #expect(out.entries.map(\.ordinal) == [0, 1, 2])
        #expect(out.skippedNames == ["extra.json"])
    }

    @Test func callerAllowlistWidensWhatIsAccepted() {
        let allowlist = BundleEntryAllowlist { $0.hasPrefix("passes/") || $0.hasPrefix("documents/") }
        let out = read(
            [file("passes/1.pkpass"), file("documents/1.pdf"), file("junk.exe")], BundleConfig(allowlist: allowlist))
        #expect(out.result == .completed(accepted: 2, skipped: 1))
        #expect(Set(out.accepted.keys) == ["passes/1.pkpass", "documents/1.pdf"])
        #expect(out.skippedNames == ["junk.exe"])
    }

    @Test func defaultAllowlistIsRootOnlyAndCaseInsensitive() {
        let out = read([file("passes/1.pkpass"), file("UPPER.PKPASS"), file("__MACOSX/._a.pkpass")])
        #expect(out.result == .completed(accepted: 1, skipped: 2))
        #expect(Array(out.accepted.keys) == ["UPPER.PKPASS"])
        #expect(out.skippedNames == ["passes/1.pkpass", "__MACOSX/._a.pkpass"])
    }

    @Test func defaultAllowlistNeedsAStemAndFoldsASCIIOnly() {
        for name in [".pkpass", "a.p\u{212A}pass"] {
            #expect(!BundleEntryAllowlist.pkpassOnly.accepts(name))
            let zip = Data(ZipFixture.zip([file(name)]))
            #expect(sniffPassBundle(zip) == .notBundle)
            let out = read(.bytes(zip))
            #expect(out.result == .completed(accepted: 0, skipped: 1))
            #expect(out.skippedNames == [name])
        }
        #expect(BundleEntryAllowlist.pkpassOnly.accepts("a.pkpass"))
        #expect(BundleEntryAllowlist.pkpassOnly.accepts("\u{301}.pkpass"))
    }

    @Test func entryCountCapCountsSkippedEntries() {
        let out = read([file("a.pkpass"), file("ignored.txt"), file("b.pkpass")], BundleConfig(maxEntries: 2))
        #expect(out.result == rejected(.limitExceeded(limit: .entryCount), accepted: 1, skipped: 1))
        #expect(out.names == ["a.pkpass", "ignored.txt"])
    }

    @Test func perEntryCapCoversStoredDeflatedSkippedAndDirectoryPayloads() {
        let config = BundleConfig(maxEntryBytes: 4096)
        for entry in [
            Entry("big.pkpass", [UInt8](repeating: 0, count: 8192)), zeros("bomb.pkpass", 1 << 20),
            zeros("bomb.bin", 1 << 20), zeros("passes/", 1 << 20),
        ] {
            let out = read([entry], config)
            #expect(out.result == rejected(.limitExceeded(limit: .entrySize)))
            #expect(out.entries.isEmpty)
        }
    }

    @Test func cumulativeCapTripsWithEveryEntryUnderItsOwn() {
        let config = BundleConfig(maxEntryBytes: 4096, maxCumulativeBytes: 8192)
        let out = read([zeros("a.pkpass", 3072), zeros("b.pkpass", 3072), zeros("c.pkpass", 3072)], config)
        #expect(out.result == rejected(.limitExceeded(limit: .cumulativeSize), accepted: 2))
        #expect(out.names == ["a.pkpass", "b.pkpass"])
    }

    @Test func skippedEntriesAndDirectoryPayloadsCountTowardsTheCumulativeCap() {
        let config = BundleConfig(maxEntryBytes: 8192, maxCumulativeBytes: 8192)
        let skipped = read([zeros("big.bin", 6000), zeros("a.pkpass", 3000)], config)
        #expect(skipped.result == rejected(.limitExceeded(limit: .cumulativeSize), skipped: 1))
        let directories = read([zeros("a/", 3000), zeros("b/", 3000), zeros("c/", 3000), file("x.pkpass")], config)
        #expect(directories.result == rejected(.limitExceeded(limit: .cumulativeSize)))
        #expect(directories.entries.isEmpty)
    }

    @Test func exactlyTheCapsAreDelivered() {
        let config = BundleConfig(maxEntryBytes: 4096, maxCumulativeBytes: 8192)
        let out = read([zeros("a.pkpass", 4096), zeros("b.pkpass", 4096)], config)
        #expect(out.result == .completed(accepted: 2, skipped: 0))
        #expect(out.accepted["a.pkpass"]?.count == 4096)
    }

    @Test func zipSlipNamesRefuseTheBundle() {
        let names = [
            "../escape.pkpass", "/abs.pkpass", "a\\b.pkpass", "C:\\x.pkpass", "a/./b.pkpass", "a//b.pkpass",
            "../not-allowlisted.txt", "../up/",
        ]
        for name in names {
            let out = read([file(name)])
            #expect(out.result == rejected(.unsafeEntryName), "\(name)")
            #expect(out.entries.isEmpty)
        }
    }

    @Test func rejectionMidStreamKeepsWhatWasDelivered() {
        let out = read([file("a.pkpass"), file("b.pkpass"), file("../c.pkpass"), file("d.pkpass")])
        #expect(out.result == rejected(.unsafeEntryName, accepted: 2))
        #expect(out.names == ["a.pkpass", "b.pkpass"])
    }

    @Test func duplicateNamesRefuseTheBundle() {
        let out = read([file("a.pkpass", "first"), file("a.pkpass", "second")])
        #expect(out.result == rejected(.duplicateEntryName, accepted: 1))
        #expect(out.accepted["a.pkpass"] == Data("first".utf8))
    }

    @Test func symlinkShapedEntryIsPlainBytes() {
        let built = ZipFixture.build(
            [file("link.pkpass", "../../etc/passwd")], central: { $0[0].externalAttributes = 0xA1FF_0000 })
        let out = read(.bytes(Data(built.bytes)))
        #expect(out.result == .completed(accepted: 1, skipped: 0))
        #expect(out.accepted["link.pkpass"] == Data("../../etc/passwd".utf8))
    }

    @Test func invalidUTF8NameIsATypedRejection() {
        var entry = file("a.pkpass")
        entry.name[0] = 0xFF
        #expect(read([entry]).result == rejected(.notAZipArchive))
    }

    @Test func otherZipRefusalsAreNotAZipArchive() {
        var encrypted = file("a.pkpass")
        encrypted.flags = 1
        var corrupt = file("a.pkpass")
        corrupt.crc = 1
        var lying = file("a.pkpass")
        lying.size = 9
        for entry in [encrypted, corrupt, lying] {
            #expect(read([entry]).result == rejected(.notAZipArchive))
        }
        let unlisted = ZipFixture.build(
            [file("a.pkpass")], central: { $0.removeAll() },
            end: {
                $0.entries = 1
                $0.entriesOnDisk = 1
            })
        #expect(read(.bytes(Data(unlisted.bytes))).result == rejected(.notAZipArchive, accepted: 1))
    }

    @Test func bytesAfterAVerifiedEndRecordAreAccepted() {
        let zip = ZipFixture.zip([file("a.pkpass")])
        for tail: [UInt8] in [[0x0A], [UInt8](repeating: 0, count: 40_000)] {
            let out = read(.bytes(Data(zip + tail)))
            #expect(out.result == .completed(accepted: 1, skipped: 0))
        }
        let unlisted = ZipFixture.build(
            [file("a.pkpass")], central: { $0.removeAll() },
            end: {
                $0.entries = 1
                $0.entriesOnDisk = 1
            })
        #expect(read(.bytes(Data(unlisted.bytes + [0x0A]))).result == rejected(.notAZipArchive, accepted: 1))
    }

    @Test func truncationAfterEarlierEntriesIsRefused() {
        let built = ZipFixture.build([file("a.pkpass"), Entry("b.pkpass", ZipFixture.noise(4096), deflated: true)])
        let second = built.localOffsets[1]
        // Inside the second stream, inside its header, and exactly between the two entries.
        for length in [second + 30 + 8 + 16, second + 10, second] {
            let out = read(.bytes(Data(built.bytes.prefix(length))))
            #expect(out.result == rejected(.notAZipArchive, accepted: 1))
            #expect(out.names == ["a.pkpass"])
        }
    }

    @Test func nonASCIINameSniffsAsBundleAndArrivesVerbatim() {
        let name = "billet-\u{E9}.pkpass"
        let zip = Data(ZipFixture.zip([file(name)]))
        #expect(sniffPassBundle(zip) == .bundle)
        #expect(read(.bytes(zip)).names == [name])
    }

    @Test func stopHaltsDelivery() {
        let skipped = read([file("junk.txt"), file("a.pkpass")], stopAfter: 1)
        #expect(skipped.result == .stopped(accepted: 0, skipped: 1))
        #expect(skipped.names == ["junk.txt"])
        let accepted = read([file("a.pkpass"), file("b.pkpass")], stopAfter: 1)
        #expect(accepted.result == .stopped(accepted: 1, skipped: 0))
        #expect(accepted.names == ["a.pkpass"])
    }

    @Test func sinkErrorsPropagate() {
        struct Boom: Error {}
        let zip = Data(ZipFixture.zip([file("a.pkpass")]))
        #expect(throws: Boom.self) {
            _ = try PassBundleReaderFactory.create().read(source: .bytes(zip)) { _ in throw Boom() }
        }
    }

    @Test func streamIsLeftOpen() {
        for name in ["a.pkpass", "../a.pkpass"] {
            let stream = ScriptedStream(ZipFixture.zip([file(name)]))
            _ = read(.stream(stream, sizeHintBytes: nil))
            #expect(stream.opened && !stream.closed)
        }
    }

    @Test func streamFailureIsSourceUnreadable() {
        let zip = ZipFixture.zip([file("a.pkpass"), Entry("b.pkpass", ZipFixture.noise(4096))])
        let first = read(.stream(ScriptedStream(zip, failAfter: 0), sizeHintBytes: nil))
        #expect(first.result == rejected(.sourceUnreadable))
        let later = read(.stream(ScriptedStream(zip, failAfter: 200), sizeHintBytes: nil))
        #expect(later.result == rejected(.sourceUnreadable, accepted: 1))
    }

    @Test func archiveCapFailsFastOnADeclaredSize() {
        let tooBig = rejected(.limitExceeded(limit: .archiveSize))
        let stream = ScriptedStream([])
        #expect(read(.stream(stream, sizeHintBytes: 1025), BundleConfig(maxArchiveBytes: 1024)).result == tooBig)
        #expect(!stream.opened && stream.pulled == 0)
        let zip = Data(ZipFixture.zip([Entry("a.pkpass", ZipFixture.noise(4096))]))
        #expect(read(.bytes(zip), BundleConfig(maxArchiveBytes: 64)).result == tooBig)
    }

    @Test func archiveCapIsEnforcedWhileStreaming() {
        let zip = ZipFixture.zip([file("a.pkpass"), Entry("b.pkpass", ZipFixture.noise(16_384))])
        let config = BundleConfig(maxArchiveBytes: Int64(zip.count) - 1024)
        let out = read(.stream(ScriptedStream(zip), sizeHintBytes: nil), config)
        #expect(out.result == rejected(.limitExceeded(limit: .archiveSize), accepted: 1))
        #expect(out.names == ["a.pkpass"])
    }

    @Test func descriptionsAndDumpsLeaveOutTheName() {
        for entry in read([file("secret.pkpass"), file("secret.txt")]).entries {
            var dumped = ""
            dump(entry, to: &dumped)
            for text in ["\(entry)", String(reflecting: entry), "\([entry])", dumped] {
                #expect(!text.contains("secret"))
            }
        }
    }

    @Test func innerPassIsHandedToTheParserUnchanged() {
        let passJson = ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())
        let inner = PkpassFixtures.unsignedArchive(payload: [passJson])
        let out = read([Entry("a.pkpass", inner, deflated: true)])
        let bytes = out.accepted["a.pkpass"]
        #expect(bytes == Data(inner))
        guard case .success = PassParserFactory.create().parse(source: .bytes(bytes ?? Data())) else {
            Issue.record("expected the inner pass to parse")
            return
        }
    }
}
