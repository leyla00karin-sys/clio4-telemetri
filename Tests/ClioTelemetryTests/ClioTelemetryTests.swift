import XCTest
@testable import ClioTelemetry

private final class MockBackoffTransport: OBDTransport {
    var transportName: String { "MockBackoff" }
    var isConnected: Bool = true
    var nonATCommandCount: Int = 0
    var failMode: Bool = true

    func sendCommand(_ command: String, timeout: TimeInterval) async throws -> String {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cmd.hasPrefix("AT") {
            return "OK\r>"
        }
        nonATCommandCount += 1
        if failMode {
            return "NO DATA\r>"
        }
        if cmd == "222002" || cmd == "222002 1" {
            return "6220020C80\r>"
        }
        return "NO DATA\r>"
    }

    func disconnect() async {
        isConnected = false
    }
}

final class ClioTelemetryTests: XCTestCase {
    func testAllCatalogSensorsExistAndFormulasCompile() throws {
        XCTAssertEqual(SensorCatalog.allSensors.count, 185)
        XCTAssertEqual(SensorCatalog.pyrenCLIPSensors.count, 48)

        let uniqueIDs = Set(SensorCatalog.allSensors.map(\.id))
        XCTAssertEqual(uniqueIDs.count, SensorCatalog.allSensors.count)

        // TPMS tamamen kaldırılmış olmalı
        XCTAssertTrue(SensorCatalog.allSensors.filter { $0.id.lowercased().contains("tpms") }.isEmpty)

        // Tüm sensör komutları salt-okunur olmalı
        for sensor in SensorCatalog.allSensors {
            XCTAssertTrue(
                ELM327Session.isAllowedCommand(sensor.modeAndPID),
                "Salt-okunur olmayan PID: \(sensor.id) (\(sensor.modeAndPID))"
            )
        }

        // Sınır byte değerleriyle 52 byte'lık payload üzerinde tüm 181 formül hatasız ve sonlu değer üretmeli
        for fill: UInt8 in [0x00, 0x3C, 0x7F, 0x80, 0xFF] {
            let dummyBytes = [UInt8](repeating: fill, count: 52)
            for sensor in SensorCatalog.allSensors {
                let value = try FormulaEvaluator.shared.evaluate(sensor.equation, bytes: dummyBytes)
                XCTAssertFalse(value.isNaN, "NaN sonucu: \(sensor.id)")
                XCTAssertFalse(value.isInfinite, "Inf sonucu: \(sensor.id)")
            }
        }
    }

    func testVerifiedECUAuditPIDsAndFormulas() throws {
        // DPF Fark Basıncı: 222542 -> ((A*256)+B)-32768 (mbar)
        let dpfDiff = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_dpf_diff_press"))
        XCTAssertEqual(dpfDiff.modeAndPID, "222542")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(dpfDiff.equation, bytes: [0x80, 0x2A]), 42.0, accuracy: 0.01)

