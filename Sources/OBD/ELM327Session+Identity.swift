import Foundation

struct QuickECMSummary: Equatable, Sendable {
    let vin: String?
    let calibrationID: String?
    let ecuName: String
    let isECUConnected: Bool
}

extension ELM327Session {
    /// Bağlantı kurulduktan hemen sonra (Car Scanner Pro gibi) ECM'den tek atomik kapı altında VIN ve Kalibrasyon ID okur.
    func readQuickECMSummary() async -> QuickECMSummary {
        await acquireGate()
        defer { releaseGate() }

        do {
            try await configureTargetLocked(ecu: .ecm, requiresFlowControl: true)
        } catch {
            return QuickECMSummary(vin: nil, calibrationID: nil, ecuName: "ECM - EDC17C84", isECUConnected: false)
        }

        var responded = false
        var vinText: String?
        var calText: String?

        if let rawVIN = try? await sendGuardedLocked(IdentityDID.vin.rawValue, timeout: 1.5),
           let payload = try? ISOTPParser.extractPayload(forPID: IdentityDID.vin.rawValue, from: rawVIN) {
            responded = true
            vinText = ECUIdentityDecoder.decodePayload(payload, for: .vin)
        } else if let raw2181 = try? await sendGuardedLocked("2181", timeout: 1.5),
                  let payload = try? ISOTPParser.extractPayload(forPID: "2181", from: raw2181),
                  let vinField = ECUIdentityDecoder.decodeRenault2181VIN(payload) {
            responded = true
            vinText = vinField.value
        }

        for calDID in [IdentityDID.calibrationRef, IdentityDID.softwareNumber] where calText == nil {
            if let rawCal = try? await sendGuardedLocked(calDID.rawValue, timeout: 1.5),
               let payload = try? ISOTPParser.extractPayload(forPID: calDID.rawValue, from: rawCal) {
                responded = true
                calText = ECUIdentityDecoder.decodePayload(payload, for: calDID)
            }
        }

        if !responded {
            // Yedek canlı iletişim doğrulaması (222002 RPM)
            if let rawRPM = try? await sendGuardedLocked("222002 1", timeout: 1.0),
               (try? ISOTPParser.extractPayload(forPID: "222002", from: rawRPM)) != nil {
                responded = true
            }
        }

        if responded {
            markECUCommunicationEstablished()
        }

        return QuickECMSummary(
            vin: vinText,
            calibrationID: calText,
            ecuName: "ECM-EngineControl (EDC17C84)",
            isECUConnected: responded
        )
    }

    /// Tüm 11 Clio IV Ph2 ECU modülünden salt-okunur UDS 22F1xx + Renault DiagOnCAN 2180/2181 kimlik bilgilerini
    /// ve EDC17C84 (ECM) için doğrulanmış enjektör IMA kodlarını (22FDC5/22FD0E/22FD0F/22FD10) atomik kilit altında okur.
    func scanAllECUIdentities(
        progressHandler: (@Sendable (ECUModule, Int, Int) -> Void)? = nil
    ) async -> [ECUIdentityRecord] {
        await acquireGate()
        defer { releaseGate() }

        var records: [ECUIdentityRecord] = []
        let allModules = ECUModule.allCases
        let total = allModules.count

        for (idx, ecu) in allModules.enumerated() {
            if Task.isCancelled { break }
            progressHandler?(ecu, idx + 1, total)
            let record = await scanECUIdentityLocked(for: ecu)
            records.append(record)
        }

        return records
    }

    /// Tek bir ECU modülünün UDS 22F1xx + Renault 2180/2181 kimlik kayıtlarını salt-okunur okur.
    func scanECUIdentity(
        for ecu: ECUModule,
        resetFlowControlAfter: Bool = true
    ) async -> ECUIdentityRecord {
        await acquireGate()
        defer { releaseGate() }
        return await scanECUIdentityLocked(for: ecu)
    }

