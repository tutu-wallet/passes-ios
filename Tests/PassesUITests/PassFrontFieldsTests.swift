import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

/// Which of a pass's front fields `PassFront` draws, by style.
@Suite("Pass front fields")
@MainActor struct PassFrontFieldsTests {
    private static let extra = [PassField(key: "x", label: "SEAT", value: "12 F")]

    @Test(arguments: PassType.allCases)
    func everyStyleDrawsEveryRow(type: PassType) throws {
        let plain = try height(type, fields())
        // A header field sits beside the logo slot, so it need not add height.
        let bare = try image(type, fields())
        #expect(try image(type, fields(header: Self.extra)) != bare)
        #expect(try height(type, fields(primary: Self.extra)) > plain)
        #expect(try height(type, fields(secondary: Self.extra)) > plain)
        #expect(try height(type, fields(auxiliary: Self.extra)) > plain)
    }

    @Test(arguments: PassType.allCases)
    func auxiliaryFieldsHaveARowOfTheirOwn(type: PassType) throws {
        let secondary = try height(type, fields(secondary: Self.extra))
        #expect(try height(type, fields(secondary: Self.extra, auxiliary: Self.extra)) > secondary)
    }

    private func fields(
        header: [PassField] = [], primary: [PassField] = [], secondary: [PassField] = [],
        auxiliary: [PassField] = []
    ) -> PassFields {
        PassFields(header: header, primary: primary, secondary: secondary, auxiliary: auxiliary)
    }

    private func height(_ type: PassType, _ fields: PassFields) throws -> Int {
        try image(type, fields).height
    }

    private func image(_ type: PassType, _ fields: PassFields) throws -> FaceShot {
        let pass = Pass(
            type: type, serialNumber: "S", description: "D", organizationName: "O", expirationDate: nil,
            voided: false, colors: PassColors(),
            frontFields: fields, backFields: [], barcode: nil, images: [:], locales: [:])
        let front = PassFront(pass: pass, signatureStatus: .unsigned, telemetry: NoopUiTelemetryGuard())
        return try pixels(front)
    }
}
