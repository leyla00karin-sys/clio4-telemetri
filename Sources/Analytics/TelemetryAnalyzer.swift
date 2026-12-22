import Foundation

enum AlertSeverity: Int, Comparable {
    case info = 0
    case warning = 1
    case critical = 2

    static func < (lhs: AlertSeverity, rhs: AlertSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct VehicleAlert: Identifiable, Equatable {
    let id: String
    let severity: AlertSeverity
    let title: String
    let detail: String
    let advice: String
    let category: SensorCategory
}

struct SubsystemScore: Identifiable {
    let id: String
    let name: String
    let score: Int
    let statusText: String
}

struct InjectorHealthReport {
    let values: [Double?] // Silindir 1..4 (µs)
    let spreadUs: Double?
    let fbcValues: [Double?] // FBC Silindir 1..4 (mg/hub)
    let fbcSpreadMg: Double?
    let worstCylinder: Int?
    let verdict: String
    let severity: AlertSeverity
}

struct DPFHealthReport {
    let sootGrams: Double?
    let sootPercent: Double?
    let exhaustTempC: Double?
    let diffPressureMbar: Double?
    let isRegenActive: Bool
    let isNoxPurgeActive: Bool
    let isSoxPurgeActive: Bool
    let oilDilutionPercent: Double?
    let oilSootPercent: Double?
    let oilVerdict: String
    let intervalsKm: [Double] // 1..10 (son döngüden eskiye)
    let averageIntervalKm: Double?
}

struct BatteryHealthReport {
    let socPercent: Double?
    let voltageV: Double?
    let currentAmps: Double?
    let altLoadPercent: Double?
    let altMechanicalWatts: Double?
    let crankMinV: Double?
    let sleepV: Double?
    let crankVerdict: String
    let crankSeverity: AlertSeverity
    let sofStatusText: String?
    let sofSeverity: AlertSeverity
    let batterySourceLabel: String
    let fallbackVoltageV: Double?
    let fallbackBatteryTempC: Double?
    let batteryTempC: Double?
    let totalStarts: Int?
}

struct OdometerExpertiseReport {
    let clusterKm: Double?
    let clusterExtKm: Double?
    let ecmKm: Double?
    let absKm: Double?
    let emmKm: Double?
    let epsKm: Double?
    let emmKmSaturated: Bool
    let epsKmSaturated: Bool
    let maxSpreadKm: Double?
    let verdict: String
    let severity: AlertSeverity
    let airbagCrashFlag: Bool?
    let keyCount: Int?
    let key1Presses: Int?
    let key2Presses: Int?
    let injectorChangeKm: Double?
    let dtcClearedHours: Double?
    let dtcClearedKm: Double?
}

struct VehicleAnalysisReport {
    let overallScore: Int
    let subsystemScores: [SubsystemScore]
    let alerts: [VehicleAlert]
    let relativeBoostBar: Double?
    let boostTargetRelativeBar: Double?
    let boostErrorMbar: Double?
    let instantLPer100Km: Double?
    let wheelSpeedSpreadKmh: Double?
    let dpf: DPFHealthReport
    let injectors: InjectorHealthReport
    let battery: BatteryHealthReport
    let expertise: OdometerExpertiseReport
}

enum TelemetryAnalyzer {
    static func analyze(
        readings: [String: SensorReading],
        history: [String: [TimeSeriesPoint]] = [:]
    ) -> VehicleAnalysisReport {
        func val(_ id: String) -> Double? { readings[id]?.value }

        var alerts: [VehicleAlert] = []
        var dpfScore = 100
        var injScore = 100
        var batScore = 100
        var engineScore = 100

        // 1. Türetilmiş Sürüş & Turbo Metrikleri
        let atmo = val("ecm_atmo_press") ?? 1013.0
        let boostAbs = val("ecm_boost_abs")
        let boostTargetAbs = val("ecm_boost_target")
        let relBoost = boostAbs.map { ($0 - atmo) / 1000.0 }
        let relBoostTarget = boostTargetAbs.map { ($0 - atmo) / 1000.0 }
        let boostError = (boostAbs != nil && boostTargetAbs != nil) ? (boostAbs! - boostTargetAbs!) : nil

        // Turbo kaçak (underboost) tespiti: doğal turbo spool-up gecikmesinde yanlış alarm üretmemek için
        // senkron zaman damgası, anlamlı yük/devir (pedal > %30, hedef >= 1450 mbar, devir >= 1600 RPM)
        // ve canlı geçmişte en az 2.5 sn kesintisiz -220 mbar açık şartı aranır.
        if let err = boostError,
           let boostReading = readings["ecm_boost_abs"],
           let targetReading = readings["ecm_boost_target"],
           let pedalReading = readings["ecm_pedal_pos"],
           let boostTarget = boostTargetAbs,
           pedalReading.value > 30,
           boostTarget >= 1450,
           err < -220,
           (val("ecm_rpm").map { $0 >= 1600 } ?? true) {
            let timestamps = [boostReading.timestamp, targetReading.timestamp, pedalReading.timestamp]
            let skewSeconds = (timestamps.max()?.timeIntervalSince(timestamps.min() ?? boostReading.timestamp)) ?? 0
            let isSustained = hasSustainedUnderboost(
                now: boostReading.timestamp,
                history: history,
                minDurationSeconds: 2.5,
                deficitThresholdMbar: -220
            )
            if skewSeconds <= 1.2 && isSustained {
                engineScore -= 15
                alerts.append(VehicleAlert(
                    id: "boost_under",
                    severity: .warning,
                    title: "Turbo Basıncı Hedefin Altında",
                    detail: String(format: "Hedef basınca göre sürekli %.0f mbar eksik şarj okunuyor.", abs(err)),
                    advice: "Turbo hortum kelepçeleri, intercooler kaçağı veya VNT/wastegate aktüatörünü kontrol edin.",
                    category: .engine
                ))
            }
        }

        let speed = val("ecm_speed") ?? 0
        let derivedFuelLh: Double? = {
            if let mgStrk = val("ecm_fuel_qty"), let rpm = val("ecm_rpm") {
                return (mgStrk * rpm * 120.0) / 835_000.0
            }
            return nil
        }()
        let fuelLh = val("ecm_fuel_rate") ?? derivedFuelLh
        let instantL100 = (fuelLh != nil && speed > 3.0) ? min(35.0, (fuelLh! * 100.0) / speed) : nil

        let wheels = [val("abs_wheel_fl"), val("abs_wheel_fr"), val("abs_wheel_rl"), val("abs_wheel_rr")].compactMap { $0 }
        let wheelSpread = wheels.count == 4 ? ((wheels.max() ?? 0) - (wheels.min() ?? 0)) : nil
        if let spread = wheelSpread, speed > 20, spread > 6.5 {
            engineScore -= 10
            alerts.append(VehicleAlert(
                id: "wheel_slip",
                severity: .info,
                title: "Tekerlek Hız Farkı Algılandı",
                detail: String(format: "Tekerlekler arası maksimum hız farkı %.1f km/h.", spread),
                advice: "Patinaj, düşük lastik çapı/basıncı veya ABS hız sensörü kirlenmesi olabilir.",
                category: .chassis
            ))
        }

        if let coolant = val("ecm_coolant_temp"), coolant > 103 {
            engineScore -= 25
            alerts.append(VehicleAlert(
                id: "coolant_high",
                severity: .critical,
                title: "Yüksek Hararet Uyarısı",
                detail: String(format: "Soğutma suyu %.1f °C seviyesine ulaştı.", coolant),
                advice: "Motor yükünü azaltın, radyatör fanının ve soğutma suyu seviyesinin çalıştığını kontrol edin.",
                category: .engine
            ))
        }

        if let turbTemp = val("ecm_turbine_temp"), turbTemp > 820 {
            engineScore -= 15
            alerts.append(VehicleAlert(
                id: "turbine_temp_high",
                severity: .warning,
                title: "Yüksek Türbin Egzoz Sıcaklığı",
                detail: String(format: "Turbo giriş sıcaklığı %.0f °C seviyesine ulaştı.", turbTemp),
                advice: "Yüksek yükü azaltın ve motoru hemen stop etmeden rölantide soğumasını bekleyin.",
                category: .engine
            ))
        }

        if let oilTemp = val("ecm_oil_temp"), oilTemp > 125 {
            let isCrit = oilTemp > 132
            engineScore -= isCrit ? 25 : 15
            alerts.append(VehicleAlert(
                id: "oil_temp_high",
                severity: isCrit ? .critical : .warning,
                title: "Yüksek Motor Yağı Sıcaklığı",
                detail: String(format: "Motor yağı %.1f °C seviyesine ulaştı.", oilTemp),
                advice: "Yüksek devir ve yükü düşürün; yağ soğutucusu ve RN0720/RN17 yağ viskozitesini kontrol edin.",
                category: .engine
            ))
        }

        if let waterInFuel = val("ecm_water_in_diesel"), waterInFuel >= 0.5 {
            engineScore -= 25
            alerts.append(VehicleAlert(
                id: "water_in_diesel",
                severity: .critical,
                title: "Mazot Filtresinde Su Algılandı",
                detail: "EDC17C84 yakıt filtresi su sensörü aktif uyarı veriyor.",
                advice: "Yüksek basınç pompası ve enjektör hasarını önlemek için mazot filtresindeki suyu tahliye edin veya filtreyi değiştirin.",
                category: .engine
            ))
        }

        if let brakeFluidLow = val("cluster_brake_fluid_min"), brakeFluidLow >= 0.5 {
            engineScore -= 25
            alerts.append(VehicleAlert(
                id: "brake_fluid_low",
                severity: .critical,
                title: "Fren Hidroliği Seviyesi Düşük",
                detail: "Gösterge paneli minimum fren hidroliği uyarısı aktif.",
                advice: "Fren hidroliği haznesini, balata aşınmasını ve olası hat kaçaklarını derhal kontrol edin.",
                category: .chassis
            ))
        }

        // 2. DPF & Emisyon Analizi (EDC17C84 gerçek aktif durum DID'leri: 222056 & 22254F)
        // K9K 628 tipik rejenerasyon eşiği ~18-20 g; %100 doluluk ölçeği 23.0 g olarak kalibre edilmiştir.
        let soot = val("ecm_dpf_soot")
        let sootPct = soot.map { min(100.0, max(0.0, ($0 / 23.0) * 100.0)) }
        let dpfTemp = val("ecm_dpf_temp")
        let dpfDiff = val("ecm_dpf_diff_press")
        let combMode = val("ecm_comb_mode").map { Int($0.rounded()) }
        let dpfState = val("ecm_dpf_state").map { Int($0.rounded()) }
        let combRegen = (combMode == 2 || combMode == 3)
        let stateRegen = (dpfState == 32 || dpfState == 56)
        // Soğuk motorda yanlış pozitif rejen uyarısını önlemek için egzoz sıcaklığı fiziksel olarak > 350 °C olmalı
        let isRegenActive = ((combRegen || stateRegen) && (dpfTemp == nil || (dpfTemp ?? 0) > 350)) || ((dpfTemp ?? 0) > 530)
        let isNoxActive = (combMode == 5)
        let isSoxActive = (combMode == 6)
        let oilDilution = val("ecm_oil_dilution")
        let oilSoot = oilDilution ?? val("ecm_oil_soot_owe")

        let oilVerdict: String
        if let owe = oilSoot {
            if owe >= 6.0 {
                oilVerdict = "Yağ Değişimi Önerilir"
                dpfScore -= 25
                alerts.append(VehicleAlert(
                    id: "owe_high",
                    severity: .critical,
                    title: "Motor Yağında Yüksek Mazot Seyrelmesi",
                    detail: String(format: "Yağ seyrelme oranı %%%.2f (Eşik: %%6.0).", owe),
                    advice: "Yarım kalan DPF rejenerasyonları yağı seyreltmiş olabilir; yağ ve filtre değişimini öne çekin.",
                    category: .dpf
                ))
            } else if owe >= 3.5 {
                oilVerdict = "Yakından İzle"
                dpfScore -= 10
            } else {
                oilVerdict = "Temiz / Sağlıklı"
            }
        } else {
            oilVerdict = "Veri Bekleniyor"
        }

        if isRegenActive {
            alerts.append(VehicleAlert(
                id: "dpf_regen_live",
                severity: .warning,
                title: "Aktif DPF Rejenerasyonu Devrede",
                detail: String(format: "Egzoz: %.0f °C · Kalan Kurum: %.1f g", dpfTemp ?? 0, soot ?? 0),
                advice: "Rejen tamamlanana kadar motoru stop etmeyin; mümkünse 2000+ devirde sabit sürüş yapın.",
                category: .dpf
            ))
        } else if let s = soot, s >= 17.5 {
            dpfScore -= 20
            alerts.append(VehicleAlert(
                id: "dpf_soot_high",
                severity: .warning,
                title: "DPF Kurum Yükü Yüksek",
                detail: String(format: "Mevcut kurum %.1f g (%%%.0f) — Araç yakında rejenerasyon başlatacak.", s, sootPct ?? 0),
                advice: "Yakında 15–20 dakikalık kesintisiz şehir dışı/çevre yolu sürüşü planlayın.",
                category: .dpf
            ))
        }

        let intervalIDs = [
            "ecm_dpf_int_1", "ecm_dpf_int_2", "ecm_dpf_int_3", "ecm_dpf_int_4", "ecm_dpf_int_5",
            "ecm_dpf_int_6", "ecm_dpf_int_7", "ecm_dpf_int_8", "ecm_dpf_int_9", "ecm_dpf_int_10"
        ]
        let intervals = intervalIDs.compactMap { val($0) }.filter { $0 > 0 && $0 < 2000 }
        let avgInterval = intervals.isEmpty ? nil : (intervals.reduce(0, +) / Double(intervals.count))

        let dpfReport = DPFHealthReport(
            sootGrams: soot,
            sootPercent: sootPct,
            exhaustTempC: dpfTemp,
            diffPressureMbar: dpfDiff,
            isRegenActive: isRegenActive,
            isNoxPurgeActive: isNoxActive,
            isSoxPurgeActive: isSoxActive,
            oilDilutionPercent: oilDilution,
            oilSootPercent: oilSoot,
            oilVerdict: oilVerdict,
            intervalsKm: intervals,
            averageIntervalKm: avgInterval
        )

        // 3. Enjektör ZFC & FBC Denge Analizi
        let zfcVals = [val("ecm_zfc_1"), val("ecm_zfc_2"), val("ecm_zfc_3"), val("ecm_zfc_4")]
        let validZfc = zfcVals.compactMap { $0 }
        let zfcSpread: Double? = validZfc.count == 4 ? ((validZfc.max() ?? 0) - (validZfc.min() ?? 0)) : nil
        let fbcVals = [val("ecm_inj_bal_1"), val("ecm_inj_bal_2"), val("ecm_inj_bal_3"), val("ecm_inj_bal_4")]
        let validFbc = fbcVals.compactMap { $0 }
        let fbcSpread: Double? = validFbc.count == 4 ? ((validFbc.max() ?? 0) - (validFbc.min() ?? 0)) : nil
        var worstCyl: Int?
        if validZfc.count == 4 {
            var maxAbs = -1.0
            for (i, vOpt) in zfcVals.enumerated() {
                if let v = vOpt, abs(v) > maxAbs {
                    maxAbs = abs(v)
                    worstCyl = i + 1
                }
            }
        }
        var injVerdict: String
        var injSeverity: AlertSeverity
        if let maxVal = validZfc.map({ abs($0) }).max() {
            if maxVal > 50 {
                injVerdict = "Yüksek Sapma — Enjektör Kontrolü"
                injSeverity = .critical
                injScore -= 30
                alerts.append(VehicleAlert(
                    id: "zfc_high",
                    severity: .critical,
                    title: "Enjektör ZFC Düzeltme Sınırı Aşıldı",
                    detail: String(format: "%d. silindirde %.1f µs düzeltme (Yayılım: %.1f µs).", worstCyl ?? 1, zfcVals[(worstCyl ?? 1) - 1] ?? 0, zfcSpread ?? 0),
                    advice: "Enjektör geri dönüş testi ve kodlama/memeler için dizel servis kontrolü önerilir.",
                    category: .engine
                ))
            } else if maxVal > 28 {
                injVerdict = "Orta Sapma — İzlenmeli"
                injSeverity = .warning
                injScore -= 12
            } else {
                injVerdict = "Dengeli / Sağlıklı"
                injSeverity = .info
            }
        } else {
            injVerdict = "Veri Bekleniyor"
            injSeverity = .info
        }

        if let maxFbc = validFbc.map({ abs($0) }).max(), maxFbc > 2.5 {
            injScore -= 15
            if injSeverity == .info {
                injVerdict = "FBC Sapması — Rölanti Dengesi İzlenmeli"
                injSeverity = .warning
            }
            alerts.append(VehicleAlert(
                id: "fbc_high",
                severity: .warning,
                title: "Enjektör FBC Rölanti Denge Sapması",
                detail: String(format: "Maksimum FBC düzeltmesi %.2f mg/hub (Yayılım: %.2f mg/hub).", maxFbc, fbcSpread ?? maxFbc),
                advice: "Rölanti silindir dengelemesinde fark yükselmiş; enjektör temizliği/geri dönüş kontrolü önerilir.",
                category: .engine
            ))
        }

        let injReport = InjectorHealthReport(
            values: zfcVals,
            spreadUs: zfcSpread,
            fbcValues: fbcVals,
            fbcSpreadMg: fbcSpread,
            worstCylinder: worstCyl,
            verdict: injVerdict,
            severity: injSeverity
        )

        // 4. Akü & Şarj Enerji Analizi (Fallback sırası: EMM 74D -> ECM 7E0 / BCM 745 T4_VS -> Cluster 743)
        let emmSoc = val("emm_soc")
        let emmV = val("emm_voltage")
        let emmAmps = val("emm_current")
        let emmAltLoad = val("emm_alt_load")
        let emmAltW = val("emm_alt_power_w")
        let crankV = val("emm_crank_min_v") ?? val("bcm_crank_min_v")
        let emmSleepV = val("emm_sleep_v")

        let ecmV = val("ecm_batt_voltage")
        let ecmSoc = val("ecm_batt_soc")
        let ecmAmps = val("ecm_batt_current")
        let ecmAltLoad = val("ecm_alt_load")
        let ecmAltW = val("ecm_alt_power_w")

        let bcmV = val("bcm_voltage")
        let bcmSoc = val("bcm_soc")
        let bcmAmps = val("bcm_batt_current")
        let bcmAltLoad = val("bcm_alt_load")
        let bcmSleepV = val("bcm_sleep_v")
        let clusterV = val("cluster_voltage")

        let hasEMM = emmV != nil || emmSoc != nil || emmAmps != nil
        let hasECM = ecmV != nil || ecmSoc != nil || ecmAmps != nil || ecmAltLoad != nil
        let hasRichBCM = bcmSoc != nil || bcmAmps != nil || bcmAltLoad != nil || bcmSleepV != nil

        let soc = emmSoc ?? ecmSoc ?? bcmSoc
        let amps = emmAmps ?? ecmAmps ?? bcmAmps
        let altLoad = emmAltLoad ?? ecmAltLoad ?? bcmAltLoad
        let altW = emmAltW ?? ecmAltW
        let sleepV = emmSleepV ?? bcmSleepV
        let primaryV = emmV ?? ecmV ?? (hasRichBCM ? bcmV : nil)
        let fallbackVoltageV = ecmV ?? bcmV ?? clusterV
        let fallbackBatteryTempC = val("emm_battery_temp") ?? val("bcm_battery_temp") ?? val("ecm_battery_temp_est")

        let batterySourceLabel: String
        if hasEMM {
            batterySourceLabel = "EMM (74D)"
        } else if hasECM && (hasRichBCM || bcmV != nil) {
            batterySourceLabel = "ECM (7E0) + BCM (745)"
        } else if hasECM {
            batterySourceLabel = "ECM (7E0)"
        } else if hasRichBCM {
            batterySourceLabel = "BCM (745)"
        } else if bcmV != nil {
            batterySourceLabel = "BCM (745) Yedek"
        } else if clusterV != nil {
            batterySourceLabel = "Gösterge (743) Yedek"
        } else if val("ecm_battery_temp_est") != nil {
            batterySourceLabel = "ECM (7E0) Yedek"
        } else {
            batterySourceLabel = "ECM (7E0) + BCM (745) — Yanıt Bekleniyor"
        }

        let effectiveVoltage = primaryV ?? fallbackVoltageV
        let crankVerdict: String
        let crankSeverity: AlertSeverity
        if let cv = crankV {
            if cv < 7.6 {
                crankVerdict = "Akü Marş Performansı Zayıf"
                crankSeverity = .critical
                batScore -= 30
                alerts.append(VehicleAlert(
                    id: "battery_crank_low",
                    severity: .critical,
                    title: "Son Marş Voltajı Kritik Seviyede",
                    detail: String(format: "Marş anlık IBS dip voltajı %.2f V seviyesine düştü (Sağlıklı IBS eşiği: >8.3 V).", cv),
                    advice: "EFB/AGM akü sağlığını test ettirin; kış öncesi yolda kalma riski bulunuyor.",
                    category: .battery
                ))
            } else if cv < 8.3 {
                crankVerdict = "Marş Düşüşü — İzle"
                crankSeverity = .warning
                batScore -= 12
            } else {
                crankVerdict = "Güçlü Marş"
                crankSeverity = .info
            }
        } else if let fv = effectiveVoltage {
            if fv < 11.8 {
                crankVerdict = "Düşük Akü Voltajı"
                crankSeverity = .warning
                batScore -= 15
            } else if fv >= 13.4 {
                crankVerdict = hasECM || hasRichBCM ? "Şarj Aktif" : "Şarj Aktif (Yedek Kaynak)"
                crankSeverity = .info
            } else {
                crankVerdict = hasECM || hasRichBCM ? "Normal Voltaj" : "Normal Voltaj (Yedek Kaynak)"
                crankSeverity = .info
            }
        } else {
            crankVerdict = "Veri Bekleniyor"
            crankSeverity = .info
        }

        let sofStatusText: String?
        let sofSeverity: AlertSeverity
        switch val("bcm_sof_status").map({ Int($0.rounded()) }) {
        case 0:
            sofStatusText = "SOF: Zayıf (NOK)"
            sofSeverity = .warning
            batScore -= 15
        case 1:
            sofStatusText = "SOF: Sağlıklı (OK)"
            sofSeverity = .info
        case 2:
            sofStatusText = "SOF: Kritik (NOK)"
            sofSeverity = .critical
            batScore -= 25
            alerts.append(VehicleAlert(
                id: "battery_sof_nok",
                severity: .warning,
                title: "BCM Akü Marş Sağlığı (SOF) Zayıf",
                detail: "BCM modülü akü marş yeterliliğini NOK (onaylı) olarak raporluyor.",
                advice: "Akü yük testi yaptırın ve şarj voltajını izleyin.",
                category: .battery
            ))
        default:
            sofStatusText = nil
            sofSeverity = .info
        }

        if let s = soc, s < 75 {
            batScore -= 10
        }

        let totalStarts = (val("emm_total_starts") ?? val("ecm_total_starts")).map { Int($0.rounded()) }

        let batteryReport = BatteryHealthReport(
            socPercent: soc,
            voltageV: primaryV,
            currentAmps: amps,
            altLoadPercent: altLoad,
            altMechanicalWatts: altW,
            crankMinV: crankV,
            sleepV: sleepV,
            crankVerdict: crankVerdict,
            crankSeverity: crankSeverity,
            sofStatusText: sofStatusText,
            sofSeverity: sofSeverity,
            batterySourceLabel: batterySourceLabel,
            fallbackVoltageV: fallbackVoltageV,
            fallbackBatteryTempC: fallbackBatteryTempC,
            batteryTempC: fallbackBatteryTempC,
            totalStarts: totalStarts
        )

        // 5. Ekspertiz & KM Tutarlılık Analizi (24-bit x 0.01 km = 167.772,15 km donanım tavanı korumalı)
        let cKm = val("cluster_km")
        let extKm = val("cluster_ext_km")
        let ecmKm = val("ecm_mileage")
        let absKm = val("abs_km")
        let emmKm = val("emm_km")
        let epsKm = val("eps_km")

        let wideRangeKms = [cKm, extKm, ecmKm, absKm].compactMap { $0 }.filter { $0 > 0 }
        let referenceMaxKm = wideRangeKms.max() ?? 0
        let emmSaturated = emmKm.map { is24BitCentiKmSaturatedOrWrapped($0, referenceKm: referenceMaxKm) } ?? false
        let epsSaturated = epsKm.map { is24BitCentiKmSaturatedOrWrapped($0, referenceKm: referenceMaxKm) } ?? false

        var kmList = wideRangeKms
        if let emm = emmKm, emm > 0, !emmSaturated {
            kmList.append(emm)
        }
        if let eps = epsKm, eps > 0, !epsSaturated {
            kmList.append(eps)
        }

        let kmSpread: Double? = kmList.count >= 2 ? ((kmList.max() ?? 0) - (kmList.min() ?? 0)) : nil
        let kmVerdict: String
        let kmSeverity: AlertSeverity
        if let sp = kmSpread {
            if sp > 1500 {
                kmVerdict = String(format: "Beyinler Arası %.0f km Fark Var!", sp)
                kmSeverity = .critical
                alerts.append(VehicleAlert(
                    id: "km_mismatch",
                    severity: .critical,
                    title: "Kilometre Beyin Kayıtları Tutarsız",
                    detail: String(format: "Gösterge, Motor ve ABS/Şasi kayıtları arasında %.0f km fark tespit edildi.", sp),
                    advice: "Gösterge veya şasi modüllerinden biri değişmiş ya da müdahale görmüş olabilir.",
                    category: .expertise
                ))
            } else if sp > 150 {
                kmVerdict = String(format: "Küçük Senkron Farkı (%.0f km)", sp)
                kmSeverity = .info
            } else {
                kmVerdict = "Tüm Beyinler Tutarlı"
                kmSeverity = .info
            }
        } else {
            kmVerdict = "Ekspertiz Taraması Bekleniyor"
            kmSeverity = .info
        }

        let crashFlag = val("airbag_crash_flag").map { $0 >= 0.5 }
        if crashFlag == true {
            alerts.append(VehicleAlert(
                id: "airbag_crash",
                severity: .critical,
                title: "Airbag Beyninde Kaza Kaydı Bayrağı Aktif",
                detail: "ACU (752) modülünde çarpışma/kaza kaydı biti tespit edildi.",
                advice: "Araç geçmişi ve hava yastığı/emniyet kemeri gergileri uzman kontrolü gerektirir.",
                category: .expertise
            ))
        }

        let expertiseReport = OdometerExpertiseReport(
            clusterKm: cKm,
            clusterExtKm: extKm,
            ecmKm: ecmKm,
            absKm: absKm,
            emmKm: emmKm,
            epsKm: epsKm,
            emmKmSaturated: emmSaturated,
            epsKmSaturated: epsSaturated,
            maxSpreadKm: kmSpread,
            verdict: kmVerdict,
            severity: kmSeverity,
            airbagCrashFlag: crashFlag,
            keyCount: val("hfm_key_count").map { Int($0.rounded()) },
            key1Presses: val("bcm_key1_presses").map { Int($0.rounded()) },
            key2Presses: val("bcm_key2_presses").map { Int($0.rounded()) },
            injectorChangeKm: val("ecm_inj_change_km"),
            dtcClearedHours: val("ecm_dtc_hours"),
            dtcClearedKm: val("ecm_dtc_dist")
        )

        let scores = [
            SubsystemScore(id: "engine", name: "Motor & Turbo", score: max(0, engineScore), statusText: engineScore >= 85 ? "İyi" : "Dikkat"),
            SubsystemScore(id: "dpf", name: "DPF & Yağ", score: max(0, dpfScore), statusText: isRegenActive ? "Rejen Aktif" : (dpfScore >= 80 ? "Temiz" : "Bakım")),
            SubsystemScore(id: "inj", name: "Enjektör (ZFC)", score: max(0, injScore), statusText: injScore >= 85 ? "Dengeli" : "Sapma"),
            SubsystemScore(id: "bat", name: "Akü & Şarj", score: max(0, batScore), statusText: batScore >= 85 ? "Sağlıklı" : "Zayıf")
        ]

        let overall = max(0, min(100, Int((Double(scores.map(\.score).reduce(0, +)) / Double(scores.count)).rounded())))
        let sortedAlerts = alerts.sorted { $0.severity > $1.severity }

        return VehicleAnalysisReport(
            overallScore: overall,
            subsystemScores: scores,
            alerts: sortedAlerts,
            relativeBoostBar: relBoost,
            boostTargetRelativeBar: relBoostTarget,
            boostErrorMbar: boostError,
            instantLPer100Km: instantL100,
            wheelSpeedSpreadKmh: wheelSpread,
            dpf: dpfReport,
            injectors: injReport,
            battery: batteryReport,
            expertise: expertiseReport
        )
    }

    /// Canlı geçmişte son `minDurationSeconds` boyunca sürekli turbo basınç açığı olup olmadığını doğrular.
    /// `history` boşsa (tek anlık snapshot analizi) mevcut anlık koşulu geçerli kabul eder.
    private static func hasSustainedUnderboost(
        now: Date,
        history: [String: [TimeSeriesPoint]],
        minDurationSeconds: TimeInterval,
        deficitThresholdMbar: Double
    ) -> Bool {
        guard let boostHist = history["ecm_boost_abs"],
              let targetHist = history["ecm_boost_target"],
              !boostHist.isEmpty,
              !targetHist.isEmpty else {
            return history.isEmpty
        }

        let cutoff = now.addingTimeInterval(-minDurationSeconds)
        let recentBoost = boostHist.filter { $0.timestamp >= cutoff && $0.timestamp <= now.addingTimeInterval(0.5) }
        guard recentBoost.count >= 2,
              let oldest = recentBoost.first,
              let newest = recentBoost.last,
              newest.timestamp.timeIntervalSince(oldest.timestamp) >= (minDurationSeconds - 0.5) else {
            return false
        }

        for point in recentBoost {
            guard let nearestTarget = targetHist.min(by: {
                abs($0.timestamp.timeIntervalSince(point.timestamp)) < abs($1.timestamp.timeIntervalSince(point.timestamp))
            }),
            abs(nearestTarget.timestamp.timeIntervalSince(point.timestamp)) <= 1.2,
            nearestTarget.value >= 1450,
            (point.value - nearestTarget.value) <= deficitThresholdMbar else {
                return false
            }
        }
        return true
    }

    /// 24-bit x 0.01 km (`0xFFFFFF * 0.01 = 167.772,15 km`) donanım sayacı doyma veya modulo taşma kontrolü (EMM / EPS)
    private static func is24BitCentiKmSaturatedOrWrapped(_ valueKm: Double, referenceKm: Double) -> Bool {
        let ceiling = 167_772.16
        guard referenceKm > 167_700.0 else { return false }
        if abs(valueKm - 167_772.15) <= 50.0 {
            return true
        }
        let wrapped = referenceKm.truncatingRemainder(dividingBy: ceiling)
        if abs(valueKm - wrapped) <= 1_500.0 {
            return true
        }
        return false
    }
}
