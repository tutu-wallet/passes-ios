#if os(macOS)
import CryptoKit
import Foundation
import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

/// Drawing a parsed pass stays within a CPU budget.
@Suite("Pass drawing", .serialized)
struct PassDrawingCostTests {
    @Test(arguments: [0x11241, 0x0903, 0x1F1E6] as [UInt32])
    @MainActor func oneValueDrawsWithinBudget(codePoint: UInt32) throws {
        let scalar = try #require(Unicode.Scalar(codePoint))
        let value = String(repeating: String(scalar), count: 8192 / scalar.utf16.count)
        let pass = try parsed(value: value, lane: "primaryFields", count: 1)
        let drawn = pass.resolveLocalizedStrings(preferred: PassLocale("en")).lookupOrSelf("v")
        #expect(drawn.unicodeScalars.count <= TextBounds.maxFlagRun)
        let start = threadCPUMilliseconds()
        draw(
            PassBack(
                pass: pass, onUrlIntent: { _ in }, onPhoneIntent: { _ in }, onEmailIntent: { _ in },
                telemetry: Quiet()))
        draw(PassFront(pass: pass, signatureStatus: .selfSigned, telemetry: Quiet()))
        let cpu = threadCPUMilliseconds() - start
        #expect(cpu < 3000, "cpu=\(cpu)ms")
    }

    /// Eight fields, four to a row, sharing one long Thai value.
    @Test @MainActor func aFullRowDrawsWithinBudget() throws {
        let letter = String(try #require(Unicode.Scalar(0x0E01)))
        let pass = try parsed(value: String(repeating: letter, count: 8125), lane: "secondaryFields", count: 8)
        let start = threadCPUMilliseconds()
        draw(PassFront(pass: pass, signatureStatus: .selfSigned, telemetry: Quiet()))
        let cpu = threadCPUMilliseconds() - start
        #expect(cpu < 3000, "cpu=\(cpu)ms")
    }

    @Test func cellsAreGivenTheLookedUpText() {
        let context = FieldValueContext(locale: PassLocale("en"), timeZone: .gmt, nowEpochMillis: 0)
        let found = FaceField(
            PassField(key: "k", label: "l", value: "v"),
            strings: LocalizedStrings(entries: ["l": "Label", "v": "Value"]), context: context, units: 128)
        #expect(found.label == "Label" && found.value == "Value")
    }

    @MainActor private func draw(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 390))
        host.frame = NSRect(x: 0, y: 0, width: 390, height: 800)
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()
    }

    /// An unsigned archive of `count` front fields and one back field, their value from the strings table.
    private func parsed(value: String, lane: String, count: Int) throws -> Pass {
        let fields = "[" + Array(repeating: #"{"key":"k","value":"v"}"#, count: count).joined(separator: ",") + "]"
        let json = """
            {"formatVersion":1,"serialNumber":"S","organizationName":"O","description":"D",
             "generic":{"\(lane)":\(fields),"backFields":[{"key":"k","value":"\(count == 1 ? "v" : "w")"}]}}
            """
        var files = [("pass.json", Data(json.utf8)), ("en.lproj/pass.strings", Data("\"v\"=\"\(value)\";".utf8))]
        let hashes = files.map { name, bytes in
            "\"\(name)\":\"" + Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined() + "\""
        }
        files.append(("manifest.json", Data(("{" + hashes.joined(separator: ",") + "}").utf8)))
        let result = PassParserFactory.create().parse(source: .bytes(storedZip(files)))
        guard case .success(let parsed) = result else { throw Refused() }
        return parsed.pass
    }

    private struct Refused: Error {}

    private func storedZip(_ files: [(String, Data)]) -> Data {
        func le(_ value: Int, _ width: Int) -> Data {
            Data((0..<width).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        var out = Data()
        var central = Data()
        for (name, bytes) in files {
            // Flags, method, time, date and checksum, then both sizes and the name length.
            let common = le(0, 12) + le(bytes.count, 4) + le(bytes.count, 4) + le(name.utf8.count, 2)
            central += Data([0x50, 0x4B, 1, 2]) + le(20, 2) + le(20, 2) + common
            central += le(0, 12) + le(out.count, 4) + Data(name.utf8)
            out += Data([0x50, 0x4B, 3, 4]) + le(20, 2) + common + le(0, 2)
            out += Data(name.utf8) + bytes
        }
        let end = Data([0x50, 0x4B, 5, 6]) + le(0, 4) + le(files.count, 2) + le(files.count, 2)
        return out + central + end + le(central.count, 4) + le(out.count, 4) + le(0, 2)
    }

    private struct Quiet: UiTelemetryGuard {
        func onPassRendered(type: PassType, signatureBand: SignatureBand) {}
        func onPassBackOpened(type: PassType) {}
        func onSecuritySheetShown(intentKind: SecurityIntentKind, type: PassType) {}
        func onSecuritySheetConfirmed(intentKind: SecurityIntentKind, type: PassType) {}
        func onSecuritySheetDismissed(intentKind: SecurityIntentKind, type: PassType) {}
        func onImageDecodeRejected(reason: ImageDecodeRejection) {}
        func onImportRejected(kind: ParseFailureKind) {}
        func onImportConfirmShown(type: PassType, signatureBand: SignatureBand) {}
        func onImportConfirmed(type: PassType, signatureBand: SignatureBand) {}
        func onImportDismissed(type: PassType, signatureBand: SignatureBand) {}
        func onBarcodeCreateGateShown(kind: BarcodeCreateKind) {}
        func onBarcodeCreateGateConfirmed(kind: BarcodeCreateKind) {}
        func onBarcodeCreateGateDismissed(kind: BarcodeCreateKind) {}
    }
}
#endif
