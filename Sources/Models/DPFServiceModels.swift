import Foundation

/// Yalnızca EDC17C84 Motor Beyni (`7E0`) üzerinde çalışabilen kapalı, tip-güvenli UDS servis komutları (CLIP SC017)
enum DPFServiceCommand: String, CaseIterable, Sendable {
    case extendedSession = "1003"
    case defaultSession = "1001"
    case testerPresent = "3E00"
    case startRegen = "3101020D"
    case queryRegenStatus = "3103020D"
    case stopRegenPrimary = "3102020D30"
    case stopRegenFallback = "3102020D"
    case queryStopStatus = "3103020D32"

    var rawHexCommand: String { rawValue }

    /// Uzun sürebilecek RoutineControl (0x31) ve Session (0x10) komutlarında geçici `ATSTFF` zaman aşımı kullanılmalı mı?
    var requiresExtendedAdapterTimeout: Bool {
        switch self {
        case .testerPresent:
            return false
        case .extendedSession, .defaultSession, .startRegen, .queryRegenStatus, .stopRegenPrimary, .stopRegenFallback, .queryStopStatus:
            return true
        }
    }
}

/// Bosch EDC17C84 UDS RoutineControl (0x31 -> 0x71) `RoutineStatusRecord` (5. byte alt nibble) çözümlemesi
enum DPFRoutineControlStatus: Equatable, Sendable {
    case completed          // 0x30 (low nibble 0) veya 4-byte 71 01/02 02 0D
    case abortedOrDisabled  // 0x31 (low nibble 1) veya 71 02 04 ("COMMAND IMPOSSIBLE")
    case running            // 0x32 (low nibble 2) veya 4-byte 71 03 02 0D ("RepeatInProgress")

    /// Ham UDS yanıt byte dizisinden (`[0x71, ...]`) `0x020D` DPF rejenerasyon rutin durumunu ayrıştırır.
    /// Not: `7101020D31` (Red) ile `7101020D30` (Kabul) ön-ek çakışmasını önlemek için önce 5. byte alt nibble'ı kontrol edilir.
    static func parse(responseBytes: [UInt8], expectedSubFunctions: Set<UInt8>) -> DPFRoutineControlStatus? {
        guard responseBytes.first == 0x71 else { return nil }

        // PyREN Service 971 (VP267 Durdur) özel 3-byte durum yanıtı: 71 02 04
        if responseBytes.count >= 3,
           responseBytes[1] == 0x02,
           responseBytes[2] == 0x04,
           expectedSubFunctions.contains(0x02) {
            return .abortedOrDisabled
        }

        guard responseBytes.count >= 4 else { return nil }
        let subFunc = responseBytes[1]
        guard expectedSubFunctions.contains(subFunc),
              responseBytes[2] == 0x02,
              responseBytes[3] == 0x0D else {
            return nil
        }

        if responseBytes.count >= 5 {
            let lowNibble = responseBytes[4] & 0x0F
            switch lowNibble {
            case 0x01:
                return .abortedOrDisabled
            case 0x02:
                return .running
            case 0x00:
                return .completed
            default:
                return subFunc == 0x03 ? .running : .completed
            }
        }

        // 4-byte yanıt (örn. 71 03 02 0D -> RepeatInProgress, 71 01/02 02 0D -> Completed)
        return subFunc == 0x03 ? .running : .completed
    }
}

/// DID `222010` (`ET038` / Bosch `Vsx_eng`) Motor çalışma durumu
enum DPFEngineRunState: Int, Equatable, Sendable {
    case stopped = 0x00     // 0  - Motor kapalı
    case cranking = 0x10    // 16 - Marş basılıyor
    case stalled = 0x20     // 32 - Stop etmiş (Cale)
    case running = 0x30     // 48 - Motor çalışıyor (Tournant / Autonomous)
    case unknown = -1