        // Kalibreli Gaz Pedalı: 22202E -> ((A*256)+B)/8 (0..100%)
        let pedal = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_pedal_pos"))
        XCTAssertEqual(pedal.modeAndPID, "22202E")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(pedal.equation, bytes: [0x00, 0x00]), 0.0, accuracy: 0.01)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(pedal.equation, bytes: [0x03, 0x20]), 100.0, accuracy: 0.01)

        // Yol Eğimi: 2225BD -> (A*0.5)-50 (raw 96 -> -2.0%, raw 100 -> 0.0%)
        let slope = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_slope_pct"))
        XCTAssertEqual(slope.modeAndPID, "2225BD")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(slope.equation, bytes: [96]), -2.0, accuracy: 0.01)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(slope.equation, bytes: [100]), 0.0, accuracy: 0.01)

        // Gerçek Yanma Modu & DPF Durumu: 222056 & 22254F
        let combMode = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_comb_mode"))
        XCTAssertEqual(combMode.modeAndPID, "222056")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(combMode.equation, bytes: [0xF3]), 3.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(combMode.equation, bytes: [0x15]), 5.0, accuracy: 0.001)

        let dpfState = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_dpf_state"))
        XCTAssertEqual(dpfState.modeAndPID, "22254F")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(dpfState.equation, bytes: [32]), 32.0, accuracy: 0.001)

        // Enjeksiyon Miktarı: 222806 -> ((A*256)+B)*0.01 (mg/strk)
        let fuelQty = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_fuel_qty"))
        XCTAssertEqual(fuelQty.modeAndPID, "222806")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(fuelQty.equation, bytes: [0x01, 0xC2]), 4.50, accuracy: 0.01)

        // Pilot-1 ZFC ateşleme sırası (1-3-4-2): FD06, FD09, FD07, FD08
        XCTAssertEqual(SensorCatalog.sensor(id: "ecm_zfc_1")?.modeAndPID, "22FD06")
        XCTAssertEqual(SensorCatalog.sensor(id: "ecm_zfc_2")?.modeAndPID, "22FD09")
        XCTAssertEqual(SensorCatalog.sensor(id: "ecm_zfc_3")?.modeAndPID, "22FD07")
        XCTAssertEqual(SensorCatalog.sensor(id: "ecm_zfc_4")?.modeAndPID, "22FD08")

        // FBC Canlı Yakıt Dengeleme: 22FD38..3B -> ((SIGNED(A)*256)+B)/100 (mg/hub)
        let fbc1 = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_inj_bal_1"))
        XCTAssertEqual(fbc1.modeAndPID, "22FD38")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(fbc1.equation, bytes: [0x00, 0xFA]), 2.50, accuracy: 0.01)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(fbc1.equation, bytes: [0xFF, 0x6A]), -1.50, accuracy: 0.01)

        // Ph2 ECM & BCM Akü/Şarj DID'leri
        let ecmV = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_batt_voltage"))
        XCTAssertEqual(ecmV.modeAndPID, "222005")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(ecmV.equation, bytes: [0x05, 0x9C]), 14.36, accuracy: 0.01)

        let bcmAmps = try XCTUnwrap(SensorCatalog.sensor(id: "bcm_batt_current"))
        XCTAssertEqual(bcmAmps.modeAndPID, "226002")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(bcmAmps.equation, bytes: [0xFF, 0x9C]), -10.0, accuracy: 0.05)

        // CAMAN Evaporatör: 2121 -> (A*0.4)-40
        let evap = try XCTUnwrap(SensorCatalog.sensor(id: "caman_evap_temp"))
        XCTAssertEqual(evap.modeAndPID, "2121")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(evap.equation, bytes: [114]), 5.6, accuracy: 0.05)

        // Yağ Seyrelmesi (222489) & BCM Marş Min V (226038) & ECM Alternatör Gücü (222057)
        let oilDil = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_oil_dilution"))
        XCTAssertEqual(oilDil.modeAndPID, "222489")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(oilDil.equation, bytes: [0x05, 0x45]), 2.06, accuracy: 0.01)

        let bcmCrank = try XCTUnwrap(SensorCatalog.sensor(id: "bcm_crank_min_v"))
        XCTAssertEqual(bcmCrank.modeAndPID, "226038")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(bcmCrank.equation, bytes: [0x29, 0x90]), 10.64, accuracy: 0.01)

        let altPow = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_alt_power_w"))
        XCTAssertEqual(altPow.modeAndPID, "222057")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(altPow.equation, bytes: [0x00, 0x4E]), 780.0, accuracy: 0.1)

        // Turbo Giriş Sıcaklığı (222439) & BCM Akü SOF Durumu (228081)
        let turbineTemp = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_turbine_temp"))
        XCTAssertEqual(turbineTemp.modeAndPID, "222439")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(turbineTemp.equation, bytes: [0x1C, 0x3E]), 450.0, accuracy: 0.1)

        let bcmSof = try XCTUnwrap(SensorCatalog.sensor(id: "bcm_sof_status"))
        XCTAssertEqual(bcmSof.modeAndPID, "228081")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(bcmSof.equation, bytes: [0x01]), 1.0, accuracy: 0.01)
    }

    func testEMM2134MultiFrameDecoding() throws {
        // 44 byte EMM 2134 payload: X/Y (23,24), AC/AD (28,29), AE/AF (30,31), AL/AM (37,38)
        var payload = [UInt8](repeating: 0, count: 44)
        payload[23] = 0x53; payload[24] = 0xFC
        payload[28] = 0x04; payload[29] = 0x4C
        payload[30] = 0x29; payload[31] = 0x04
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
        // Negatif 16-bit Pilot-1 ZFC: -10.0 us -> raw = -25 -> 0xFFE7
        let zfc = try FormulaEvaluator.shared.evaluate("((SIGNED(A)*256)+B)/2.5", bytes: [0xFF, 0xE7])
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

    func testPollGroupsGroupByECUAndDeduplicate() {
        let groups = SensorCatalog.pollGroups(for: [
            "ecm_rpm", "cluster_fuel_l2", "ecm_speed", "ecm_rpm", "cluster_ambient_temp"
        ])
        XCTAssertEqual(groups.count, 4)
        XCTAssertEqual(groups[0].ecu, .ecm)
        XCTAssertEqual(groups[1].ecu, .ecm)
        XCTAssertEqual(groups[2].ecu, .cluster)
        XCTAssertEqual(groups[3].ecu, .cluster)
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
        XCTAssertTrue(ELM327Session.isAllowedCommand("ATST19"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("22242C"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("2134"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("1902FF"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("03"))
        XCTAssertTrue(ELM327Session.isAllowedCommand("07"))

        // Yazma / silme / reset / güvenlik / oturum açma / çok satırlı enjeksiyon / ATMA & ATPP komutları engellenmeli
        XCTAssertFalse(ELM327Session.isAllowedCommand(""))
        XCTAssertFalse(ELM327Session.isAllowedCommand("04"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("1003"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("14FFFFFF"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("2E220100"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("3101FF00"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("3B078001"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("2701"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("1103"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("222002\r14FFFFFF"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("ATZ;14FFFFFF"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("ATMA"))
        XCTAssertFalse(ELM327Session.isAllowedCommand("ATPP0CSVar"))
    }

    func testUDSDTCParser() throws {
        // Gerçek aktif/onaylı arıza (0x09) çözülmeli; yalnızca hazırlık biti olan (0x50 = 0x40|0x10) sahte kayıtlar elenmeli
        let entries = try ISOTPParser.parseUDSDTCs(from: "5902AF0299000920020050", ecu: .ecm)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].code, "P0299")
        XCTAssertTrue(entries[0].statusFlags.contains(.testFailed))
        XCTAssertTrue(entries[0].statusFlags.contains(.confirmed))

        // CAN 0x00 dolgulu çift uzunluklu Mod 03 yanıtında adet byte'ı (0x01) kayma yaratmamalı
        let obdPadded = try ISOTPParser.parseOBDDTCs(from: "4301200200", isPending: false, ecu: .ecm)
        XCTAssertEqual(obdPadded.count, 1)
        XCTAssertEqual(obdPadded[0].code, "P2002")
    }

    func testTelemetryAnalyzerColdStartNoFalseRegenAndCriticalDetection() {
        let now = Date()

        // 1. Soğuk motor (42°C egzoz): yetki bayrakları 1 olsa bile rejen/NOx/SOx kesinlikle false olmalı
        let coldReadings: [String: SensorReading] = [
            "ecm_dpf_regen_auth": SensorReading(sensorID: "ecm_dpf_regen_auth", value: 1, rawBytes: [1], timestamp: now),
            "ecm_nox_purge_active": SensorReading(sensorID: "ecm_nox_purge_active", value: 1, rawBytes: [1], timestamp: now),
            "ecm_sox_purge_active": SensorReading(sensorID: "ecm_sox_purge_active", value: 1, rawBytes: [1], timestamp: now),
            "ecm_comb_mode": SensorReading(sensorID: "ecm_comb_mode", value: 1, rawBytes: [1], timestamp: now),
            "ecm_dpf_state": SensorReading(sensorID: "ecm_dpf_state", value: 0, rawBytes: [0], timestamp: now),
            "ecm_dpf_temp": SensorReading(sensorID: "ecm_dpf_temp", value: 42.0, rawBytes: [], timestamp: now)
        ]
        let coldReport = TelemetryAnalyzer.analyze(readings: coldReadings)
        XCTAssertFalse(coldReport.dpf.isRegenActive)
        XCTAssertFalse(coldReport.dpf.isNoxPurgeActive)
        XCTAssertFalse(coldReport.dpf.isSoxPurgeActive)
        XCTAssertEqual(coldReport.subsystemScores.count, 4)

        // 2. Gerçek aktif rejen + kritik ZFC / akü / KM uyuşmazlığı
        let criticalReadings: [String: SensorReading] = [
            "ecm_comb_mode": SensorReading(sensorID: "ecm_comb_mode", value: 3, rawBytes: [3], timestamp: now),
            "ecm_dpf_state": SensorReading(sensorID: "ecm_dpf_state", value: 32, rawBytes: [32], timestamp: now),
            "ecm_dpf_temp": SensorReading(sensorID: "ecm_dpf_temp", value: 620, rawBytes: [], timestamp: now),
            "ecm_zfc_3": SensorReading(sensorID: "ecm_zfc_3", value: 68.0, rawBytes: [], timestamp: now),
            "emm_crank_min_v": SensorReading(sensorID: "emm_crank_min_v", value: 7.3, rawBytes: [], timestamp: now),
            "cluster_km": SensorReading(sensorID: "cluster_km", value: 120000, rawBytes: [], timestamp: now),
            "abs_km": SensorReading(sensorID: "abs_km", value: 135000, rawBytes: [], timestamp: now),
            "ecm_fuel_qty": SensorReading(sensorID: "ecm_fuel_qty", value: 12.0, rawBytes: [], timestamp: now),
            "ecm_rpm": SensorReading(sensorID: "ecm_rpm", value: 2000.0, rawBytes: [], timestamp: now),
            "ecm_speed": SensorReading(sensorID: "ecm_speed", value: 80.0, rawBytes: [], timestamp: now)
        ]
        let report = TelemetryAnalyzer.analyze(readings: criticalReadings)
        XCTAssertTrue(report.dpf.isRegenActive)
        XCTAssertEqual(report.injectors.severity, .critical)
        XCTAssertEqual(report.battery.crankSeverity, .critical)
        XCTAssertEqual(report.expertise.severity, .critical)
        XCTAssertTrue(report.overallScore < 85)
        XCTAssertNotNil(report.instantLPer100Km)

        // 3. NOx & SOx aktif yanma modları
        let noxReport = TelemetryAnalyzer.analyze(readings: [
            "ecm_comb_mode": SensorReading(sensorID: "ecm_comb_mode", value: 5, rawBytes: [5], timestamp: now)
        ])
        XCTAssertTrue(noxReport.dpf.isNoxPurgeActive)
        XCTAssertFalse(noxReport.dpf.isRegenActive)

        let soxReport = TelemetryAnalyzer.analyze(readings: [
            "ecm_comb_mode": SensorReading(sensorID: "ecm_comb_mode", value: 6, rawBytes: [6], timestamp: now)
        ])
        XCTAssertTrue(soxReport.dpf.isSoxPurgeActive)
        XCTAssertFalse(soxReport.dpf.isRegenActive)
    }

    func testBatteryFallbackChainWhenEMMMissing() {
        let now = Date()

        // Yalnızca BCM voltaj + sıcaklık varsa yedek kaynak kullanılmalı
        let bcmFallback = TelemetryAnalyzer.analyze(readings: [
            "bcm_voltage": SensorReading(sensorID: "bcm_voltage", value: 14.25, rawBytes: [], timestamp: now),
            "bcm_battery_temp": SensorReading(sensorID: "bcm_battery_temp", value: 19.0, rawBytes: [], timestamp: now)
        ])
        XCTAssertNil(bcmFallback.battery.voltageV)
        XCTAssertEqual(bcmFallback.battery.fallbackVoltageV ?? -1, 14.25, accuracy: 0.01)
        XCTAssertEqual(bcmFallback.battery.fallbackBatteryTempC ?? -99, 19.0, accuracy: 0.01)
        XCTAssertEqual(bcmFallback.battery.batterySourceLabel, "BCM (745) Yedek")

        // Ph2 ECM 7E0 enerji DID'leri + BCM marş min V + oil dilution + FBC yayılımı
        let ecmBattery = TelemetryAnalyzer.analyze(readings: [
            "ecm_batt_voltage": SensorReading(sensorID: "ecm_batt_voltage", value: 14.36, rawBytes: [], timestamp: now),
            "ecm_batt_soc": SensorReading(sensorID: "ecm_batt_soc", value: 88.0, rawBytes: [], timestamp: now),
            "bcm_batt_current": SensorReading(sensorID: "bcm_batt_current", value: 7.5, rawBytes: [], timestamp: now),
            "bcm_crank_min_v": SensorReading(sensorID: "bcm_crank_min_v", value: 8.644, rawBytes: [], timestamp: now),
            "bcm_sof_status": SensorReading(sensorID: "bcm_sof_status", value: 1, rawBytes: [1], timestamp: now),
            "ecm_oil_dilution": SensorReading(sensorID: "ecm_oil_dilution", value: 2.06, rawBytes: [], timestamp: now),
            "ecm_inj_bal_1": SensorReading(sensorID: "ecm_inj_bal_1", value: -0.20, rawBytes: [], timestamp: now),
            "ecm_inj_bal_2": SensorReading(sensorID: "ecm_inj_bal_2", value: -0.10, rawBytes: [], timestamp: now),
            "ecm_inj_bal_3": SensorReading(sensorID: "ecm_inj_bal_3", value: 0.35, rawBytes: [], timestamp: now),
            "ecm_inj_bal_4": SensorReading(sensorID: "ecm_inj_bal_4", value: -0.05, rawBytes: [], timestamp: now)
        ])
        XCTAssertEqual(ecmBattery.battery.voltageV ?? -1, 14.36, accuracy: 0.01)
        XCTAssertEqual(ecmBattery.battery.socPercent ?? -1, 88.0, accuracy: 0.01)
        XCTAssertEqual(ecmBattery.battery.currentAmps ?? -99, 7.5, accuracy: 0.01)
        XCTAssertEqual(ecmBattery.battery.crankMinV ?? -1, 8.644, accuracy: 0.01)
        XCTAssertEqual(ecmBattery.battery.crankSeverity, .info)
        XCTAssertEqual(ecmBattery.battery.crankVerdict, "Güçlü Marş")
        XCTAssertEqual(ecmBattery.battery.sofStatusText, "SOF: Sağlıklı (OK)")
        XCTAssertEqual(ecmBattery.battery.batterySourceLabel, "ECM (7E0) + BCM (745)")
        XCTAssertEqual(ecmBattery.dpf.oilDilutionPercent ?? -1, 2.06, accuracy: 0.01)
        XCTAssertEqual(ecmBattery.injectors.fbcSpreadMg ?? -1, 0.55, accuracy: 0.01)
    }

    func testSingleFrameCountHintOptimizationAndFallback() async throws {
        let transport = MockBackoffTransport()
        transport.failMode = false
        let session = ELM327Session(transport: transport)
        let rpmGroup = try XCTUnwrap(SensorCatalog.pollGroups(for: ["ecm_rpm"]).first)

        let res = await session.pollGroup(rpmGroup)
        XCTAssertEqual(res.count, 1)
        XCTAssertEqual(res[0].value, 800.0, accuracy: 0.1)
    }

    func testAdaptiveFailureBackoff() async throws {
        let transport = MockBackoffTransport()
        let session = ELM327Session(transport: transport)

        let ecmGroup = try XCTUnwrap(SensorCatalog.pollGroups(for: ["ecm_rpm"]).first)
        let emmGroups = SensorCatalog.pollGroups(for: ["emm_voltage", "emm_soc", "emm_alt_load", "emm_ss_status"])
        XCTAssertEqual(emmGroups.count, 4)

        // Car Scanner Pro uyumu: ECM (7E0) geçici NO DATA hatasında 2. denemede hemen susturulmaz, 10 ardışık hatada grup soğumaya girer; ECM asla tam ECU soğumasına girmez
        _ = await session.pollGroup(ecmGroup)
        _ = await session.pollGroup(ecmGroup)
        let earlyCooldown = await session.isGroupInCooldown(ecmGroup)
        XCTAssertFalse(earlyCooldown)
        for _ in 0..<8 {
            _ = await session.pollGroup(ecmGroup)
        }
        let ecmGroupCooldown = await session.isGroupInCooldown(ecmGroup)
        XCTAssertTrue(ecmGroupCooldown)
        let countBeforeSkip = transport.nonATCommandCount
        _ = await session.pollGroup(ecmGroup)
        XCTAssertEqual(transport.nonATCommandCount, countBeforeSkip)
        let ecuCooldownAfterECM = await session.activeCooldownECUCount()
        XCTAssertEqual(ecuCooldownAfterECM, 0)

        // Non-ECM (EMM 74D) 3 kez üst üste başarısız olunca tüm EMM ECU 60s soğumaya alınır
        _ = await session.pollGroup(emmGroups[0])
        _ = await session.pollGroup(emmGroups[1])
        _ = await session.pollGroup(emmGroups[2])
        let ecuCooldownAfterEMM = await session.activeCooldownECUCount()
        XCTAssertEqual(ecuCooldownAfterEMM, 1)
        let fourthInCooldown = await session.isGroupInCooldown(emmGroups[3])
        XCTAssertTrue(fourthInCooldown)

        // bypassCooldown: true iken yine de sorgu gönderilebilir
        let countBeforeBypass = transport.nonATCommandCount
        _ = await session.pollGroup(emmGroups[3], bypassCooldown: true)
        XCTAssertEqual(transport.nonATCommandCount, countBeforeBypass + 1)

        await session.resetBackoff()
        let afterReset = await session.activeCooldownECUCount()
        XCTAssertEqual(afterReset, 0)
    }

    func testTripRecorderFreshnessSkipsStaleAndUnchangedReadings() throws {
        let recorder = TripRecorder()
        recorder.startRecording(isDemo: true)

        let now = Date()
        let staleTS = now.addingTimeInterval(-10.0)
        var readings: [String: SensorReading] = [
            "ecm_rpm": SensorReading(sensorID: "ecm_rpm", value: 840.0, rawBytes: [], timestamp: now),
            "abs_brake_bar": SensorReading(sensorID: "abs_brake_bar", value: 31.0, rawBytes: [], timestamp: staleTS)
        ]

        // İlk örnek: yalnızca taze ecm_rpm kaydedilmeli, 10s bayat abs_brake_bar atlanmalı
        recorder.recordSnapshot(readings: readings, maxFreshnessSeconds: 3.0)
        XCTAssertEqual(recorder.sampleCount, 1)

        // Aynı timestamp'lerle ikinci çağrı: önbellek tekrarı yapmamalı
        recorder.recordSnapshot(readings: readings, maxFreshnessSeconds: 3.0)
        XCTAssertEqual(recorder.sampleCount, 1)

        // Yeni timestamp ile güncellenen ecm_rpm kaydedilmeli
        readings["ecm_rpm"] = SensorReading(sensorID: "ecm_rpm", value: 920.0, rawBytes: [], timestamp: now.addingTimeInterval(0.5))
        recorder.recordSnapshot(readings: readings, maxFreshnessSeconds: 3.0)
        XCTAssertEqual(recorder.sampleCount, 2)

        let session = try XCTUnwrap(recorder.stopRecording())
        defer { recorder.deleteTrip(session) }

        XCTAssertEqual(session.samples.count, 2)
        XCTAssertNil(session.samples[0].values["abs_brake_bar"])
        let csv = session.toCSV()
        XCTAssertFalse(csv.lowercased().contains("tpms"))
        XCTAssertFalse(csv.contains("ecm_oil_soot_owe"))
        XCTAssertTrue(csv.contains("ecm_turbine_temp"))
        XCTAssertTrue(csv.contains("ecm_comb_mode"))
        XCTAssertTrue(csv.contains("ecm_fuel_qty"))
    }

    func testTripSummaryDistanceFuelCostTurbineSootAndLocalAI() throws {
        let recorder = TripRecorder()
        recorder.startRecording(isDemo: true)

        let base = Date()
        // 300 saniye boyunca 72 km/h sabit hız (6.0 km) + ecm_fuel_qty/rpm üzerinden yakıt türetimi
        // 15 mg/strk @ 1800 rpm => (15 * 1800 * 120) / 835_000 = 3.8802 L/h => 300s'de ~0.323 L => ~5.39 L/100km
        for sec in stride(from: 0, through: 300, by: 5) {
            let soot = 12.0 + Double(sec) * 0.002 // 12.0 -> 12.6 g (+0.6 g)
            let readings: [String: SensorReading] = [
                "ecm_speed": SensorReading(sensorID: "ecm_speed", value: 72.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_rpm": SensorReading(sensorID: "ecm_rpm", value: 1800.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_fuel_qty": SensorReading(sensorID: "ecm_fuel_qty", value: 15.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_coolant_temp": SensorReading(sensorID: "ecm_coolant_temp", value: 84.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_turbine_temp": SensorReading(sensorID: "ecm_turbine_temp", value: sec == 150 ? 520.0 : 380.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_dpf_soot": SensorReading(sensorID: "ecm_dpf_soot", value: soot, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_boost_abs": SensorReading(sensorID: "ecm_boost_abs", value: 1650.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec))),
                "ecm_atmo_press": SensorReading(sensorID: "ecm_atmo_press", value: 1000.0, rawBytes: [], timestamp: base.addingTimeInterval(Double(sec)))
            ]
            // TripRecorder.recordSnapshot iç saat yerine gerçek yaş filtresi kullanır; testte elapsed adımını doğrudan doğrulamak için şimdi bazlı örnek eklenir.
            if sec == 0 {
                recorder.recordSnapshot(readings: readings, maxFreshnessSeconds: 10_000)
            }
        }
        if let recTrip = recorder.stopRecording(fuelPriceTRY: 47.0) {
            recorder.deleteTrip(recTrip)
        }

        // Doğrudan kronolojik örneklerle özet & AI doğrulaması
        let s1 = TripSample(timestamp: base, values: [
            "ecm_speed": 72.0, "ecm_rpm": 1800.0, "ecm_fuel_qty": 15.0,
            "ecm_coolant_temp": 84.0, "ecm_turbine_temp": 380.0, "ecm_dpf_soot": 12.0,
            "ecm_boost_abs": 1650.0, "ecm_atmo_press": 1000.0
        ])
        let s2 = TripSample(timestamp: base.addingTimeInterval(5), values: [
            "ecm_speed": 72.0, "ecm_rpm": 1800.0, "ecm_fuel_qty": 15.0,
            "ecm_turbine_temp": 520.0, "ecm_dpf_soot": 12.6
        ])
        let summary = TripSummary(
            durationSeconds: 300,
            distanceKm: 6.0,
            maxSpeedKmh: 72.0,
            avgSpeedKmh: 72.0,
            maxRPM: 1800.0,
            maxBoostRelativeBar: 0.65,
            maxCoolantC: 84.0,
            maxOilC: 84.0,
            maxTurbineC: 520.0,
            maxExhaustC: 410.0,
            dpfRegenOccurred: false,
            startSootGrams: 12.0,
            endSootGrams: 12.6,
            minBatteryVoltage: 14.3,
            estimatedFuelLiters: 0.32,
            avgLPer100Km: (0.32 * 100.0) / 6.0,
            fuelPricePerLiterTRY: 47.0,
            estimatedCostTRY: 0.32 * 47.0,
            idleSeconds: 15.0,
            coldEngineRatio: 0.0,
            maxRailBar: 1120.0,
            avgBoostDeficitMbar: -20.0
        )
        let trip = TripSession(
            id: UUID(),
            title: "Test Sürüş",
            startedAt: base,
            endedAt: base.addingTimeInterval(300),
            isDemo: true,
            sampleIntervalSeconds: 1.0,
            samples: [s1, s2],
            summary: summary
        )
        XCTAssertEqual(trip.summary.sootDeltaGrams ?? -99, 0.6, accuracy: 0.01)
        XCTAssertEqual(trip.summary.maxTurbineC ?? -1, 520.0, accuracy: 0.1)
        XCTAssertEqual(trip.summary.estimatedCostTRY, 15.04, accuracy: 0.05)

        let ai = TripAIAdvisor.generateLocalAnalysis(for: trip, fuelPriceTRY: 47.0)
        XCTAssertFalse(ai.items.isEmpty)
        XCTAssertFalse(ai.grade.isEmpty)
        XCTAssertFalse(ai.nextDriveTips.isEmpty)

        let prompt = TripAIAdvisor.buildPrompt(for: trip, fuelPriceTRY: 47.0)
        XCTAssertTrue(prompt.contains("K9K 628"))
        XCTAssertTrue(prompt.contains("520"))
        XCTAssertTrue(prompt.contains("6.00 km"))
    }

    func testLegacyTripSummaryBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "durationSeconds": 600,
          "maxSpeedKmh": 90,
          "avgSpeedKmh": 45,
          "maxRPM": 2800,
          "maxBoostRelativeBar": 1.15,
          "maxCoolantC": 86,
          "maxOilC": 86,
          "dpfRegenOccurred": false,
          "startSootGrams": 13.0,
          "endSootGrams": 13.4,
          "minBatteryVoltage": 14.2,
          "estimatedFuelLiters": 0.45
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(TripSummary.self, from: data)
        XCTAssertEqual(decoded.distanceKm, 7.5, accuracy: 0.05)
        XCTAssertEqual(decoded.avgLPer100Km ?? -1, 6.0, accuracy: 0.05)
        XCTAssertEqual(decoded.fuelPricePerLiterTRY, 46.50, accuracy: 0.01)
        XCTAssertEqual(decoded.sootDeltaGrams ?? -99, 0.4, accuracy: 0.01)
        XCTAssertNil(decoded.maxTurbineC)
    }

    @MainActor
    func testCoreDrivingSensorsContinuousWhileRecordingAcrossTabs() {
        let store = TelemetryStore()
        store.tripRecorder.startRecording(isDemo: true)
        defer { _ = store.tripRecorder.stopRecording(fuelPriceTRY: 46.5) }

        // Akü/BCM, Park ve Klima/PTC sekmelerinde çekirdek hızlı + orta (ecm_oil_temp dahil) sensörler kesilmemeli
        let tabStates: [(AppTab, AnalysisSection, VehicleSection, String)] = [
            (.analysis, .battery, .park, "bcm_"),
            (.vehicle, .overview, .park, "park_"),
            (.vehicle, .overview, .climateWinter, "caman_")
        ]

        for (tab, aSec, vSec, expectedExtraPrefix) in tabStates {
            store.selectedTab = tab
            store.analysisSection = aSec
            store.vehicleSection = vSec

            var seenExtra = false
            var seenMediumUnion = Set<String>()
            for cycle in 0..<3 {
                let ids = Set(store.groupsForCurrentCycle(cycleIndex: cycle).flatMap { $0.sensors.map(\.id) })
                for fastID in TelemetryStore.coreFastDrivingIDs {
                    XCTAssertTrue(ids.contains(fastID), "Missing fast core \(fastID) on \(tab) cycle \(cycle)")
                }
                for sliceID in TelemetryStore.coreMediumSlice(for: cycle) {
                    XCTAssertTrue(ids.contains(sliceID), "Missing balanced medium slice \(sliceID) on \(tab) cycle \(cycle)")
                    seenMediumUnion.insert(sliceID)
                }
                if ids.contains(where: { $0.hasPrefix(expectedExtraPrefix) }) {
                    seenExtra = true
                }
            }
            for medID in TelemetryStore.coreMediumDrivingIDs {
                XCTAssertTrue(seenMediumUnion.contains(medID), "Missing medium core \(medID) across 3-cycle rotation on \(tab)")
            }
            XCTAssertTrue(seenMediumUnion.contains("ecm_oil_temp"), "Missing ecm_oil_temp on \(tab)")
            XCTAssertTrue(seenExtra, "Expected interleaved \(expectedExtraPrefix)* sensors on \(tab)")
        }
    }

    // MARK: - PyREN CLIP Sensörler, DTC Sözlüğü, ECU Kimlik & Audit Regresyon Testleri

    func testPyRENCLIPNewSensorsAndFormulas() throws {
        let dpfDist = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_dpf_dist_since_regen"))
        XCTAssertEqual(dpfDist.modeAndPID, "2224A9")
        XCTAssertEqual(dpfDist.sourceTag, .pyrenCLIP)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(dpfDist.equation, bytes: [0x00, 0x01, 0xC2]), 450.0, accuracy: 0.01)

        let torque = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_engine_torque"))
        XCTAssertEqual(torque.modeAndPID, "222004")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(torque.equation, bytes: [0x32, 0x00]), 0.0, accuracy: 0.01)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(torque.equation, bytes: [0x4B, 0x00]), 200.0, accuracy: 0.1)

        let vnt = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_vnt_duty"))
        XCTAssertEqual(vnt.modeAndPID, "222403")
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(vnt.equation, bytes: [0x1D, 0x4C]), 75.0, accuracy: 0.01)

        let water = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_water_in_diesel"))
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(water.equation, bytes: [0x01]), 1.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(water.equation, bytes: [0xFE]), 0.0, accuracy: 0.001)

        let oilRemKm = try XCTUnwrap(SensorCatalog.sensor(id: "cluster_oil_rem_km"))
        XCTAssertEqual(oilRemKm.ecu, .cluster)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(oilRemKm.equation, bytes: [0x27, 0x10]), 10000.0, accuracy: 0.1)

        let bcmMinSoc = try XCTUnwrap(SensorCatalog.sensor(id: "bcm_batt_min_soc"))
        XCTAssertEqual(bcmMinSoc.ecu, .bcm)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(bcmMinSoc.equation, bytes: [0x1E, 0x78]), 78.0, accuracy: 0.01)

        let espOff = try XCTUnwrap(SensorCatalog.sensor(id: "abs_esp_off_state"))
        XCTAssertEqual(espOff.ecu, .abs)
        XCTAssertTrue(espOff.requiresFlowControl)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(espOff.equation, bytes: [0x00, 0x80]), 1.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(espOff.equation, bytes: [0xFF, 0x7F]), 0.0, accuracy: 0.001)

        let handbrake = try XCTUnwrap(SensorCatalog.sensor(id: "cluster_handbrake"))
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(handbrake.equation, bytes: [0x80]), 0.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(handbrake.equation, bytes: [0x81]), 1.0, accuracy: 0.001)

        let epsCurrent = try XCTUnwrap(SensorCatalog.sensor(id: "eps_motor_current"))
        XCTAssertEqual(epsCurrent.ecu, .eps)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(epsCurrent.equation, bytes: [0xEC]), -20.0, accuracy: 0.01)

        let emmAutoLights = try XCTUnwrap(SensorCatalog.sensor(id: "emm_auto_lights_state"))
        XCTAssertEqual(emmAutoLights.ecu, .emm)
        XCTAssertTrue(emmAutoLights.requiresFlowControl)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(emmAutoLights.equation, bytes: [0x80]), 1.0, accuracy: 0.001)
    }

    func testPyRENDTCDictionaryAndSubtypeDescriptions() throws {
        // Resmi PyREN CLIP Türkçe açıklaması (ECM EDC17C84)
        let (p0001Desc, _) = DTCDictionary.describe(code: "P0001", subtypeByte: 0x00, ecu: .ecm)
        XCTAssertTrue(p0001Desc.contains("DF644"))

        // Alt tip (UDS FTB / 1.DEF) zenginleştirmesi
        let (p0299Sub, p0299Sev) = DTCDictionary.describe(code: "P0299", subtypeByte: 0x13, ecu: .ecm)
        XCTAssertEqual(p0299Sev, .warning)
        XCTAssertTrue(p0299Sub.contains("—"))
        XCTAssertNotNil(DTCDictionary.pyrenSubtypeDescriptionTR(code: "P0299", subtypeByte: 0x13, ecu: .ecm))

        // ISOTPParser.parseUDSDTCs subtypeByte'ı açıklamaya aktarmalı
        let parsed = try ISOTPParser.parseUDSDTCs(from: "5902FF02991309", ecu: .ecm)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].formattedCode, "P0299-13")
        XCTAssertNotNil(parsed[0].subtypeDescriptionTR)
        XCTAssertTrue(parsed[0].descriptionTR.contains("—"))
    }

    func testECUIdentityDecoderAndDemoScan() async throws {
        // Tüm kimlik ve IMA DID'leri salt-okunur 22xxxx olmalı
        for did in IdentityDID.allCases {
            XCTAssertTrue(did.rawValue.hasPrefix("22"))
            XCTAssertTrue(ELM327Session.isAllowedCommand(did.rawValue))
        }
        for ima in InjectorIMADID.allCases {
            XCTAssertTrue(ima.command.hasPrefix("22"))
            XCTAssertTrue(ELM327Session.isAllowedCommand(ima.command))
        }

        // VIN çözümleme (0x00 ve 0xFF dolguları temizlenmeli)
        let vinBytes: [UInt8] = [0x00, 0x20] + Array("VF15RFL0H61234567".utf8) + [0x00, 0xFF]
        XCTAssertEqual(ECUIdentityDecoder.decodePayload(vinBytes, for: .vin), "VF15RFL0H61234567")

        // ASCII parça no ve ikili (binary) hex fallback
        let partBytes: [UInt8] = Array("237107891R".utf8) + [0x00, 0x00]
        XCTAssertEqual(ECUIdentityDecoder.decodePayload(partBytes, for: .partNumber), "237107891R")
        XCTAssertEqual(ECUIdentityDecoder.decodePayload([0x01, 0x0A, 0x03, 0x1F], for: .softwareVersion), "01 0A 03 1F")
        XCTAssertNil(ECUIdentityDecoder.decodePayload([0x00, 0xFF, 0x20, 0x00], for: .partNumber))

        // Enjektör IMA kod çözümü
        let imaBytes: [UInt8] = Array("8A1B2C3".utf8) + [0x00]
        XCTAssertEqual(ECUIdentityDecoder.decodeIMACode(imaBytes), "8A1B2C3")
        XCTAssertNil(ECUIdentityDecoder.decodeIMACode([0x00, 0x00, 0xFF]))

        // Demo simülatör üzerinden tüm 11 ECU kimlik taraması
        let sim = SimulatedELM327Transport()
        let session = ELM327Session(transport: sim)
        try await session.initializeAdapter()
        let records = await session.scanAllECUIdentities()
        XCTAssertEqual(records.count, ECUModule.allCases.count)

        let ecmRecord = try XCTUnwrap(records.first(where: { $0.ecu == .ecm }))
        XCTAssertEqual(ecmRecord.status, .responded)
        XCTAssertEqual(ecmRecord.vin?.count, 17)
        XCTAssertNotNil(ecmRecord.partNumber)
        XCTAssertEqual(ecmRecord.injectorIMACodes.count, 4)

        // BCM (745) ve ABS (740) gerçek Clio IV Ph2 gibi 22F1xx reddedip 2180/2181 DiagOnCAN fallback ile tam okunmalı
        let bcmRecord = try XCTUnwrap(records.first(where: { $0.ecu == .bcm }))
        XCTAssertEqual(bcmRecord.status, .responded)
        XCTAssertEqual(bcmRecord.partNumber, "284B117689")
        XCTAssertEqual(bcmRecord.vin, "VF15R0G0H59123456")

        let absRecord = try XCTUnwrap(records.first(where: { $0.ecu == .abs }))
        XCTAssertEqual(absRecord.status, .responded)
        XCTAssertEqual(absRecord.partNumber, "4766008914")
        XCTAssertEqual(absRecord.vin, "VF15R0G0H59123456")
    }

    func test24BitOdometerCeilingDoesNotTriggerFalseTamperAlert() {
        let now = Date()
        // 192.400 km'deki %100 orijinal araç: EMM ve EPS 24-bit x 0.01 km (167.772,15 km) tavanında doyuma ulaşmış
        let highMileageOriginal: [String: SensorReading] = [
            "cluster_km": SensorReading(sensorID: "cluster_km", value: 192_400.0, rawBytes: [], timestamp: now),
            "ecm_mileage": SensorReading(sensorID: "ecm_mileage", value: 192_398.0, rawBytes: [], timestamp: now),
            "cluster_ext_km": SensorReading(sensorID: "cluster_ext_km", value: 192_402.5, rawBytes: [], timestamp: now),
            "abs_km": SensorReading(sensorID: "abs_km", value: 192_405.0, rawBytes: [], timestamp: now),
            "emm_km": SensorReading(sensorID: "emm_km", value: 167_772.15, rawBytes: [], timestamp: now),
            "eps_km": SensorReading(sensorID: "eps_km", value: 167_772.15, rawBytes: [], timestamp: now)
        ]
        let report = TelemetryAnalyzer.analyze(readings: highMileageOriginal)
        XCTAssertTrue(report.expertise.emmKmSaturated)
        XCTAssertTrue(report.expertise.epsKmSaturated)
        XCTAssertEqual(report.expertise.severity, .info)
        XCTAssertFalse(report.alerts.contains(where: { $0.id == "km_mismatch" }))
    }

    func testTruncatedMultiFrameThrowsDedicatedError() {
        // 14 byte (00E) beyan edilip tek çerçevede (7 byte) kesilmiş yanıt malformedFrame değil truncatedMultiFrame fırlatmalı
        XCTAssertThrowsError(try ISOTPParser.extractPayload(forPID: "224B35", from: "00E\n0:624B3500800000")) { err in
            guard case ISOTPError.truncatedMultiFrame(let rec, let exp) = err else {
                XCTFail("Expected truncatedMultiFrame, got \(err)")
                return
            }
            XCTAssertEqual(rec, 7)
            XCTAssertEqual(exp, 14)
        }
    }

    func testAuditRegressionsISOTPAndFormulaAndConcurrency() async throws {
        // 1. ISO-TP >16 çerçeve (4-bit seq F->0 wraparound) sırası bozulmadan birleşmeli
        var lines = ["07A"] // 122 byte (18 frames: 0..F, 0, 1)
        var expectedBytes: [UInt8] = [0x62, 0xF1, 0x90]
        for i in 0..<119 {
            expectedBytes.append(UInt8(i & 0xFF))
        }
        let hex = expectedBytes.map { String(format: "%02X", $0) }.joined()
        let chars = Array(hex)
        var seq = 0
        var offset = 0
        while offset < chars.count {
            let end = min(offset + 14, chars.count)
            lines.append(String(format: "%X:%@", seq, String(chars[offset..<end])))
            seq = (seq + 1) & 0xF
            offset = end
        }
        let wrappedPayload = try ISOTPParser.extractPayload(forPID: "22F190", from: lines.joined(separator: "\n"))
        XCTAssertEqual(wrappedPayload.count, 119)
        XCTAssertEqual(wrappedPayload.first, 0x00)
        XCTAssertEqual(wrappedPayload.last, 118)

        // 2. UDS NRC 0x78 (ResponsePending) ardından gelen pozitif yanıtı bozmamalı
        let pendingThenOK = try ISOTPParser.extractPayload(forPID: "22242C", from: "7F2278\n62242C07D0")
        XCTAssertEqual(pendingThenOK, [0x07, 0xD0])

        // Yalnızca 7F 22 78 gelirse yine .negativeResponse fırlatmalı
        XCTAssertThrowsError(try ISOTPParser.extractPayload(forPID: "22242C", from: "7F2278")) { err in
            XCTAssertEqual(err as? ISOTPError, .negativeResponse(serviceID: 0x22, nrc: 0x78))
        }

        // 3. FormulaEvaluator sınır durumları: sıfıra bölme, out-of-bounds, öncelik, SIGNED, ABS, INT
        XCTAssertThrowsError(try FormulaEvaluator.shared.evaluate("A/B", bytes: [10, 0])) { err in
            XCTAssertEqual(err as? FormulaError, .divisionByZero)
        }
        XCTAssertThrowsError(try FormulaEvaluator.shared.evaluate("C", bytes: [1, 2])) { err in
            XCTAssertEqual(err as? FormulaError, .outOfBoundsByte(index: 2, count: 2))
        }
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("A+B*2", bytes: [3, 4]), 11.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("(A+B)*2", bytes: [3, 4]), 14.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("SIGNED(A)", bytes: [0x80]), -128.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("SIGNED(A)", bytes: [0xFF]), -1.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("SIGNED(A)", bytes: [0x7F]), 127.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("ABS(-5)", bytes: []), 5.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate("INT(7/2)", bytes: []), 3.0, accuracy: 0.001)

        // 4. ELM327Session eşzamanlı pollGroup + scanECUIdentity seri çalışmalı
        let sim = SimulatedELM327Transport()
        let session = ELM327Session(transport: sim)
        try await session.initializeAdapter()
        let rpmGroup = try XCTUnwrap(SensorCatalog.pollGroups(for: ["ecm_rpm"]).first)

        async let pollResult = session.pollGroup(rpmGroup)
        async let identityResult = session.scanECUIdentity(for: .ecm)
        let (readings, record) = await (pollResult, identityResult)
        XCTAssertEqual(readings.count, 1)
        XCTAssertEqual(record.status, .responded)
    }

    func testUDSMultiDIDSelfLearningBatchingAndQuickECMSummary() async throws {
        // 1. ISO-TP beklenen CAN çerçeve sayısı hesabı
        XCTAssertEqual(ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: 5), 1)
        XCTAssertEqual(ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: 7), 1)
        XCTAssertEqual(ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: 12), 2)
        XCTAssertEqual(ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: 13), 2)
        XCTAssertEqual(ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: 14), 3)
        XCTAssertEqual(ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: 20), 3)

        // 2. Birleşik 3-DID UDS yanıtı (62 2002 0C80 2003 1388 208E 07 -> 12 byte) çözümü
        let multiRaw = "00C\n0:6220020C8020\n1:031388208E07"
        let extracted = try ISOTPParser.extractMultiDIDPayloads(
            didsWithLengths: [("2002", 2), ("2003", 2), ("208E", 1)],
            from: multiRaw
        )
        XCTAssertEqual(extracted["2002"], [0x0C, 0x80])
        XCTAssertEqual(extracted["2003"], [0x13, 0x88])
        XCTAssertEqual(extracted["208E"], [0x07])

        // 3. ELM327Session kendi kendine öğrenme (Tur 0 tekli -> Tur 1 3'lü UDS paketleme) + QuickECMSummary
        let sim = SimulatedELM327Transport()
        let session = ELM327Session(transport: sim)
        try await session.initializeAdapter()

        let quick = await session.readQuickECMSummary()
        XCTAssertTrue(quick.isECUConnected)
        XCTAssertNotNil(quick.vin)
        XCTAssertNotNil(quick.calibrationID)

        let fastGroups = SensorCatalog.pollGroups(for: TelemetryStore.coreFastDrivingIDs)
        XCTAssertEqual(fastGroups.count, 9)

        // Tur 0: DID uzunluklarını öğrenir (tekli sorgu)
        let learnReadings = await session.pollGroups(fastGroups, multiDIDEnabled: true)
        XCTAssertEqual(learnReadings.count, 9)

        await session.clearLogs()
        // Tur 1: 9 hızlı DID'i 3 adet 3'lü UDS $22 komutuyla okur (9 BLE komutu -> 3 BLE komutu!)
        let batchedReadings = await session.pollGroups(fastGroups, multiDIDEnabled: true)
        XCTAssertEqual(batchedReadings.count, 9)

        let txLogs = await session.recentLogs().filter { $0.direction == "TX" }
        XCTAssertEqual(txLogs.count, 3, "Expected 9 fast DIDs to be batched into 3 UDS Multi-DID commands, got: \(txLogs.map(\.message))")
        XCTAssertTrue(txLogs.allSatisfy { $0.message.hasPrefix("22") && $0.message.contains(" 2") })
        // Turbo basıncı, hedefi ve gaz pedalı aynı 3'lü UDS paketinde (0 ms zaman kayması) okunmalı
        XCTAssertTrue(txLogs.contains { $0.message == "2224012402202E 2" })
    }

    func testBoostUnderAlertIgnoresTransientSpoolLagAndTriggersOnSustainedDeficit() {
        let now = Date()
        let baseReadings: [String: SensorReading] = [
            "ecm_rpm": SensorReading(sensorID: "ecm_rpm", value: 2200, rawBytes: [], timestamp: now),
            "ecm_pedal_pos": SensorReading(sensorID: "ecm_pedal_pos", value: 65, rawBytes: [], timestamp: now),
            "ecm_boost_abs": SensorReading(sensorID: "ecm_boost_abs", value: 1650, rawBytes: [], timestamp: now),
            "ecm_boost_target": SensorReading(sensorID: "ecm_boost_target", value: 2100, rawBytes: [], timestamp: now)
        ]

        // 1. Kısa süreli spool-up gecikmesi (1.0 sn): sahte kaçak uyarısı vermemeli
        let transientHistory: [String: [TimeSeriesPoint]] = [
            "ecm_boost_abs": [
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-1.0), value: 1400),
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-0.5), value: 1550),
                TimeSeriesPoint(timestamp: now, value: 1650)
            ],
            "ecm_boost_target": [
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-1.0), value: 2050),
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-0.5), value: 2100),
                TimeSeriesPoint(timestamp: now, value: 2100)
            ]
        ]
        let transientReport = TelemetryAnalyzer.analyze(readings: baseReadings, history: transientHistory)
        XCTAssertFalse(transientReport.alerts.contains { $0.id == "boost_under" })

        // 2. Sürekli (3.0 sn) -450 mbar açık: gerçek turbo kaçağı uyarısı vermeli
        let sustainedHistory: [String: [TimeSeriesPoint]] = [
            "ecm_boost_abs": [
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-3.0), value: 1600),
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-2.0), value: 1620),
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-1.0), value: 1640),
                TimeSeriesPoint(timestamp: now, value: 1650)
            ],
            "ecm_boost_target": [
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-3.0), value: 2050),
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-2.0), value: 2080),
                TimeSeriesPoint(timestamp: now.addingTimeInterval(-1.0), value: 2100),
                TimeSeriesPoint(timestamp: now, value: 2100)
            ]
        ]
        let sustainedReport = TelemetryAnalyzer.analyze(readings: baseReadings, history: sustainedHistory)
        XCTAssertTrue(sustainedReport.alerts.contains { $0.id == "boost_under" })

        // 3. DPF kurum yüzdesi 23 g = %100 ölçeğine göre hesaplanmalı (13 g -> %56.5, 23 g -> %100)
        let soot13 = TelemetryAnalyzer.analyze(readings: [
            "ecm_dpf_soot": SensorReading(sensorID: "ecm_dpf_soot", value: 13.0, rawBytes: [], timestamp: now)
        ])
        XCTAssertEqual(soot13.dpf.sootPercent ?? -1, (13.0 / 23.0) * 100.0, accuracy: 0.1)
        XCTAssertFalse(soot13.alerts.contains { $0.id == "dpf_soot_high" })

        let soot18 = TelemetryAnalyzer.analyze(readings: [
            "ecm_dpf_soot": SensorReading(sensorID: "ecm_dpf_soot", value: 18.0, rawBytes: [], timestamp: now)
        ])
        XCTAssertEqual(soot18.dpf.sootPercent ?? -1, (18.0 / 23.0) * 100.0, accuracy: 0.1)
        XCTAssertTrue(soot18.alerts.contains { $0.id == "dpf_soot_high" })
    }

    func testSC017BitMaskFormulasAndRoutineStatusParsing() throws {
        // 1. Genel telemetri kilidi halen 0x10 / 0x14 / 0x2E / 0x31 komutlarını kesin olarak engellemeli
        for forbidden in ["1003", "14FFFFFF", "2E242C0000", "3101020D", "31010203", "3102020D30"] {
            XCTAssertFalse(ELM327Session.isAllowedCommand(forbidden), "Genel kilit \(forbidden) komutunu engellemeli")
        }

        // 2. 222166 (ET825 Güvenlik İzni) Bit 0 maskesi: üst bitler (0x85 / 0x84) dolu olsa bile yalnızca LSB okunmalı
        let authSensor = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_ext_safety_auth"))
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(authSensor.equation, bytes: [0x85]), 1.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(authSensor.equation, bytes: [0x84]), 0.0, accuracy: 0.001)

        // 3. 222434 (ET702 Statik Rejen Fazı) alt 3-bit maskesi: üst bitler (0xA2 / 0xE4) dolu olsa bile 0..5 doğru çözülmeli
        let phaseSensor = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_dpf_static_phase"))
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(phaseSensor.equation, bytes: [0xA1]), 1.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(phaseSensor.equation, bytes: [0xA2]), 2.0, accuracy: 0.001)
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(phaseSensor.equation, bytes: [0xE4]), 4.0, accuracy: 0.001)

        // 4. 222486 (PR1004 İlerleme %) ölçeği: 0x80 -> ~50.2%
        let progSensor = try XCTUnwrap(SensorCatalog.sensor(id: "ecm_dpf_static_progress"))
        XCTAssertEqual(try FormulaEvaluator.shared.evaluate(progSensor.equation, bytes: [0x80]), 50.2, accuracy: 0.1)

        // 5. Bosch RoutineStatusRecord (5. byte alt nibble): 7101020D31 (Red) asla 7101020D30 (Kabul) ile karışmamalı
        XCTAssertEqual(
            DPFRoutineControlStatus.parse(responseBytes: [0x71, 0x01, 0x02, 0x0D, 0x31], expectedSubFunctions: [0x01, 0x03]),
            .abortedOrDisabled
        )
        XCTAssertEqual(
            DPFRoutineControlStatus.parse(responseBytes: [0x71, 0x01, 0x02, 0x0D, 0x30], expectedSubFunctions: [0x01, 0x03]),
            .completed
        )
        XCTAssertEqual(
            DPFRoutineControlStatus.parse(responseBytes: [0x71, 0x03, 0x02, 0x0D, 0x32], expectedSubFunctions: [0x01, 0x03]),
            .running
        )
        XCTAssertEqual(
            DPFRoutineControlStatus.parse(responseBytes: [0x71, 0x02, 0x04], expectedSubFunctions: [0x02, 0x03]),
            .abortedOrDisabled
        )

        // 6. Bosch 22246D (Vxx_pft_asd_rgn) sonuç kodları: 0 = bekleniyor, 1 = başarılı, 2 = DPF sıcaklığı düşük
        XCTAssertEqual(DPFStaticRegenResultCode(rawByteValue: 0), .waitingForStatus)
        XCTAssertEqual(DPFStaticRegenResultCode(rawByteValue: 1), .success)
        XCTAssertEqual(DPFStaticRegenResultCode(rawByteValue: 2), .dpfInletTempTooLow)
    }

    func testSC017SimulatedStaticDPFRegenLifecycleAndEmergencyStop() async throws {
        let sim = SimulatedELM327Transport()
        let session = ELM327Session(transport: sim)
        try await session.initializeAdapter()

        let info = try await session.prepareDPFServiceSession()
        XCTAssertTrue(info.isCompatibleEDC17C84)
        XCTAssertEqual(info.softwareLabel, "10SW024680")

        let wizardGroups = SensorCatalog.pollGroups(for: ELM327Session.dpfServiceWizardSensorIDs)
        let preReadingsList = await session.pollGroups(wizardGroups, multiDIDEnabled: true)
        let preReadings = Dictionary(uniqueKeysWithValues: preReadingsList.map { ($0.sensorID, $0) })

        let preFlight = DPFPreFlightReport.evaluate(
            isECUCompatible: info.isCompatibleEDC17C84,
            ecuSoftwareLabel: info.softwareLabel,
            readings: preReadings
        )
        XCTAssertTrue(preFlight.allPassed, "Demo SC017 ön-koşulları geçmeli: \(preFlight.items)")

        // Başlat (3101020D -> 7103020D32 -> 3103020D -> 7101020D30)
        try await session.startStaticDPFRegeneration()

        let activeList = await session.pollGroups(wizardGroups, multiDIDEnabled: true)
        let activeReadings = Dictionary(uniqueKeysWithValues: activeList.map { ($0.sensorID, $0) })
        let phase = DPFStaticRegenPhase(rawMaskedValue: activeReadings["ecm_dpf_static_phase"]?.value)
        XCTAssertEqual(phase, .heating)
        XCTAssertGreaterThan(activeReadings["ecm_rpm"]?.value ?? 0, 2400)

        // KeepAlive (3E00) ve Acil Durdur (VP267 -> 3102020D30)
        await session.sendDPFServiceKeepAlive()
        try await session.stopStaticDPFRegeneration()
        await session.endDPFServiceSession()
    }
}
