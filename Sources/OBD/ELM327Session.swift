import Foundation

/// Salt-okunur ELM327 protokol oturumu: AT yapılandırması, hedef ECU önbellekleme, Flow Control ve DTC taraması
actor ELM327Session {
    private let transport: OBDTransport
    private var activeECU: ECUModule?
    private var activeFlowControlKey: String?
    private var logs: [OBDLogEntry] = []
    private let maxLogEntries = 200

    init(transport: OBDTransport) {
        self.transport = transport
    }

    func recentLogs() -> [OBDLogEntry] {
        logs
    }

    func clearLogs() {
        logs.removeAll()
    }

    /// Salt-okunur güvenlik kilidi: Yalnızca AT yapılandırma ve okuma servislerine (01, 03, 07, 0A, 19, 21, 22) izin verir.
    /// ECU yazma/silme/reset/güvenlik komutları (04, 11, 14, 27, 2E, 2F, 31, 3B, 3D vb.) kesinlikle engellenir.
    nonisolated static func isAllowedCommand(_ rawCommand: String) -> Bool {
        let cmd = rawCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()

        guard !cmd.isEmpty else { return false }
        if cmd.hasPrefix("AT") {
            return true
        }
        guard cmd.count >= 2 else { return false }
        let servicePrefix = String(cmd.prefix(2))
        let allowedServices: Set<String> = ["01", "03", "07", "0A", "19", "21", "22"]
        return allowedServices.contains(servicePrefix)
    }

    func initializeAdapter() async throws {
        activeECU = nil
        activeFlowControlKey = nil

        let initCommands: [(String, TimeInterval)] = [
            ("ATZ", 2.5),
            ("ATE0", 1.5),
            ("ATL0", 1.5),
            ("ATS0", 1.5),
            ("ATH0", 1.5),
            ("ATSP6", 1.5),
            ("ATAT1", 1.5),
            ("ATST32", 1.5),
            ("ATCAF1", 1.5)
        ]

        for (cmd, timeout) in initCommands {
            _ = try await sendGuarded(cmd, timeout: timeout)
        }
    }

    func pollGroup(_ group: SensorPollGroup) async -> [SensorReading] {
        do {
            try await configureTarget(ecu: group.ecu, requiresFlowControl: group.requiresFlowControl)
            let raw = try await sendGuarded(group.modeAndPID, timeout: 1.8)
            let payload = try ISOTPParser.extractPayload(forPID: group.modeAndPID, from: raw)
            let now = Date()
            var readings: [SensorReading] = []
            readings.reserveCapacity(group.sensors.count)

            for sensor in group.sensors {
                if let value = try? FormulaEvaluator.shared.evaluate(sensor.equation, bytes: payload) {
                    readings.append(
                        SensorReading(
                            sensorID: sensor.id,
                            value: value,
                            rawBytes: payload,
                            timestamp: now
                        )
                    )
                }
            }
            return readings
        } catch {
            return []
        }
    }

    /// Tüm 11 Clio IV modülünden salt-okunur arıza kodu (DTC) taraması yapar (OBD 03/07 + UDS 19 02 FF)
    func scanAllDTCs(progressHandler: (@Sendable (ECUModule, Int, Int) -> Void)? = nil) async -> [ECUDTCReport] {
        var reports: [ECUDTCReport] = []
        let allModules = ECUModule.allCases
        let total = allModules.count

        for (idx, ecu) in allModules.enumerated() {
            progressHandler?(ecu, idx + 1, total)
            var found: [DTCEntry] = []
            var note = "Temiz — Arıza kaydı yok"

            do {
                try await configureTarget(ecu: ecu, requiresFlowControl: true)
                let udsRaw = try await sendGuarded("1902FF", timeout: 2.2)
                let udsEntries = try ISOTPParser.parseUDSDTCs(from: udsRaw, ecu: ecu)
                found.append(contentsOf: udsEntries)
            } catch ISOTPError.noData {
                note = "Yanıt vermedi (uyku veya opsiyonel modül)"
            } catch ISOTPError.negativeResponse(let sid, let nrc) {
                note = String(format: "UDS DTC okuma desteklenmedi (7F %02X %02X)", sid, nrc)
            } catch {
                note = "Okuma tamamlandı"
            }

            // Motor beyninde standart OBD Mod 03 (Onaylı) ve Mod 07 (Bekleyen) kontrolü
            if ecu == .ecm {
                if let raw03 = try? await sendGuarded("03", timeout: 1.8),
                   let obd03 = try? ISOTPParser.parseOBDDTCs(from: raw03, isPending: false, ecu: .ecm) {
                    for item in obd03 where !found.contains(where: { $0.code == item.code }) {
                        found.append(item)
                    }
                }
                if let raw07 = try? await sendGuarded("07", timeout: 1.8),
                   let obd07 = try? ISOTPParser.parseOBDDTCs(from: raw07, isPending: true, ecu: .ecm) {
                    for item in obd07 where !found.contains(where: { $0.code == item.code }) {
                        found.append(item)
                    }
                }
            }

            if !found.isEmpty {
                note = "\(found.count) adet kayıt bulundu"
            }

            reports.append(
                ECUDTCReport(
                    ecu: ecu,
                    entries: found,
                    statusNote: note,
                    scannedAt: Date()
                )
            )
        }

        // Flow control'ü temizle
        activeFlowControlKey = nil
        _ = try? await sendGuarded("ATFCSM0", timeout: 1.0)
        return reports
    }

    // MARK: - Private

    private func configureTarget(ecu: ECUModule, requiresFlowControl: Bool) async throws {
        if activeECU != ecu {
            _ = try await sendGuarded("ATSH\(ecu.txHeader)", timeout: 1.2)
            _ = try await sendGuarded("ATCRA\(ecu.rxHeader)", timeout: 1.2)
            activeECU = ecu
        }

        let desiredFC = requiresFlowControl ? ecu.txHeader : "OFF"
        if activeFlowControlKey != desiredFC {
            if requiresFlowControl {
                _ = try await sendGuarded("ATFCSH\(ecu.txHeader)", timeout: 1.0)
                _ = try await sendGuarded("ATFCSD300000", timeout: 1.0)
                _ = try await sendGuarded("ATFCSM1", timeout: 1.0)
            } else {
                _ = try await sendGuarded("ATFCSM0", timeout: 1.0)
            }
            activeFlowControlKey = desiredFC
        }
    }

    private func sendGuarded(_ command: String, timeout: TimeInterval) async throws -> String {
        guard Self.isAllowedCommand(command) else {
            appendLog(direction: "BLOCKED", message: command)
            throw TransportError.commandBlocked(command)
        }
        appendLog(direction: "TX", message: command)
        let response = try await transport.sendCommand(command, timeout: timeout)
        let compactRX = response
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " | ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        appendLog(direction: "RX", message: compactRX)
        return response
    }

    private func appendLog(direction: String, message: String) {
        logs.append(OBDLogEntry(direction: direction, message: message))
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }
}