    init(rawByteValue: Double?) {
        guard let v = rawByteValue else {
            self = .unknown
            return
        }
        let code = Int(v.rounded())
        self = DPFEngineRunState(rawValue: code) ?? .unknown
    }

    var labelTR: String {
        switch self {
        case .stopped: return "Kapalı"
        case .cranking: return "Marşta"
        case .stalled: return "Stop Etmiş"
        case .running: return "Çalışıyor"
        case .unknown: return "Bilinmiyor"
        }
    }

    var isRunning: Bool {
        self == .running
    }
}

/// DID `222434` (`ET702` / Bosch `Vsx_pft_asd_stt`, alt 3 bit `A & 0x07`) Statik DPF Rejenerasyon Fazı
enum DPFStaticRegenPhase: Int, Equatable, Sendable {
    case waiting = 0
    case heating = 1
    case regenerating = 2
    case cooling = 3
    case successful = 4
    case failed = 5
    case unknown = -1

    init(rawMaskedValue: Double?) {
        guard let v = rawMaskedValue else {
            self = .unknown
            return
        }
        let code = Int(v.rounded()) & 0x07
        self = DPFStaticRegenPhase(rawValue: code) ?? .unknown
    }

    var titleTR: String {
        switch self {
        case .waiting: return "Bekleme"
        case .heating: return "Isınma Fazı"
        case .regenerating: return "Temizleme Fazı"
        case .cooling: return "Soğutma Fazı"
        case .successful: return "Temizleme Başarılı"
        case .failed: return "Temizleme Başarısız"
        case .unknown: return "Durum Okunuyor"
        }
    }

    var detailTR: String {
        switch self {
        case .waiting:
            return "ECU rejenerasyon stratejisini hazırlıyor..."
        case .heating:
            return "Motor devri yükseltilerek egzoz ve türbin çalışma sıcaklığına ısıtılıyor."
        case .regenerating:
            return "Yüksek egzoz sıcaklığında partikül filtresindeki kurum yakılıyor."
        case .cooling:
            return "Temizlik tamamlandı; egzoz hattı güvenli sıcaklığa soğutuluyor."
        case .successful:
            return "Partikül filtresinin servis rejenerasyonu başarıyla tamamlandı."
        case .failed:
            return "Partikül filtresi servis rejenerasyonu ECU tarafından sonlandırıldı."
        case .unknown:
            return "ECU durum makinesi verisi bekleniyor."
        }
    }

    var isActiveInECU: Bool {
        switch self {
        case .heating, .regenerating, .cooling:
            return true
        case .waiting, .successful, .failed, .unknown:
            return false
        }
    }

    var isTerminal: Bool {
        self == .successful || self == .failed
    }
}

/// DID `22246D` (`ET824` / Bosch `Vxx_pft_asd_rgn`) Servis Rejenerasyonu Nihai Sonuç / Hata Nedeni
enum DPFStaticRegenResultCode: Int, Equatable, Sendable {
    case waitingForStatus = 0
    case success = 1
    case dpfInletTempTooLow = 2
    case turbineInletTempTooLow = 3
    case dpfInletTempTooHigh = 4
    case coolantTempNotReached = 5
    case diffPressureTooLow = 6
    case engineSpeedOrOverload = 7
    case engineStalled = 8
    case engineSwitchedOff = 9
    case unknown = -1

    init(rawByteValue: Double?) {
        guard let v = rawByteValue else {
            self = .unknown
            return
        }
        let code = Int(v.rounded())
        self = DPFStaticRegenResultCode(rawValue: code) ?? .unknown
    }