    private func scanECUIdentityLocked(for ecu: ECUModule) async -> ECUIdentityRecord {
        var fields: [ECUIdentityField] = []
        var imaCodes: [InjectorIMACode] = []
        var negativeResponseCount = 0
        var consecutiveNoData = 0
        var anyBusReply = false
        var usedRenault218xFallback = false

        do {
            try await configureTargetLocked(ecu: ecu, requiresFlowControl: true)
        } catch {
            return ECUIdentityRecord(
                ecu: ecu,
                status: .noResponse,
                fields: [],
                injectorIMACodes: [],
                noteTR: "CAN hedefi ayarlanamadı",
                scannedAt: Date()
            )
        }

        for (didIndex, did) in IdentityDID.allCases.enumerated() {
            if Task.isCancelled { break }

            // İlk 2 temel DID'de (F187 + F190) hiçbir yanıt yoksa ECU uykuda veya yalnızca 2180/2181 destekliyordur -> hızlı geç
            if didIndex >= 2 && !anyBusReply && consecutiveNoData >= 2 {
                break
            }

            do {
                let raw = try await sendGuardedLocked(did.rawValue, timeout: 1.6)
                let payload = try ISOTPParser.extractPayload(forPID: did.rawValue, from: raw)
                anyBusReply = true
                consecutiveNoData = 0

                if let decoded = ECUIdentityDecoder.decodePayload(payload, for: did) {
                    fields.append(
                        ECUIdentityField(
                            did: did,
                            value: decoded,
                            rawHex: ECUIdentityDecoder.rawHex(from: payload),
                            sourceCommand: did.rawValue
                        )
                    )
                }
            } catch ISOTPError.negativeResponse {
                // 7F 22 xx: ECU uyanık fakat bu 22F1xx DID'ini desteklemiyor (örn. BCM/ABS/HFM 2180 kullanır)
                anyBusReply = true
                consecutiveNoData = 0
                negativeResponseCount += 1
            } catch ISOTPError.noData {
                consecutiveNoData += 1
            } catch {
                consecutiveNoData += 1
            }
        }

        // Renault DiagOnCAN 2180 (Identification.RenaultR2) & 2181 (VIN) salt-okunur geri dönüşü:
        // Clio IV Ph2'de BCM (745), ABS (740), HFM (799), Cluster (743), EPS (742), Klima (744), EMM (74D) ve MediaNav (712)
        // kimlik/VIN bilgilerinin tamamını veya büyük bölümünü 2180 + 2181 servislerinden sunar.
        let needs2180 = !Task.isCancelled && fields.count < 3 && (anyBusReply || consecutiveNoData <= 2)
        if needs2180 {
            do {
                let raw2180 = try await sendGuardedLocked("2180", timeout: 1.8)
                let payload2180 = try ISOTPParser.extractPayload(forPID: "2180", from: raw2180)
                anyBusReply = true
                let decoded2180 = ECUIdentityDecoder.decodeRenault2180(payload2180, ecu: ecu)
                for candidate in decoded2180 where !fields.contains(where: { $0.did == candidate.did }) {
                    fields.append(candidate)
                    usedRenault218xFallback = true
                }
            } catch ISOTPError.negativeResponse {
                anyBusReply = true
            } catch {
                // 2180 desteklenmiyorsa mevcut 22F1xx alanlarıyla devam et
            }
        }

        let hasVIN = fields.contains(where: { $0.did == .vin })
        if !hasVIN && anyBusReply && !Task.isCancelled {
            if let raw2181 = try? await sendGuardedLocked("2181", timeout: 1.8),
               let payload2181 = try? ISOTPParser.extractPayload(forPID: "2181", from: raw2181),
               let vinField = ECUIdentityDecoder.decodeRenault2181VIN(payload2181) {
                fields.append(vinField)
                usedRenault218xFallback = true
            }
        }

        if anyBusReply {
            markECUCommunicationEstablished()
        }

        // Alanları standart IdentityDID.allCases sırasına göre diz
        let orderMap = Dictionary(uniqueKeysWithValues: IdentityDID.allCases.enumerated().map { ($1, $0) })
        fields.sort { (orderMap[$0.did] ?? 99) < (orderMap[$1.did] ?? 99) }

        // Motor Beyni (EDC17C84) yanıt verdiyse doğrulanmış Enjektör IMA kodlarını (ID009..ID012) oku
        if ecu == .ecm && anyBusReply && !Task.isCancelled {
            for imaDID in InjectorIMADID.allCases {
                if Task.isCancelled { break }
                do {
                    let raw = try await sendGuardedLocked(imaDID.command, timeout: 1.6)
                    let payload = try ISOTPParser.extractPayload(forPID: imaDID.command, from: raw)
                    if let code = ECUIdentityDecoder.decodeIMACode(payload) {
                        imaCodes.append(
                            InjectorIMACode(
                                cylinder: imaDID.rawValue,
                                did: imaDID.didCode,
                                code: code,
                                rawHex: ECUIdentityDecoder.rawHex(from: payload)
                            )
                        )
                    }
                } catch {
                    continue
                }
            }
        }

        let status: ECUIdentityReadStatus
        let note: String
        if !fields.isEmpty {
            let protoSuffix = usedRenault218xFallback ? " (DiagOnCAN 2180/81)" : ""
            if fields.count >= 4 {
                status = .responded
                note = "\(fields.count) kimlik alanı okundu\(protoSuffix)" + (imaCodes.isEmpty ? "" : " · \(imaCodes.count) IMA")
            } else {
                status = .partial
                note = "\(fields.count) alan okundu\(protoSuffix)"
            }
        } else if anyBusReply {
            status = .partial
            note = "ECU yanıt verdi, ancak kimlik alanları desteklenmedi"
        } else {
            status = .noResponse
            note = "Yanıt vermedi (uyku veya opsiyonel modül)"
        }

        return ECUIdentityRecord(
            ecu: ecu,
            status: status,
            fields: fields,
            injectorIMACodes: imaCodes,
            noteTR: note,
            scannedAt: Date()
        )
    }
}
