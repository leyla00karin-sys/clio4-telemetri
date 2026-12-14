import Foundation

/// Salt-okunur ELM327 protokol oturumu: AT yapılandırması, hedef ECU önbellekleme, Flow Control ve DTC taraması
actor ELM327Session {
    private let transport: OBDTransport
    private var activeECU: ECUModule?
    var activeFlowControlKey: String?
    private var logs: [OBDLogEntry] = []
    private let maxLogEntries = 200

    // Adaptive Failure Backoff: yanıt vermeyen PID/ECU'ların BLE hattını kilitlemesini engeller
    private var groupFailureCount: [String: Int] = [:]
    private var groupCooldownUntil: [String: Date] = [:]
    private var ecuFailureCount: [ECUModule: Int] = [:]
    private var ecuCooldownUntil: [ECUModule: Date] = [:]

    private let groupFailureThreshold = 2
    private let ecuFailureThreshold = 3
    private let cooldownDuration: TimeInterval = 60.0

    // Car Scanner Pro tarzı tek-çerçeve hız optimizasyonu ("22XXXX 1"): ELM327 1. CAN karesinde hemen döner
    private var useSingleFrameCountHint: Bool = true
    private var discoveredMultiFramePIDs: Set<String> = []
    private static let multiFramePIDs: Set<String> = [
        "22255A", "2134", "222037", "2174", "22A002", "222901"
    ]

    // Async FIFO serileştirme kapısı: eşzamanlı aktör çağrılarının ATSH/ATCRA veya BLE komutlarını bölmesini engeller
    private var isGateLocked: Bool = false
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []

    init(transport: OBDTransport) {
        self.transport = transport
    }

    func recentLogs() -> [OBDLogEntry] {
        logs
    }

    func clearLogs() {
        logs.removeAll()
    }

    func resetBackoff() {
        groupFailureCount.removeAll()
        groupCooldownUntil.removeAll()
        ecuFailureCount.removeAll()
        ecuCooldownUntil.removeAll()
    }

    func activeCooldownECUCount() -> Int {
        let now = Date()
        ecuCooldownUntil = ecuCooldownUntil.filter { $0.value > now }
        return ecuCooldownUntil.count
    }

    func isGroupInCooldown(_ group: SensorPollGroup) -> Bool {
        let now = Date()
        if let until = ecuCooldownUntil[group.ecu], until > now {
            return true
        }
        if let until = groupCooldownUntil[group.key], until > now {
            return true
        }
        return false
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
        await acquireGate()
        defer { releaseGate() }

        activeECU = nil
        activeFlowControlKey = nil
        useSingleFrameCountHint = true
        discoveredMultiFramePIDs.removeAll()
        resetBackoff()

        let initCommands: [(String, TimeInterval)] = [
            ("ATZ", 2.5),
            ("ATE0", 1.2),
            ("ATL0", 1.2),
            ("ATS0", 1.2),
            ("ATH0", 1.2),
            ("ATSP6", 1.2),
            ("ATAT1", 1.2),
            ("ATST19", 1.2),
            ("ATCAF1", 1.2)
        ]

        for (cmd, timeout) in initCommands {
            _ = try await sendGuardedLocked(cmd, timeout: timeout)
        }
    }

    func pollGroup(_ group: SensorPollGroup, bypassCooldown: Bool = false) async -> [SensorReading] {
        await acquireGate()
        defer { releaseGate() }

        let now = Date()
        if !bypassCooldown {
            if let ecuUntil = ecuCooldownUntil[group.ecu] {
                if ecuUntil > now {
                    return []
                }
                ecuCooldownUntil.removeValue(forKey: group.ecu)
            }
            if let groupUntil = groupCooldownUntil[group.key] {
                if groupUntil > now {
                    return []
                }
                groupCooldownUntil.removeValue(forKey: group.key)
            }
        }

        do {
            let knownMultiFrame = group.requiresFlowControl
                || Self.multiFramePIDs.contains(group.modeAndPID)
                || discoveredMultiFramePIDs.contains(group.modeAndPID)
            try await configureTargetLocked(ecu: group.ecu, requiresFlowControl: knownMultiFrame)
            let timeout: TimeInterval = knownMultiFrame ? 2.0 : 1.0
            let canUseHint = useSingleFrameCountHint && !knownMultiFrame
            let commandToSend = canUseHint ? "\(group.modeAndPID) 1" : group.modeAndPID

            let raw: String
            do {
                raw = try await sendGuardedLocked(commandToSend, timeout: timeout)
            } catch {
                recordFailure(for: group)
                return []
            }

            var payload: [UInt8]
            do {
                payload = try ISOTPParser.extractPayload(forPID: group.modeAndPID, from: raw)
            } catch ISOTPError.busBusyOrError(let msg) where canUseHint && msg == "?" {
                useSingleFrameCountHint = false
                let fallbackRaw = try await sendGuardedLocked(group.modeAndPID, timeout: timeout)
                payload = try ISOTPParser.extractPayload(forPID: group.modeAndPID, from: fallbackRaw)
            } catch ISOTPError.malformedFrame where canUseHint {
                useSingleFrameCountHint = false
                let fallbackRaw = try await sendGuardedLocked(group.modeAndPID, timeout: timeout)
                payload = try ISOTPParser.extractPayload(forPID: group.modeAndPID, from: fallbackRaw)
            }

            var evalResult = evaluateGroup(group, payload: payload, timestamp: Date())

            // Eğer " 1" kısaltması çoklu çerçeveli bir PID'i kestiği için outOfBoundsByte oluştuysa
            // Flow Control ile tam yanıtı yeniden iste ve bu PID'i çoklu çerçeve olarak işaretle
            if evalResult.hadOutOfBounds && canUseHint {
                discoveredMultiFramePIDs.insert(group.modeAndPID)
                try await configureTargetLocked(ecu: group.ecu, requiresFlowControl: true)
                let fullRaw = try await sendGuardedLocked(group.modeAndPID, timeout: 2.0)
                let fullPayload = try ISOTPParser.extractPayload(forPID: group.modeAndPID, from: fullRaw)
                payload = fullPayload
                evalResult = evaluateGroup(group, payload: payload, timestamp: Date())
            }

            if evalResult.readings.isEmpty {
                recordFailure(for: group)
            } else {
                recordSuccess(for: group)
            }
            return evalResult.readings
        } catch {
            recordFailure(for: group)
            return []
        }
    }

    private func evaluateGroup(
        _ group: SensorPollGroup,
        payload: [UInt8],
        timestamp: Date
    ) -> (readings: [SensorReading], hadOutOfBounds: Bool) {
        var readings: [SensorReading] = []
        readings.reserveCapacity(group.sensors.count)
        var hadOutOfBounds = false

        for sensor in group.sensors {
            do {
                let value = try FormulaEvaluator.shared.evaluate(sensor.equation, bytes: payload)
                readings.append(
                    SensorReading(
                        sensorID: sensor.id,
                        value: value,
                        rawBytes: payload,
                        timestamp: timestamp
                    )
                )
            } catch FormulaError.outOfBoundsByte {
                hadOutOfBounds = true
            } catch {
                continue
            }
        }
        return (readings, hadOutOfBounds)
    }

    private func recordSuccess(for group: SensorPollGroup) {
        groupFailureCount[group.key] = 0
        groupCooldownUntil.removeValue(forKey: group.key)
        ecuFailureCount[group.ecu] = 0
        ecuCooldownUntil.removeValue(forKey: group.ecu)
    }

    private func recordFailure(for group: SensorPollGroup) {
        let gCount = (groupFailureCount[group.key] ?? 0) + 1
        if gCount >= groupFailureThreshold {
            groupCooldownUntil[group.key] = Date().addingTimeInterval(cooldownDuration)
            groupFailureCount[group.key] = 0
            appendLog(direction: "SKIP", message: "\(group.ecu.shortName) \(group.modeAndPID) 60s beklemede")
        } else {
            groupFailureCount[group.key] = gCount
        }

        // ECM dışındaki modüller (örn. EMM 74D) 3 kez üst üste yanıt vermezse tüm ECU 60s soğumaya alınır
        if group.ecu != .ecm {
            let eCount = (ecuFailureCount[group.ecu] ?? 0) + 1
            if eCount >= ecuFailureThreshold {
                ecuCooldownUntil[group.ecu] = Date().addingTimeInterval(cooldownDuration)
                ecuFailureCount[group.ecu] = 0
                appendLog(direction: "SKIP", message: "\(group.ecu.shortName) (\(group.ecu.txHeader)) 60s atlanacak")
            } else {
                ecuFailureCount[group.ecu] = eCount
            }
        }
    }

    /// Tüm 11 Clio IV modülünden salt-okunur arıza kodu (DTC) taraması yapar (OBD 03/07 + UDS 19 02 FF)
    func scanAllDTCs(progressHandler: (@Sendable (ECUModule, Int, Int) -> Void)? = nil) async -> [ECUDTCReport] {
        await acquireGate()
        defer { releaseGate() }

        var reports: [ECUDTCReport] = []
        let allModules = ECUModule.allCases
        let total = allModules.count

        for (idx, ecu) in allModules.enumerated() {
            progressHandler?(ecu, idx + 1, total)
            var found: [DTCEntry] = []
            var note = "Temiz — Arıza kaydı yok"

            do {
                try await configureTargetLocked(ecu: ecu, requiresFlowControl: true)
                let udsRaw = try await sendGuardedLocked("1902FF", timeout: 2.0)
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
                if let raw03 = try? await sendGuardedLocked("03", timeout: 2.0),
                   let obd03 = try? ISOTPParser.parseOBDDTCs(from: raw03, isPending: false, ecu: .ecm) {
                    for item in obd03 where !found.contains(where: { $0.code == item.code }) {
                        found.append(item)
                    }
                }
                if let raw07 = try? await sendGuardedLocked("07", timeout: 2.0),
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
        _ = try? await sendGuardedLocked("ATFCSM0", timeout: 1.0)
        return reports
    }

    // MARK: - Serialization Gate & Transport Helpers

    private func acquireGate() async {
        if !isGateLocked {
            isGateLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            gateWaiters.append(continuation)
        }
    }

    private func releaseGate() {
        if !gateWaiters.isEmpty {
            let next = gateWaiters.removeFirst()
            next.resume()
        } else {
            isGateLocked = false
        }
    }

    func configureTarget(ecu: ECUModule, requiresFlowControl: Bool) async throws {
        await acquireGate()
        defer { releaseGate() }
        try await configureTargetLocked(ecu: ecu, requiresFlowControl: requiresFlowControl)
    }

    func sendGuarded(_ command: String, timeout: TimeInterval) async throws -> String {
        await acquireGate()
        defer { releaseGate() }
        return try await sendGuardedLocked(command, timeout: timeout)
    }

    private func configureTargetLocked(ecu: ECUModule, requiresFlowControl: Bool) async throws {
        if activeECU != ecu {
            _ = try await sendGuardedLocked("ATSH\(ecu.txHeader)", timeout: 1.0)
            _ = try await sendGuardedLocked("ATCRA\(ecu.rxHeader)", timeout: 1.0)
            activeECU = ecu
        }

        let desiredFC = requiresFlowControl ? ecu.txHeader : "OFF"
        if activeFlowControlKey != desiredFC {
            if requiresFlowControl {
                _ = try await sendGuardedLocked("ATFCSH\(ecu.txHeader)", timeout: 1.0)
                _ = try await sendGuardedLocked("ATFCSD300000", timeout: 1.0)
                _ = try await sendGuardedLocked("ATFCSM1", timeout: 1.0)
            } else {
                _ = try await sendGuardedLocked("ATFCSM0", timeout: 1.0)
            }
            activeFlowControlKey = desiredFC
        }
    }

    private func sendGuardedLocked(_ command: String, timeout: TimeInterval) async throws -> String {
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