    var messageTR: String {
        switch self {
        case .waitingForStatus:
            return "Prosedür uygulama koşulları yerine getirilmedi veya sonuç bekleniyor."
        case .success:
            return "Partikül filtresinin temizlenmesi başarıyla tamamlandı."
        case .dpfInletTempTooLow:
            return "Temizleme başarısız: Partikül filtresi giriş sıcaklığı çok düşük kaldı."
        case .turbineInletTempTooLow:
            return "Temizleme başarısız: Türbin giriş sıcaklığı çok düşük kaldı."
        case .dpfInletTempTooHigh:
            return "Temizleme başarısız: Partikül filtresi giriş sıcaklığı maksimum eşiği aştı (termal koruma)."
        case .coolantTempNotReached:
            return "Temizleme başarısız: Soğutma suyu sıcaklığı gerekli eşiğe ulaşmadı."
        case .diffPressureTooLow:
            return "Temizleme başarısız: Partikül filtresi fark basıncı çok düşük."
        case .engineSpeedOrOverload:
            return "Temizleme başarısız: Motor devri sapması veya partikül filtresi aşırı dolu."
        case .engineStalled:
            return "Temizleme başarısız: İşlem sırasında motor stop etti."
        case .engineSwitchedOff:
            return "Temizleme başarısız: Kontak / motor kapatıldı."
        case .unknown:
            return "Sonuç kodu okunamadı."
        }
    }
}

/// Adım 2'deki tekil canlı ön-koşul satırı
struct DPFPreFlightCheckItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let detail: String
    let isPassed: Bool
}

/// Adım 2'deki tüm ön-koşulların toplu değerlendirme raporu (CLIP SC017 kuralları: `s_masse_suie_actif=1.0g`, `s_masse_suie_max=46.1g`)
struct DPFPreFlightReport: Equatable, Sendable {
    static let minSootGrams: Double = 1.0
    static let maxSootGrams: Double = 46.1
    static let minAlternatorLoadWatts: Double = 1000.0
    static let maxAlternatorLoadWatts: Double = 5000.0

    let items: [DPFPreFlightCheckItem]

    var allPassed: Bool {
        !items.isEmpty && items.allSatisfy(\.isPassed)
    }

