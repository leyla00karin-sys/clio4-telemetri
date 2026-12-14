import Foundation

extension ELM327Session {
    /// Tüm 11 Clio IV Ph2 ECU modülünden salt-okunur UDS 22F1xx kimlik & yazılım bilgilerini
    /// ve EDC17C84 (ECM) için doğrulanmış enjektör IMA kodlarını (22FDC5/22FD0E/22FD0F/22FD10) okur.
    func scanAllECUIdentities(
        progressHandler: (@Sendable (ECUModule, Int, Int) -> Void)? = nil
    ) async -> [ECUIdentityRecord] {
        var records: [ECUIdentityRecord] = []
        let allModules = ECUModule.allCases
        let total = allModules.count

        for (idx, ecu) in allModules.enumerated() {
            if Task.isCancelled { break }
            progressHandler?(ecu, idx + 1, total)
            let record = await scanECUIdentity(for: ecu, resetFlowControlAfter: false)
            records.append(record)
        }

        // Flow control'ü temizle
        activeFlowControlKey = nil
        _ = try? await sendGuarded("ATFCSM0", timeout: 1.0)
        return records
    }

    /// Tek bir ECU modülünün UDS 22F1xx kimlik kayıtlarını salt-okunur okur.
    func scanECUIdentity(
        for ecu: ECUModule,
        resetFlowControlAfter: Bool = true
    ) async -> ECUIdentityRecord {
        var fields: [ECUIdentityField] = []
        var imaCodes: [InjectorIMACode] = []
        var negativeResponseCount = 0
        var consecutiveNoData = 0
        var anyBusReply = false

        do {
            try await configureTarget(ecu: ecu, requiresFlowControl: true)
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

            // İlk 2 temel DID'de (F187 + F190) hiçbir yanıt yoksa ECU uykuda/yoktur -> hızlı geç
            if didIndex >= 2 && !anyBusReply && consecutiveNoData >= 2 {
                break
            }

            do {
                let raw = try await sendGuarded(did.rawValue, timeout: 1.6)
                let payload = try ISOTPParser.extractPayload(forPID: did.rawValue, from: raw)
                anyBusReply = true
                consecutiveNoData = 0

                if let decoded = ECUIdentityDecoder.decodePayload(payload, for: did) {
                    fields.append(
                        ECUIdentityField(
                            did: did,
                            value: decoded,
                            rawHex: ECUIdentityDecoder.rawHex(from: payload)
                        )
                    )
                }
            } catch ISOTPError.negativeResponse {
                // 7F 22 xx: ECU uyanık fakat bu DID'i desteklemiyor -> diğer DID'lere devam et
                anyBusReply = true
                consecutiveNoData = 0
                negativeResponseCount += 1
            } catch ISOTPError.noData {
                consecutiveNoData += 1
            } catch {
                // Tek bir DID hatası tüm ECU taramasını durdurmamalı
                consecutiveNoData += 1
            }
        }

        // Motor Beyni (EDC17C84) yanıt verdiyse doğrulanmış Enjektör IMA kodlarını (ID009..ID012) oku
        if ecu == .ecm && anyBusReply && !Task.isCancelled {
            for imaDID in InjectorIMADID.allCases {
                if Task.isCancelled { break }
                do {
                    let raw = try await sendGuarded(imaDID.command, timeout: 1.6)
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
                    // Desteklenmeyen veya geçici hata -> diğer silindirlere devam
                    continue
                }
            }
        }

        if resetFlowControlAfter {
            activeFlowControlKey = nil
            _ = try? await sendGuarded("ATFCSM0", timeout: 1.0)
        }

        let status: ECUIdentityReadStatus
        let note: String
        if !fields.isEmpty {
            if fields.count >= 4 {
                status = .responded
                note = "\(fields.count) kimlik alanı okundu" + (imaCodes.isEmpty ? "" : " · \(imaCodes.count) IMA")
            } else {
                status = .partial
                note = "\(fields.count) alan okundu (\(negativeResponseCount) desteklenmedi)"
            }
        } else if anyBusReply {
            status = .partial
            note = "ECU yanıt verdi, ancak 22F1xx alanları desteklenmedi"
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
