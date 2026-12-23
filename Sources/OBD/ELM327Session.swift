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
    private let ecmTransientFailureThreshold = 10
    private let ecuFailureThreshold = 3
    private let cooldownDuration: TimeInterval = 60.0
    private let noDataReconnectThreshold = 40

    // Car Scanner Pro tarzı hız optimizasyonları:
    // 1) Beklenen CAN çerçeve sayısı ipucu ("22XXXX 1" ve çoklu çerçevede "22XXXXYYYYZZZZ 2")
    // 2) Kendi kendine öğrenen UDS $22 Çoklu-DID paketleme (7-byte tek CAN çerçevesinde en fazla 3 DID)
    private var useSingleFrameCountHint: Bool = true
    private var useMultiFrameCountHint: Bool = true
    private var discoveredMultiFramePIDs: Set<String> = []
    private var learnedDIDLengths: [String: Int] = [:]
    private var failedMultiDIDBatches: Set<String> = []
    private var multiDIDFailureCountByECU: [ECUModule: Int] = [:]
    private var multiDIDVerifiedECUs: Set<ECUModule> = []
    private var multiDIDDisabledECUs: Set<ECUModule> = []
    private var consecutiveNoDataCount: Int = 0
    private(set) var hasECUCommunication: Bool = false
    private(set) var lastPollTransmittedCount: Int = 0
    private var lastWakeupProbeDate: Date = .distantPast

    private static let multiFramePIDs: Set<String> = [
        "22255A", "2134", "222037", "2174", "22A002", "222901", "224B35", "2180", "2181"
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

    /// Salt-okunur güvenlik kilidi: Yalnızca güvenli AT yapılandırma ve okuma servislerine (01, 03, 07, 0A, 19, 21, 22) izin verir.
    /// Çok satırlı komut enjeksiyonu, ATMA/ATPP ve ECU yazma/silme/reset/güvenlik komutları (04, 10, 11, 14, 27, 2E, 2F, 31, 3B, 3D vb.) kesinlikle engellenir.
    nonisolated static func isAllowedCommand(_ rawCommand: String) -> Bool {
        if rawCommand.contains("\r") || rawCommand.contains("\n") || rawCommand.contains(";") {
            return false
        }
        let cmd = rawCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()

        guard !cmd.isEmpty else { return false }
        if cmd.hasPrefix("AT") {
            let blockedATPrefixes = ["ATMA", "ATMR", "ATMT", "ATPP", "ATSD", "ATSS"]
            if blockedATPrefixes.contains(where: { cmd.hasPrefix($0) }) {
                return false
            }
            return true
        }
        guard cmd.count >= 2 else { return false }
        let servicePrefix = String(cmd.prefix(2))
        let allowedServices: Set<String> = ["01", "03", "07", "0A", "19", "21", "22"]
        return allowedServices.contains(servicePrefix)
    }

    func ecuCommunicationEstablished() -> Bool {
        hasECUCommunication
    }

    func lastCycleTransmittedCount() -> Int {
        lastPollTransmittedCount
    }

    func markECUCommunicationEstablished() {
        consecutiveNoDataCount = 0
        hasECUCommunication = true
    }

    func initializeAdapter() async throws {
        await acquireGate()
        defer { releaseGate() }

        activeECU = nil
        activeFlowControlKey = nil
        useSingleFrameCountHint = true
        useMultiFrameCountHint = true
        discoveredMultiFramePIDs.removeAll()
        learnedDIDLengths.removeAll()
        failedMultiDIDBatches.removeAll()
        multiDIDFailureCountByECU.removeAll()
        multiDIDVerifiedECUs.removeAll()
        multiDIDDisabledECUs.removeAll()
        consecutiveNoDataCount = 0
        hasECUCommunication = false
        lastPollTransmittedCount = 0
        lastWakeupProbeDate = .distantPast
        resetBackoff()

        // PyREN + Car Scanner Pro CAN 500 kbps (ISO 15765-4) optimize başlangıç dizisi
        // ATAT2 (agresif adaptif zamanlama) + ATST19 (100 ms tavan): Vgate iCar Pro 2S gibi hızlı adaptörlerde gecikmeyi düşürür.
        // ATFCSD300000 ve ATAL tek sefer gönderilir; ECU geçişlerinde gereksiz ATFCSM0/1 trafiği yapılmaz.
        let initCommands: [(String, TimeInterval)] = [
            ("ATZ", 2.5),
            ("ATE0", 1.2),
            ("ATL0", 1.2),
            ("ATS0", 1.2),
            ("ATH0", 1.2),
            ("ATAL", 1.2),
            ("ATSP6", 1.2),
            ("ATAT2", 1.2),
            ("ATST19", 1.2),
            ("ATCAF1", 1.2),
            ("ATFCSD300000", 1.2)
        ]

        for (cmd, timeout) in initCommands {
            _ = try await sendGuardedLocked(cmd, timeout: timeout)
        }
    }

    /// Kuyruktaki grupları tek bir kilit altında, mümkün olduğunda 3'lü UDS $22 Çoklu-DID paketleriyle okur.
    /// Kendi kendine öğrenme (Self-Learning): İlk okumada her DID'in byte uzunluğu öğrenilir, sonraki turlarda paketlenir.
    /// Başarısız olursa otomatik tekli okumaya geri düşer (Auto-Fallback — sıfır veri kaybı).
    func pollGroups(
        _ groups: [SensorPollGroup],
        multiDIDEnabled: Bool = true,
        watchedSensorID: String? = nil
    ) async -> [SensorReading] {
        await acquireGate()
        defer { releaseGate() }

        var allReadings: [SensorReading] = []
        var transmittedGroups = 0
        var index = 0

        // Kontak kapalıyken tüm gruplar soğumaya girdiyse 1 Hz hafif ECM uyanma yoklaması yap;
        // sürücü marşa bastığı anda soğumayı sıfırlayıp göstergeleri 60 sn beklemeden uyandır.
        if !groups.isEmpty && groups.allSatisfy({ group in
            let isWatched = watchedSensorID != nil && group.sensors.contains(where: { $0.id == watchedSensorID })
            return !isWatched && isGroupCurrentlyInCooldownLocked(group)
        }) {
            let now = Date()
            if now.timeIntervalSince(lastWakeupProbeDate) >= 1.0 {
                lastWakeupProbeDate = now
                if (try? await configureTargetLocked(ecu: .ecm, requiresFlowControl: false)) != nil,
                   let rawProbe = try? await sendGuardedLocked("222002 1", timeout: 0.7),
                   (try? ISOTPParser.extractPayload(forPID: "222002", from: rawProbe)) != nil {
                    noteValidBusReplyLocked()
                    resetBackoff()
                    appendLog(direction: "INFO", message: "ECM uyandı, tüm sensör soğuma sayaçları sıfırlandı")
                } else {
                    hasECUCommunication = false
                    lastPollTransmittedCount = 0
                    return []
                }
            } else {
                lastPollTransmittedCount = 0
                return []
            }
        }

        while index < groups.count {
            if Task.isCancelled { break }
            let group = groups[index]
            let isWatched = watchedSensorID != nil && group.sensors.contains(where: { $0.id == watchedSensorID })

            if !isWatched && isGroupCurrentlyInCooldownLocked(group) {
                index += 1
                continue
            }

            if multiDIDEnabled,
               !isWatched,
               !multiDIDDisabledECUs.contains(group.ecu),
               let firstLen = learnedLengthForBatchableGroup(group) {
                var batch: [(group: SensorPollGroup, did: String, length: Int)] = [
                    (group, String(group.modeAndPID.uppercased().dropFirst(2)), firstLen)
                ]
                var totalRespBytes = 1 + 2 + firstLen
                var lookahead = index + 1

                // Standart ELM327 ATCAF1 TX sınırı = 7 byte (22 + en fazla 3x 2-byte DID = 7 byte)
                while batch.count < 3 && lookahead < groups.count {
                    let nextGroup = groups[lookahead]
                    if nextGroup.ecu != group.ecu { break }
                    let nextWatched = watchedSensorID != nil && nextGroup.sensors.contains(where: { $0.id == watchedSensorID })
                    if nextWatched || isGroupCurrentlyInCooldownLocked(nextGroup) { break }
                    guard let nextLen = learnedLengthForBatchableGroup(nextGroup) else { break }
                    let nextDID = String(nextGroup.modeAndPID.uppercased().dropFirst(2))
                    if batch.contains(where: { $0.did == nextDID }) { break }
                    if totalRespBytes + 2 + nextLen > 20 { break }
                    batch.append((nextGroup, nextDID, nextLen))
                    totalRespBytes += 2 + nextLen
                    lookahead += 1
                }

                let batchKey = "\(group.ecu.rawValue):" + batch.map(\.did).joined(separator: "+")
                if batch.count >= 2 && !failedMultiDIDBatches.contains(batchKey) {
                    transmittedGroups += 1
                    if let batchedReadings = await pollMultiDIDBatchLocked(batch, ecu: group.ecu, totalRespBytes: totalRespBytes, batchKey: batchKey) {
                        allReadings.append(contentsOf: batchedReadings)
                        index = lookahead
                        continue
                    }
                    // Otomatik Geri Dönüş (Auto-Fallback): Aynı turda tek tek oku ki veri boşluğu oluşmasın
                    for item in batch {
                        if Task.isCancelled { break }
                        transmittedGroups += 1
                        let single = await pollSingleGroupLocked(item.group, bypassCooldown: false)
                        allReadings.append(contentsOf: single)
                    }
                    index = lookahead
                    continue
                }
            }

            transmittedGroups += 1
            let single = await pollSingleGroupLocked(group, bypassCooldown: isWatched)
            allReadings.append(contentsOf: single)
            index += 1
        }

        lastPollTransmittedCount = transmittedGroups
        return allReadings
    }

    func pollGroup(_ group: SensorPollGroup, bypassCooldown: Bool = false) async -> [SensorReading] {
        await acquireGate()
        defer { releaseGate() }
        return await pollSingleGroupLocked(group, bypassCooldown: bypassCooldown)
    }

    private func isGroupCurrentlyInCooldownLocked(_ group: SensorPollGroup) -> Bool {
        let now = Date()
        if let ecuUntil = ecuCooldownUntil[group.ecu] {
            if ecuUntil > now { return true }
            ecuCooldownUntil.removeValue(forKey: group.ecu)
        }
        if let groupUntil = groupCooldownUntil[group.key] {
            if groupUntil > now { return true }
            groupCooldownUntil.removeValue(forKey: group.key)
        }
        return false
    }

    private func learnedLengthForBatchableGroup(_ group: SensorPollGroup) -> Int? {
        let pid = group.modeAndPID.uppercased()
        guard pid.count == 6, pid.hasPrefix("22") else { return nil }
        let ecuPIDKey = "\(group.ecu.rawValue):\(pid)"
        let knownMulti = group.requiresFlowControl
            || Self.multiFramePIDs.contains(pid)
            || discoveredMultiFramePIDs.contains(ecuPIDKey)
        guard !knownMulti else { return nil }
        let did = String(pid.dropFirst(2))
        return learnedDIDLengths["\(group.ecu.rawValue):\(did)"]
    }

    private func pollMultiDIDBatchLocked(
        _ batch: [(group: SensorPollGroup, did: String, length: Int)],
        ecu: ECUModule,
        totalRespBytes: Int,
        batchKey: String
    ) async -> [SensorReading]? {
        do {
            try await configureTargetLocked(ecu: ecu, requiresFlowControl: true)
            let baseCmd = "22" + batch.map(\.did).joined()
            let expectedFrames = ISOTPParser.expectedISOTPFrameCount(totalResponseBytes: totalRespBytes)
            let canHintFrames = useMultiFrameCountHint && expectedFrames >= 1 && expectedFrames <= 9
            let cmdToSend = canHintFrames ? "\(baseCmd) \(expectedFrames)" : baseCmd

            let raw = try await sendGuardedLocked(cmdToSend, timeout: 1.5)
            let spec = batch.map { (did: $0.did, length: $0.length) }

            let payloadsByDID: [String: [UInt8]]
            do {
                payloadsByDID = try ISOTPParser.extractMultiDIDPayloads(didsWithLengths: spec, from: raw)
            } catch ISOTPError.busBusyOrError(let msg) where canHintFrames && msg == "?" {
                useMultiFrameCountHint = false
                let retryRaw = try await sendGuardedLocked(baseCmd, timeout: 1.6)
                payloadsByDID = try ISOTPParser.extractMultiDIDPayloads(didsWithLengths: spec, from: retryRaw)
            } catch ISOTPError.malformedFrame where canHintFrames {
                // Global çerçeve ipucunu kapatma: tekil bir bozuk/kısa paket yüzünden tüm oturumu yavaşlatma
                let retryRaw = try await sendGuardedLocked(baseCmd, timeout: 1.6)
                payloadsByDID = try ISOTPParser.extractMultiDIDPayloads(didsWithLengths: spec, from: retryRaw)
            }

            noteValidBusReplyLocked()
            let now = Date()
            var batchReadings: [SensorReading] = []
            for item in batch {
                guard let payload = payloadsByDID[item.did] else {
                    markMultiDIDBatchFailedLocked(batchKey: batchKey, ecu: ecu)
                    return nil
                }
                let evalResult = evaluateGroup(item.group, payload: payload, timestamp: now)
                if evalResult.readings.isEmpty {
                    markMultiDIDBatchFailedLocked(batchKey: batchKey, ecu: ecu)
                    return nil
                }
                recordSuccess(for: item.group)
                batchReadings.append(contentsOf: evalResult.readings)
            }
            multiDIDVerifiedECUs.insert(ecu)
            multiDIDFailureCountByECU[ecu] = 0
            return batchReadings
        } catch {
            markMultiDIDBatchFailedLocked(batchKey: batchKey, ecu: ecu)
            return nil
        }
    }

    private func markMultiDIDBatchFailedLocked(batchKey: String, ecu: ECUModule) {
        failedMultiDIDBatches.insert(batchKey)
        // Bu ECU'da çoklu-DID daha önce doğrulandıysa (örn. ECM Kokpit paketleri),
        // başka bir sekmedeki uyumsuz DID kombinasyonu yüzünden tüm ECU'nun çoklu-DID desteğini kapatma.
        if multiDIDVerifiedECUs.contains(ecu) {
            return
        }
        let count = (multiDIDFailureCountByECU[ecu] ?? 0) + 1
        multiDIDFailureCountByECU[ecu] = count
        if count >= 2 {
            multiDIDDisabledECUs.insert(ecu)
            appendLog(direction: "INFO", message: "\(ecu.shortName) çoklu-DID desteklemedi, tekli okumaya geçildi")
        }
    }

    private func pollSingleGroupLocked(_ group: SensorPollGroup, bypassCooldown: Bool) async -> [SensorReading] {
        if !bypassCooldown && isGroupCurrentlyInCooldownLocked(group) {
            return []
        }

        do {
            let pidUpper = group.modeAndPID.uppercased()
            let ecuPIDKey = "\(group.ecu.rawValue):\(pidUpper)"
            let knownMultiFrame = group.requiresFlowControl
                || Self.multiFramePIDs.contains(pidUpper)
                || discoveredMultiFramePIDs.contains(ecuPIDKey)
            try await configureTargetLocked(ecu: group.ecu, requiresFlowControl: knownMultiFrame)
            let timeout: TimeInterval = knownMultiFrame ? 1.8 : 1.0
            let canUseHint = useSingleFrameCountHint && !knownMultiFrame
            let commandToSend = canUseHint ? "\(pidUpper) 1" : pidUpper

            let raw: String
            do {
                raw = try await sendGuardedLocked(commandToSend, timeout: timeout)
            } catch {
                await handleBusNoDataOrTimeoutLocked()
                recordFailure(for: group, isPermanentRejection: false, bypassCooldown: bypassCooldown)
                return []
            }

            var payload: [UInt8]
            do {
                payload = try ISOTPParser.extractPayload(forPID: pidUpper, from: raw)
            } catch ISOTPError.truncatedMultiFrame where canUseHint {
                // Global " 1" hızlandırmasını kapatma; yalnızca bu ECU+PID çiftini çoklu çerçeve olarak öğren!
                discoveredMultiFramePIDs.insert(ecuPIDKey)
                try await configureTargetLocked(ecu: group.ecu, requiresFlowControl: true)
                let fullRaw = try await sendGuardedLocked(pidUpper, timeout: 1.8)
                payload = try ISOTPParser.extractPayload(forPID: pidUpper, from: fullRaw)
            } catch ISOTPError.busBusyOrError(let msg) where canUseHint && msg == "?" {
                useSingleFrameCountHint = false
                let fallbackRaw = try await sendGuardedLocked(pidUpper, timeout: timeout)
                payload = try ISOTPParser.extractPayload(forPID: pidUpper, from: fallbackRaw)
            } catch ISOTPError.malformedFrame where canUseHint {
                // Tekil bir bozuk/kısa yanıtta global " 1" hızlandırmasını kalıcı kapatma; yalnızca bu istekte ipucusuz tekrar dene
                let fallbackRaw = try await sendGuardedLocked(pidUpper, timeout: timeout)
                payload = try ISOTPParser.extractPayload(forPID: pidUpper, from: fallbackRaw)
            } catch ISOTPError.noData {
                await handleBusNoDataOrTimeoutLocked()
                recordFailure(for: group, isPermanentRejection: false, bypassCooldown: bypassCooldown)
                return []
            } catch ISOTPError.negativeResponse(_, let nrc) {
                noteValidBusReplyLocked()
                // NRC 0x31 (RequestOutOfRange) / 0x12: bu kalibrasyonda desteklenmeyen PID -> hızlı soğuma
                recordFailure(for: group, isPermanentRejection: nrc == 0x31 || nrc == 0x12, bypassCooldown: bypassCooldown)
                return []
            }

            noteValidBusReplyLocked()
            var evalResult = evaluateGroup(group, payload: payload, timestamp: Date())

            // Eğer " 1" kısaltması çoklu çerçeveli bir PID'i kestiği için outOfBoundsByte oluştuysa
            // tam yanıtı yeniden iste ve bu PID'i çoklu çerçeve olarak işaretle
            if evalResult.hadOutOfBounds && canUseHint {
                discoveredMultiFramePIDs.insert(ecuPIDKey)
                try await configureTargetLocked(ecu: group.ecu, requiresFlowControl: true)
                let fullRaw = try await sendGuardedLocked(pidUpper, timeout: 1.8)
                let fullPayload = try ISOTPParser.extractPayload(forPID: pidUpper, from: fullRaw)
                payload = fullPayload
                evalResult = evaluateGroup(group, payload: payload, timestamp: Date())
            }

            if evalResult.readings.isEmpty {
                recordFailure(for: group, isPermanentRejection: false, bypassCooldown: bypassCooldown)
            } else {
                recordSuccess(for: group)
                // Self-Learning: tek çerçeveli UDS $22 DID payload uzunluğunu kaydet (1..4 byte)
                if pidUpper.count == 6,
                   pidUpper.hasPrefix("22"),
                   !discoveredMultiFramePIDs.contains(ecuPIDKey),
                   !Self.multiFramePIDs.contains(pidUpper),
                   !group.requiresFlowControl,
                   (1...4).contains(payload.count) {
                    let did = String(pidUpper.dropFirst(2))
                    learnedDIDLengths["\(group.ecu.rawValue):\(did)"] = payload.count
                }
            }
            return evalResult.readings
        } catch {
            recordFailure(for: group, isPermanentRejection: false, bypassCooldown: bypassCooldown)
            return []
        }
    }

    private func noteValidBusReplyLocked() {
        consecutiveNoDataCount = 0
        hasECUCommunication = true
    }

    /// Car Scanner Pro "NO DATA yanıtları eşiği = 40": ardışık 40 yanıtsızlıkta tüm AT biçimleme ve CAN oturumunu tazeler
    private func handleBusNoDataOrTimeoutLocked() async {
        consecutiveNoDataCount += 1
        if consecutiveNoDataCount >= noDataReconnectThreshold {
            consecutiveNoDataCount = 0
            hasECUCommunication = false
            activeECU = nil
            activeFlowControlKey = nil
            resetBackoff()
            appendLog(direction: "INFO", message: "40 NO DATA eşiği aşıldı, ELM327 CAN oturumu tam tazeleniyor")
            for cmd in ["ATE0", "ATL0", "ATS0", "ATH0", "ATAL", "ATSP6", "ATAT2", "ATST19", "ATCAF1", "ATFCSD300000"] {
                _ = try? await sendGuardedLocked(cmd, timeout: 1.0)
            }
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

    private func recordFailure(for group: SensorPollGroup, isPermanentRejection: Bool, bypassCooldown: Bool = false) {
        // Manuel on-demand (Ekspertiz) sorgularında desteklenmeyen tekil opsiyonel PID'ler canlı ECU soğumasını tetiklememeli
        if bypassCooldown {
            if isPermanentRejection {
                groupCooldownUntil[group.key] = Date().addingTimeInterval(cooldownDuration)
            }
            return
        }

        // Car Scanner Pro "Kısmi Veri Okuma Hataları -> Göz ardı et":
        // ECM (7E0) üzerinde geçici NO DATA / kısmi okuma hatalarında sensörü hemen 60s susturma!
        let threshold: Int
        if group.ecu == .ecm && !isPermanentRejection {
            threshold = ecmTransientFailureThreshold
        } else {
            threshold = groupFailureThreshold
        }

        let gCount = (groupFailureCount[group.key] ?? 0) + 1
        if gCount >= threshold {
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

    /// Tüm 11 Clio IV modülünden salt-okunur arıza kodu (DTC) taraması yapar (OBD 03/07 + PyREN UDS 19 02 AF)
    func scanAllDTCs(progressHandler: (@Sendable (ECUModule, Int, Int) -> Void)? = nil) async -> [ECUDTCReport] {
        await acquireGate()
        defer { releaseGate() }

        var reports: [ECUDTCReport] = []
        let allModules = ECUModule.allCases
        let total = allModules.count

        for (idx, ecu) in allModules.enumerated() {
            if Task.isCancelled { break }
            progressHandler?(ecu, idx + 1, total)
            var found: [DTCEntry] = []
            var note = "Temiz — Arıza kaydı yok"
            var state: ECUDTCScanState = .clean

            do {
                try await configureTargetLocked(ecu: ecu, requiresFlowControl: true)
                // PyREN CLIP resmi gerçek arıza maskesi (1902AF): 0x10/0x40 testNotCompleted bitlerini ve BUFFER FULL taşmasını önler
                let udsRaw = try await sendGuardedLocked("1902AF", timeout: 2.2)
                let udsEntries = try ISOTPParser.parseUDSDTCs(from: udsRaw, ecu: ecu)
                noteValidBusReplyLocked()
                found.append(contentsOf: udsEntries)
                state = .clean
            } catch ISOTPError.noData {
                note = "Yanıt vermedi (uyku veya opsiyonel modül)"
                state = .noResponse
            } catch ISOTPError.negativeResponse(let sid, let nrc) {
                noteValidBusReplyLocked()
                note = String(format: "UDS DTC okuma desteklenmedi (7F %02X %02X)", sid, nrc)
                state = .unsupported
            } catch {
                note = "Okuma hatası: \(error.localizedDescription)"
                state = .error
            }

            // Motor beyninde standart OBD Mod 03 (Onaylı) ve Mod 07 (Bekleyen) kontrolü
            if ecu == .ecm {
                if let raw03 = try? await sendGuardedLocked("03", timeout: 2.0),
                   let obd03 = try? ISOTPParser.parseOBDDTCs(from: raw03, isPending: false, ecu: .ecm) {
                    noteValidBusReplyLocked()
                    if state == .error || state == .noResponse || state == .unsupported {
                        state = .clean
                        note = "Temiz — Arıza kaydı yok"
                    }
                    for item in obd03 where !found.contains(where: { $0.code == item.code }) {
                        found.append(item)
                    }
                }
                if let raw07 = try? await sendGuardedLocked("07", timeout: 2.0),
                   let obd07 = try? ISOTPParser.parseOBDDTCs(from: raw07, isPending: true, ecu: .ecm) {
                    noteValidBusReplyLocked()
                    if state == .error || state == .noResponse || state == .unsupported {
                        state = .clean
                        note = "Temiz — Arıza kaydı yok"
                    }
                    for item in obd07 where !found.contains(where: { $0.code == item.code }) {
                        found.append(item)
                    }
                }
            }

            if !found.isEmpty {
                note = "\(found.count) adet arıza kaydı bulundu"
                state = .faultsFound
            }

            reports.append(
                ECUDTCReport(
                    ecu: ecu,
                    entries: found,
                    statusNote: note,
                    scannedAt: Date(),
                    scanState: state
                )
            )
        }

        return reports
    }

    // MARK: - Serialization Gate & Transport Helpers

    func acquireGate() async {
        if !isGateLocked {
            isGateLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            gateWaiters.append(continuation)
        }
    }

    func releaseGate() {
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

    func configureTargetLocked(ecu: ECUModule, requiresFlowControl: Bool) async throws {
        // PyREN / Car Scanner AT optimizasyonu:
        // ECU değiştiğinde ATSH + ATCRA + ATFCSH bir kez ayarlanır, ATFCSM1 açık tutulur (tur içi ATFCSM0/1 trafiği sıfır).
        if activeECU != ecu {
            _ = try await sendGuardedLocked("ATSH\(ecu.txHeader)", timeout: 1.0)
            _ = try await sendGuardedLocked("ATCRA\(ecu.rxHeader)", timeout: 1.0)
            _ = try await sendGuardedLocked("ATFCSH\(ecu.txHeader)", timeout: 1.0)
            activeECU = ecu
            if activeFlowControlKey != "ON" {
                _ = try await sendGuardedLocked("ATFCSM1", timeout: 1.0)
                activeFlowControlKey = "ON"
            }
        } else if requiresFlowControl && activeFlowControlKey != "ON" {
            _ = try await sendGuardedLocked("ATFCSH\(ecu.txHeader)", timeout: 1.0)
            _ = try await sendGuardedLocked("ATFCSM1", timeout: 1.0)
            activeFlowControlKey = "ON"
        }
    }

    func sendGuardedLocked(_ command: String, timeout: TimeInterval) async throws -> String {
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

    /// Yalnızca EDC17C84 Motor Beyni (.ecm / 7E0) hedefindeyken kapalı `DPFServiceCommand` enum üyelerini gönderir.
    /// Genel telemetri hattındaki `isAllowedCommand` salt-okunur kilidini gevşetmez; başka hiçbir ECU veya serbest metin komutu kabul etmez.
    func sendDPFServiceCommandLocked(_ command: DPFServiceCommand, timeout: TimeInterval) async throws -> String {
        guard activeECU == .ecm else {
            appendLog(direction: "BLOCKED", message: "\(command.rawHexCommand) (hedef ECM 7E0 degil)")
            throw TransportError.commandBlocked(command.rawHexCommand)
        }
        let rawHex = command.rawHexCommand
        appendLog(direction: "SVC-TX", message: rawHex)
        let response = try await transport.sendCommand(rawHex, timeout: timeout)
        let compactRX = response
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " | ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        appendLog(direction: "SVC-RX", message: compactRX)
        markECUCommunicationEstablished()
        return response
    }

    private func appendLog(direction: String, message: String) {
        logs.append(OBDLogEntry(direction: direction, message: message))
        if logs.count > maxLogEntries {
            logs.removeFirst(logs.count - maxLogEntries)
        }
    }
}