    static func evaluate(
        isECUCompatible: Bool,
        ecuSoftwareLabel: String?,
        readings: [String: SensorReading]
    ) -> DPFPreFlightReport {
        func val(_ key: String) -> Double? { readings[key]?.value }

        var list: [DPFPreFlightCheckItem] = []

        // 1. EDC17C84 Uyumluluk
        let swInfo = ecuSoftwareLabel.map { " (\($0))" } ?? ""
        list.append(
            DPFPreFlightCheckItem(
                id: "ecu_compat",
                title: "Motor Beyni (EDC17C84) Doğrulaması",
                detail: isECUCompatible
                    ? "SC017 DPF servis DID'leri doğrulandı\(swInfo)"
                    : "7E0 üzerinde EDC17C84 DPF yanıtı bekleniyor...",
                isPassed: isECUCompatible
            )
        )

        // 2. Motor Çalışıyor (222010 == 0x30 ve RPM > 600)
        let engState = DPFEngineRunState(rawByteValue: val("ecm_engine_state"))
        let rpm = val("ecm_rpm") ?? 0
        let engineOK = engState.isRunning && rpm >= 600
        list.append(
            DPFPreFlightCheckItem(
                id: "engine_running",
                title: "Motor Çalışır Durumda",
                detail: engineOK
                    ? String(format: "Çalışıyor · %.0f RPM", rpm)
                    : "Motor çalışmıyor (\(engState.labelTR), \(String(format: "%.0f", rpm)) RPM) — Motoru çalıştırın",
                isPassed: engineOK
            )
        )

        // 3. Araç Duruyor (Hız < 0.5 km/h)
        let speedOpt = val("ecm_speed")
        let speedOK = speedOpt != nil && (speedOpt ?? 99) < 0.5
        list.append(
            DPFPreFlightCheckItem(
                id: "vehicle_stationary",
                title: "Araç Sabit (0 km/h)",
                detail: speedOK
                    ? "Araç duruyor (0 km/h)"
                    : (speedOpt.map { String(format: "Hız %.1f km/h — Aracı tamamen durdurup boş vitese alın", $0) } ?? "Hız verisi okunuyor..."),
                isPassed: speedOK
            )
        )

        // 4. ECU Güvenlik İzni (222166 Bit 0 == 1)
        let safetyRaw = val("ecm_ext_safety_auth")
        let safetyOK = safetyRaw.map { Int($0.rounded()) == 1 } ?? false
        list.append(
            DPFPreFlightCheckItem(
                id: "ecu_safety_auth",
                title: "ECU Rejenerasyon Güvenlik İzni",
                detail: safetyOK
                    ? "ECU dış kontrol izni aktif (EVET)"
                    : (safetyRaw != nil ? "ECU izin vermiyor (pedal/vites/arıza koşullarını kontrol edin)" : "Güvenlik bayrağı okunuyor..."),
                isPassed: safetyOK
            )
        )

        // 5. Kurum Kütlesi (1.0 g .. 46.1 g — CLIP SCEN_ECRI_FAP5_11733.xml sınırları)
        let sootOpt = val("ecm_dpf_soot")
        let sootOK: Bool
        let sootDetail: String
        if let soot = sootOpt {
            if soot < minSootGrams {
                sootOK = false
                sootDetail = String(format: "%.2f g — Filtre zaten temiz (< %.1f g), servis rejeni gerekmez", soot, minSootGrams)
            } else if soot > maxSootGrams {
                sootOK = false
                sootDetail = String(format: "%.1f g — Maksimum güvenli sınır (%.1f g) aşılmış!", soot, maxSootGrams)
            } else {
                sootOK = true
                sootDetail = String(format: "%.1f g (Uygun aralık: %.0f – %.1f g)", soot, minSootGrams, maxSootGrams)
            }
        } else {
            sootOK = false
            sootDetail = "DPF kurum kütlesi okunuyor..."
        }
        list.append(
            DPFPreFlightCheckItem(
                id: "soot_range",
                title: "DPF Kurum Yükü Sınırı",
                detail: sootDetail,
                isPassed: sootOK
            )
        )

        // 6. Termal & Yağ Seyrelmesi Güvenliği
        let coolantOpt = val("ecm_coolant_temp")
        let oilDilOpt = val("ecm_oil_dilution")
        let coolantVal = coolantOpt ?? 0
        let oilDilVal = oilDilOpt ?? 0
        let thermalOK = coolantOpt != nil && coolantVal < 102.0 && oilDilVal < 6.0
        let thermalDetail: String
        if coolantOpt == nil {
            thermalDetail = "Motor sıcaklığı okunuyor..."
        } else if coolantVal >= 102.0 {
            thermalDetail = String(format: "Hararet çok yüksek (%.0f °C) — Motorun soğumasını bekleyin", coolantVal)
        } else if oilDilVal >= 6.0 {
            thermalDetail = String(format: "Yağ seyrelmesi kritik (%%%.2f ≥ %%6.0) — Önce yağ değişimi gerekir", oilDilVal)
        } else {
            let dilText = oilDilOpt.map { String(format: " · Yağ seyrelme %%%.2f", $0) } ?? ""
            thermalDetail = String(format: "Su %.0f °C", coolantVal) + dilText
        }
        list.append(
            DPFPreFlightCheckItem(
                id: "thermal_oil_safe",
                title: "Hararet & Yağ Seyrelme Güvenliği",
                detail: thermalDetail,
                isPassed: thermalOK
            )
        )

        return DPFPreFlightReport(items: list)
    }
}

/// DPF Servis Rejenerasyonu Sihirbazının ekran aşaması
enum DPFServiceWizardStage: Equatable, Sendable {
    case safetyChecklist
    case preFlightCheck
    case starting
    case running
    case stopping
    case completedSuccess(String)
    case completedFailure(String)
    case stoppedByUser(String)

    var isLockedAgainstDismiss: Bool {
        switch self {
        case .starting, .running, .stopping:
            return true
        case .safetyChecklist, .preFlightCheck, .completedSuccess, .completedFailure, .stoppedByUser:
            return false
        }
    }
}
