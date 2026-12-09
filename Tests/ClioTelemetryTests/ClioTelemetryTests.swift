import XCTest
@testable import ClioTelemetry

final class ClioTelemetryTests: XCTestCase {
    func testAllCatalogSensorsExistAndFormulasCompile() throws {
        XCTAssertEqual(SensorCatalog.allSensors.count, 122)

        // 50 byte'lık sentetik payload üzerinde tüm sensör formülleri hatasız değerlendirilmeli
        let dummyBytes = [UInt8](repeating: 0x3C, count: 52)
        for sensor in SensorCatalog.allSensors {
            XCTAssertNoThrow(
                try FormulaEvaluator.shared.evaluate(sensor.equation, bytes: dummyBytes),
                "Formül hata verdi: \(sensor.id) -> \(sensor.equation)"
            )
        }
    }

    func testEMM2134MultiFrameDecoding() throws {
        // 44 byte EMM 2134 payload: X/Y (23,24), AC/AD (28,29), AE/AF (30,31), AL/AM (37,38)
        var payload = [UInt8](repeating: 0, count: 44)
        // Akım = +15.0 A -> (15 + 200) / 0.01 = 21500 = 0x53FC
        payload[23] = 0x53; payload[24] = 0xFC
        // Uyku V = 12.60 V -> (12.60 - 11.5) / 0.001 = 1100 = 0x044C
        payload[28] = 0x04; payload[29] = 0x4C
        // Marş Min V = 10.50 V -> 10500 = 0x2904
        payload[30] = 0x29; payload[31] = 0x04
        // Alt Güç = 850 W = 0x0352
        payload[37] = 0x03; payload[38] = 0x52

        let amps = try FormulaEvaluator.shared.evaluate("(((X*256)+Y)*0.01)-200", bytes: payload)
        let sleepV = try FormulaEvaluator.shared.evaluate("(((AC*256)+AD)*0.001)+11.5", bytes: payload)
        let crankV = try FormulaEvaluator.shared.evaluate("((AE*256)+AF)*0.001", bytes: payload)
        let altW = try FormulaEvaluator.shared.evaluate("(AL*256)+AM", bytes: payload)

        XCTAssertEqual(amps, 15.0, accuracy: 0.01)
        XCTAssertEqual(sleepV, 12.60, accuracy: 0.01)
        XCTAssertEqual(crankV, 10.50, accuracy: 0.01)
        XCTAssertEqual(altW, 850.0, accuracy: 0.1)
    }

    func testSignedZFCAndBitMaskFormulas() throws {
        // Negatif 16-bit ZFC: -10.0 us -> raw = -25 -> 0xFFE7
        let zfc = try FormulaEvaluator.shared.evaluate("((SIGNED(A)*256)+B)*0.4", bytes: [0xFF, 0xE7])
        XCTAssertEqual(zfc, -10.0, accuracy: 0.05)

        // Airbag Kaza Bayrağı: Bit 5 (0x20) -> 1, diğer bitler 0xDF -> 0
        let crashOn = try FormulaEvaluator.shared.evaluate("(INT(A/32))-(INT(A/64)*2)", bytes: [0x20])
        let crashOff = try FormulaEvaluator.shared.evaluate("(INT(A/32))-(INT(A/64)*2)", bytes: [0xDF])
        XCTAssertEqual(crashOn, 1.0, accuracy: 0.001)
        XCTAssertEqual(crashOff, 0.0, accuracy: 0.001)

        // ABS KM maskesi: üst 4 bit maskelenir
        let absKm = try FormulaEvaluator.shared.evaluate(
            "(((A-(INT(A/16)*16))*16777216)+(B*65536)+(C*256)+D)*0.01",
            bytes: [0x20, 0xBE, 0x7A, 0x80]
        )
        XCTAssertEqual(absKm, 124832.0, accuracy: 0.1)
    }

    func testISOTPParserMultiFrameAndErrors() throws {
        let raw = "00E\n0:622037A0000080\n1:000085000090FF"
        let payload = try ISOTPParser.extractPayload(forPID: "222037", from: raw)
        XCTAssertEqual(payload.count, 11)
        XCTAssertEqual(payload[0], 0xA0)
        XCTAssertEqual(payload[3], 0x80)
        XCTAssertEqual(payload[6], 0x85)
        XCTAssertEqual(payload[9], 0x90)

        XCTAssertThrowsError(try ISOTPParser.extractPayload(forPID: "222037", from: "NO DATA"))
        XCTAssertThrowsError(try ISOTPParser.extractPayload(forPID: "222037", from: "7F2231"))
    }

    func testReadOnlyCommandGuard() {
        XCTAssertTrue(ELM327Session.isAllowedCommand("ATZ"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("ATSH7E0"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("22242C"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("2134"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("1902FF"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("03"))

        // Yazma / silme / reset / güvenlik komutları engellenmeli
        XCTAssertFalse(ELM327Session.isAllowedCommand("04"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("14FFFFFF"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("2E220100"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("3B078001"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("2701"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("1103"))
    }

    func testUDSDTCParser() throws {
        let entries = try ISOTPParser.parseUDSDTCs(from: "5902FF02990009", ecu: .ecm)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].code, "P0299")
        XCTAssertTrue(entries[0].statusFlags.contains(.testFailed))
        XCTAssertTrue(entries[0].statusFlags.contains(.confirmed))
    }

    func testTelemetryAnalyzerDetectsCriticalConditions() {
        let now = Date()
        let readings: [String: SensorReading] = [
            "ecm_dpf_regen_auth": SensorReading(sensorID: "ecm_dpf_regen_auth", value: 1, rawBytes: [1], timestamp: now),
            "ecm_dpf_temp": SensorReading(sensorID: "ecm_dpf_temp", value: 620, rawBytes: [], timestamp: now),
            "ecm_zfc_3": SensorReading(sensorID: "ecm_zfc_3", value: 68.0, rawBytes: [], timestamp: now),
            "emm_crank_min_v": SensorReading(sensorID: "emm_crank_min_v", value: 9.2, rawBytes: [], timestamp: now),
            "cluster_km": SensorReading(sensorID: "cluster_km", value: 120000, rawBytes: [], timestamp: now),
            "abs_km": SensorReading(sensorID: "abs_km", value: 135000, rawBytes: [], timestamp: now)
        ]

        let report = TelemetryAnalyzer.analyze(readings: readings)
        XCTAssertTrue(report.dpf.isRegenActive)
        XCTAssertEqual(report.injectors.severity, .critical)
        XCTAssertEqual(report.battery.crankSeverity, .critical)
        XCTAssertEqual(report.expertise.severity, .critical)
        XCTAssertTrue(report.overallScore < 85)
    }
}
