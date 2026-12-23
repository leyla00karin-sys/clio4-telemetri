import Foundation

enum DPFServiceError: Error, LocalizedError, Equatable, Sendable {
    case ecuNotCompatible(String)
    case sessionRejected(String)
    case routineRejected(String)
    case unexpectedResponse(String)
    case communicationFailed(String)

    var errorDescription: String? {
        switch self {
        case .ecuNotCompatible(let msg):
            return "Uyumsuz ECU: \(msg)"
        case .sessionRejected(let msg):
            return "Teşhis oturumu (10 03) açılamadı: \(msg)"
        case .routineRejected(let msg):
            return "ECU rejenerasyon komutunu reddetti: \(msg)"
        case .unexpectedResponse(let msg):
            return "Beklenmeyen ECU yanıtı: \(msg)"
        case .communicationFailed(let msg):
            return "OBD iletişim hatası: \(msg)"
        }
    }
}

struct DPFServiceSessionInfo: Equatable, Sendable {
    let isCompatibleEDC17C84: Bool
    let softwareLabel: String?
}

extension ELM327Session {
    /// PyREN CLIP `SC017` senaryosunun izlediği tüm `7E0` sensör kimlikleri (15 sensör — hiçbiri başka ECU'ya geçmez)
    nonisolated static let dpfServiceWizardSensorIDs: [String] = [
        "ecm_engine_state",
        "ecm_ext_safety_auth",
        "ecm_dpf_static_phase",
        "ecm_dpf_regen_cmd",
        "ecm_dpf_static_progress",
        "ecm_dpf_soot",
        "ecm_rpm",
        "ecm_speed",
        "ecm_coolant_temp",
        "ecm_turbine_temp",
        "ecm_dpf_temp",
        "ecm_dpf_temp_target",
        "ecm_dpf_diff_press",
        "ecm_alt_power_w",
        "ecm_oil_dilution"
    ]

    /// `7E0` (EDC17C84) üzerinde `10 03` Extended Diagnostic Session açar ve 4 zorunlu `SC017` DID'inin pozitif yanıt verdiğini doğrular.
    func prepareDPFServiceSession() async throws -> DPFServiceSessionInfo {
        await acquireGate()
        defer { releaseGate() }

        do {
            try await configureTargetLocked(ecu: .ecm, requiresFlowControl: true)
        } catch {
            throw DPFServiceError.communicationFailed(error.localizedDescription)
        }

        // Servis el sıkışması için geçici geniş adaptör zaman aşımı (PyREN mod_elm.py: ATSTFF), çıkışta ATAT2 + ATST19 geri yüklenir
        await setExtendedServiceTimingLocked(enabled: true)
        var sessionOpened = false
        do {
            try await openExtendedDiagnosticSessionLocked()
            sessionOpened = true
        } catch {
            await setExtendedServiceTimingLocked(enabled: false)
            throw error
        }
        await setExtendedServiceTimingLocked(enabled: false)
        guard sessionOpened else {
            throw DPFServiceError.sessionRejected("Oturum yanıtı alınamadı")
        }

        // Opsiyonel OEM yazılım / parça numarası etiketi (22F194 / 22F187)
        var swLabel: String?
        if let rawSW = try? await sendGuardedLocked(IdentityDID.softwareNumber.rawValue, timeout: 1.4),
           let payloadSW = try? ISOTPParser.extractPayload(forPID: IdentityDID.softwareNumber.rawValue, from: rawSW),
           let decodedSW = ECUIdentityDecoder.decodePayload(payloadSW, for: .softwareNumber) {
            swLabel = decodedSW
        } else if let rawPN = try? await sendGuardedLocked(IdentityDID.partNumber.rawValue, timeout: 1.4),
                  let payloadPN = try? ISOTPParser.extractPayload(forPID: IdentityDID.partNumber.rawValue, from: rawPN),
                  let decodedPN = ECUIdentityDecoder.decodePayload(payloadPN, for: .partNumber) {
            swLabel = decodedPN
        }

        // EDC17C84 SC017 imzası: 222010, 222166, 222434 ve 22242C DID'lerinin tamamı pozitif `62` yanıtı dönmeli
        let mandatoryPIDs = ["222010", "222166", "222434", "22242C"]
        var verifiedCount = 0
        for pid in mandatoryPIDs {
            if let raw = try? await sendGuardedLocked("\(pid) 1", timeout: 1.2),
               (try? ISOTPParser.extractPayload(forPID: pid, from: raw)) != nil {
                verifiedCount += 1
            } else if let rawFallback = try? await sendGuardedLocked(pid, timeout: 1.4),
                      (try? ISOTPParser.extractPayload(forPID: pid, from: rawFallback)) != nil {
                verifiedCount += 1
            }
        }

        return DPFServiceSessionInfo(
            isCompatibleEDC17C84: verifiedCount == mandatoryPIDs.count,
            softwareLabel: swLabel
        )
    }

    /// `7E0` üzerindeki `10 03` oturumunu canlı tutmak için `3E 00` (TesterPresent) gönderir; oturum düşmüşse `10 03` yeniler.
    func sendDPFServiceKeepAlive() async {
        await acquireGate()
        defer { releaseGate() }

        guard (try? await configureTargetLocked(ecu: .ecm, requiresFlowControl: true)) != nil else {
            return
        }

        do {
            let raw = try await sendDPFServiceCommandLocked(.testerPresent, timeout: 1.2)
            let bytes = try ISOTPParser.extractResponseBytes(from: raw)
            if bytes.first != 0x7E {
                try? await openExtendedDiagnosticSessionLocked()
            }
        } catch ISOTPError.negativeResponse {
            try? await openExtendedDiagnosticSessionLocked()
        } catch {
            // Geçici tekil yanıtsızlıkta bir sonraki döngü tekrar dener
        }
    }

    /// CLIP `SC017` (`VP266` / `Service 970`) Statik DPF Rejenerasyonu başlatma komutu (`31 01 02 0D` + hızlı `31 03 02 0D` teyidi).
    /// Arayüzü ve Acil Durdur butonunu kilitlememek için en fazla 3 kısa teyit turu (`3 x 250 ms`) yapar.
    func startStaticDPFRegeneration() async throws {
        await acquireGate()
        defer { releaseGate() }

        do {
            try await configureTargetLocked(ecu: .ecm, requiresFlowControl: true)
        } catch {
            throw DPFServiceError.communicationFailed(error.localizedDescription)
        }

        await setExtendedServiceTimingLocked(enabled: true)
        do {
            try await openExtendedDiagnosticSessionLocked()

            let startRaw = try await sendDPFServiceCommandLocked(.startRegen, timeout: 3.5)
            let startBytes = try ISOTPParser.extractResponseBytes(from: startRaw)
            guard let initialStatus = DPFRoutineControlStatus.parse(
                responseBytes: startBytes,
                expectedSubFunctions: [0x01, 0x03]
            ) else {
                let hex = startBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                await setExtendedServiceTimingLocked(enabled: false)
                throw DPFServiceError.unexpectedResponse(hex)
            }

            switch initialStatus {
            case .abortedOrDisabled:
                await setExtendedServiceTimingLocked(enabled: false)
                throw DPFServiceError.routineRejected("Komut imkansız (71 .. 02 0D 31) — Ön koşulları kontrol edin.")
            case .completed:
                await setExtendedServiceTimingLocked(enabled: false)
                return
            case .running:
                // PyREN Service 970 Repeat (nextDelay = 250 ms): erken 0x31 iptali olup olmadığını 3 hızlı turda doğrula
                for _ in 0..<3 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    let pollRaw = try await sendDPFServiceCommandLocked(.queryRegenStatus, timeout: 2.0)
                    let pollBytes = try ISOTPParser.extractResponseBytes(from: pollRaw)
                    if let pollStatus = DPFRoutineControlStatus.parse(
                        responseBytes: pollBytes,
                        expectedSubFunctions: [0x01, 0x03]
                    ) {
                        switch pollStatus {
                        case .abortedOrDisabled:
                            await setExtendedServiceTimingLocked(enabled: false)
                            throw DPFServiceError.routineRejected("Rutin başlatma sırasında ECU tarafından iptal edildi (0x31).")
                        case .completed:
                            await setExtendedServiceTimingLocked(enabled: false)
                            return
                        case .running:
                            continue
                        }
                    }
                }
                await setExtendedServiceTimingLocked(enabled: false)
            }
        } catch let dpfErr as DPFServiceError {
            await setExtendedServiceTimingLocked(enabled: false)
            throw dpfErr
        } catch let isoErr as ISOTPError {
            await setExtendedServiceTimingLocked(enabled: false)
            throw DPFServiceError.routineRejected(Self.describeServiceISOTPError(isoErr))
        } catch {
            await setExtendedServiceTimingLocked(enabled: false)
            throw DPFServiceError.communicationFailed(error.localizedDescription)
        }
    }

    /// CLIP `SC017` (`VP267` / `Service 971`) Acil Durdurma komutu (`31 02 02 0D 30`, uzunluk/aralık hatasında otomatik `31 02 02 0D` yedeğiyle).
    func stopStaticDPFRegeneration() async throws {
        await acquireGate()
        defer { releaseGate() }

        do {
            try await configureTargetLocked(ecu: .ecm, requiresFlowControl: true)
        } catch {
            throw DPFServiceError.communicationFailed(error.localizedDescription)
        }

        await setExtendedServiceTimingLocked(enabled: true)
        do {
            // Oturum düşmüş olsa bile durdurma komutunun kabul edilmesi için önce 10 03 tazele
            try? await openExtendedDiagnosticSessionLocked()

            var stopBytes: [UInt8]
            do {
                let rawPrimary = try await sendDPFServiceCommandLocked(.stopRegenPrimary, timeout: 3.0)
                stopBytes = try ISOTPParser.extractResponseBytes(from: rawPrimary)
            } catch ISOTPError.negativeResponse(let sid, let nrc) where sid == 0x31 && (nrc == 0x13 || nrc == 0x31) {
                // Diğer EDC17C84 kalibrasyonları (FG0111706 / FG0111422) için 4-byte `3102020D` otomatik yedek
                let rawFallback = try await sendDPFServiceCommandLocked(.stopRegenFallback, timeout: 3.0)
                stopBytes = try ISOTPParser.extractResponseBytes(from: rawFallback)
            }

            if let status = DPFRoutineControlStatus.parse(
                responseBytes: stopBytes,
                expectedSubFunctions: [0x02, 0x03]
            ) {
                if status == .running {
                    for _ in 0..<4 {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard let repRaw = try? await sendDPFServiceCommandLocked(.queryStopStatus, timeout: 2.0),
                              let repBytes = try? ISOTPParser.extractResponseBytes(from: repRaw),
                              let repStatus = DPFRoutineControlStatus.parse(
                                  responseBytes: repBytes,
                                  expectedSubFunctions: [0x02, 0x03]
                              ) else {
                            break
                        }
                        if repStatus != .running {
                            break
                        }
                    }
                }
                await setExtendedServiceTimingLocked(enabled: false)
                return
            }

            let hex = stopBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            await setExtendedServiceTimingLocked(enabled: false)
            throw DPFServiceError.unexpectedResponse(hex)
        } catch let dpfErr as DPFServiceError {
            await setExtendedServiceTimingLocked(enabled: false)
            throw dpfErr
        } catch let isoErr as ISOTPError {
            await setExtendedServiceTimingLocked(enabled: false)
            throw DPFServiceError.routineRejected(Self.describeServiceISOTPError(isoErr))
        } catch {
            await setExtendedServiceTimingLocked(enabled: false)
            throw DPFServiceError.communicationFailed(error.localizedDescription)
        }
    }

    /// Sihirbaz kapatılırken `7E0` beynini standart oturuma (`10 01`) döndürür ve hızlı telemetri zamanlamasını geri yükler.
    func endDPFServiceSession() async {
        await acquireGate()
        defer { releaseGate() }

        if (try? await configureTargetLocked(ecu: .ecm, requiresFlowControl: true)) != nil {
            await setExtendedServiceTimingLocked(enabled: true)
            _ = try? await sendDPFServiceCommandLocked(.defaultSession, timeout: 1.5)
            await setExtendedServiceTimingLocked(enabled: false)
        }
    }

    // MARK: - Internal Helpers

    private func openExtendedDiagnosticSessionLocked() async throws {
        do {
            let raw = try await sendDPFServiceCommandLocked(.extendedSession, timeout: 2.0)
            let bytes = try ISOTPParser.extractResponseBytes(from: raw)
            guard bytes.count >= 2, bytes[0] == 0x50, bytes[1] == 0x03 else {
                let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                throw DPFServiceError.sessionRejected("Beklenen 50 03 yerine \(hex)")
            }
        } catch let dpfErr as DPFServiceError {
            throw dpfErr
        } catch let isoErr as ISOTPError {
            throw DPFServiceError.sessionRejected(Self.describeServiceISOTPError(isoErr))
        } catch {
            throw DPFServiceError.communicationFailed(error.localizedDescription)
        }
    }

    private func setExtendedServiceTimingLocked(enabled: Bool) async {
        if enabled {
            _ = try? await sendGuardedLocked("ATSTFF", timeout: 1.0)
        } else {
            _ = try? await sendGuardedLocked("ATAT2", timeout: 1.0)
            _ = try? await sendGuardedLocked("ATST19", timeout: 1.0)
        }
    }

    nonisolated private static func describeServiceISOTPError(_ error: ISOTPError) -> String {
        if case .negativeResponse(_, let nrc) = error {
            switch nrc {
            case 0x12: return "Alt fonksiyon desteklenmiyor (NRC 0x12)"
            case 0x13: return "Mesaj uzunluğu veya biçimi geçersiz (NRC 0x13)"
            case 0x22: return "Çalıştırma koşulları uygun değil (NRC 0x22 — Motor, hız veya sıcaklık koşulu eksik)"
            case 0x24: return "İstek sırası hatası (NRC 0x24)"
            case 0x31: return "İstek aralık dışında (NRC 0x31)"
            case 0x33: return "Güvenlik erişimi reddedildi (NRC 0x33)"
            case 0x72: return "İşlem hatası (NRC 0x72)"
            case 0x7E, 0x7F: return "Aktif teşhis oturumunda desteklenmiyor (NRC \(String(format: "0x%02X", nrc)))"
            default: return error.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
