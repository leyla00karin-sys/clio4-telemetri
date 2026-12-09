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
}

struct TPMSReport {
    let pressuresBar: [Double?] // L1..L4
    let tempsC: [Double?]       // L1..L4
    let frontDeltaBar: Double?
    let rearDeltaBar: Double?
    let lowBatteryFlag: Bool
}

struct OdometerExpertiseReport {
    let clusterKm: Double?
    let clusterExtKm: Double?
    let absKm: Double?
    let emmKm: Double?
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
    let tpms: TPMSReport
    let expertise: OdometerExpertiseReport
}

enum TelemetryAnalyzer {
    static func analyze(readings: [String: SensorReading]) -> VehicleAnalysisReport {
        func val(_ id: String) -> Double? { readings[id]?.value }

        var alerts: [VehicleAlert] = []
        var dpfScore = 100
        var injScore = 100
        var batScore = 100
        var tpmsScore = 100
        var engineScore = 100

        // 1. Türetilmiş Sürüş & Turbo Metrikleri
        let atmo = val("ecm_atmo_press") ?? 1013.0
        let boostAbs = val("ecm_boost_abs")
        let boostTargetAbs = val("ecm_boost_target")
        let relBoost = boostAbs.map { ($0 - atmo) / 1000.0 }
        let relBoostTarget = boostTargetAbs.map { ($0 - atmo) / 1000.0 }
        let boostError = (boostAbs != nil && boostTargetAbs != nil) ? (boostAbs! - boostTargetAbs!) : nil

        if let err = boostError, let pedal = val("ecm_pedal_pos"), pedal > 20, err < -160 {
            engineScore -= 15
            alerts.append(VehicleAlert(
                id: "boost_under",
                severity: .warning,
                title: "Turbo Basıncı Hedefin Altında",
                detail: String(format: "Hedef basınca göre %.0f mbar eksik şarj okunuyor.", abs(err)),
                advice: "Turbo hortum kelepçeleri, intercooler kaçağı veya VNT/wastegate aktüatörünü kontrol edin.",
                category: .engine
            ))
        }

        let speed = val("ecm_speed") ?? 0
        let fuelLh = val("ecm_fuel_rate")
        let instantL100 = (fuelLh != nil && speed > 5.0) ? min(35.0, (fuelLh! * 100.0) / speed) : nil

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

        // 2. DPF & Emisyon Analizi
        let soot = val("ecm_dpf_soot")
        let sootPct = soot.map { min(100.0, max(0.0, ($0 / 35.0) * 100.0)) }
        let dpfTemp = val("ecm_dpf_temp")
        let dpfDiff = val("ecm_dpf_diff_press")
        let regenFlag = (val("ecm_dpf_regen_auth") ?? 0) >= 0.5
        let isRegenActive = regenFlag || ((dpfTemp ?? 0) > 530)
        let isNoxActive = (val("ecm_nox_purge_active") ?? 0) >= 0.5
        let isSoxActive = (val("ecm_sox_purge_active") ?? 0) >= 0.5
        let oilSoot = val("ecm_oil_soot_owe")

        let oilVerdict: String
        if let owe = oilSoot {
            if owe >= 5.5 {
                oilVerdict = "Yağ Değişimi Önerilir"
                dpfScore -= 25
                alerts.append(VehicleAlert(
                    id: "owe_high",
                    severity: .critical,
                    title: "Motor Yağında Yüksek Kurum / Mazot Seyrelmesi",
                    detail: String(format: "OWE yağ kurum oranı %%%.1f (Eşik: %%5.5).", owe),
                    advice: "Yarım kalan DPF rejenerasyonları yağı seyreltmiş olabilir; yağ ve filtre değişimini öne çekin.",
                    category: .dpf
                ))
            } else if owe >= 3.2 {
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
        } else if let s = soot, s >= 24.0 {
            dpfScore -= 20
            alerts.append(VehicleAlert(
                id: "dpf_soot_high",
                severity: .warning,
                title: "DPF Kurum Yükü Yüksek",
                detail: String(format: "Mevcut kurum %.1f g — Araç yakında rejenerasyon başlatacak.", s),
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
            oilSootPercent: oilSoot,
            oilVerdict: oilVerdict,
            intervalsKm: intervals,
            averageIntervalKm: avgInterval
        )

        // 3. Enjektör ZFC Denge Analizi
        let zfcVals = [val("ecm_zfc_1"), val("ecm_zfc_2"), val("ecm_zfc_3"), val("ecm_zfc_4")]
        let validZfc = zfcVals.compactMap { $0 }
        let zfcSpread: Double? = validZfc.count == 4 ? ((validZfc.max() ?? 0) - (validZfc.min() ?? 0)) : nil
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
        let injVerdict: String
        let injSeverity: AlertSeverity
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

        let injReport = InjectorHealthReport(
            values: zfcVals,
            spreadUs: zfcSpread,
            worstCylinder: worstCyl,
            verdict: injVerdict,
            severity: injSeverity
        )

        // 4. Akü & EMM Enerji Analizi
        let soc = val("emm_soc")
        let emmV = val("emm_voltage")
        let amps = val("emm_current")
        let altLoad = val("emm_alt_load")
        let altW = val("emm_alt_power_w")
        let crankV = val("emm_crank_min_v")
        let sleepV = val("emm_sleep_v")

        let crankVerdict: String
        let crankSeverity: AlertSeverity
        if let cv = crankV {
            if cv < 9.5 {
                crankVerdict = "Akü Marş Performansı Zayıf"
                crankSeverity = .critical
                batScore -= 30
                alerts.append(VehicleAlert(
                    id: "battery_crank_low",
                    severity: .critical,
                    title: "Son Marş Voltajı Kritik Seviyede",
                    detail: String(format: "Marş anında voltaj %.2f V seviyesine düştü (İdeal: >10.2 V).", cv),
                    advice: "EFB/AGM akü sağlığını test ettirin; kış öncesi yolda kalma riski bulunuyor.",
                    category: .battery
                ))
            } else if cv < 10.2 {
                crankVerdict = "Akü Yaşlanmaya Başlamış"
                crankSeverity = .warning
                batScore -= 12
            } else {
                crankVerdict = "Güçlü Marş"
                crankSeverity = .info
            }
        } else {
            crankVerdict = "Veri Bekleniyor"
            crankSeverity = .info
        }
        if let s = soc, s < 75 {
            batScore -= 10
        }

        let batteryReport = BatteryHealthReport(
            socPercent: soc,
            voltageV: emmV,
            currentAmps: amps,
            altLoadPercent: altLoad,
            altMechanicalWatts: altW,
            crankMinV: crankV,
            sleepV: sleepV,
            crankVerdict: crankVerdict,
            crankSeverity: crankSeverity
        )

        // 5. TPMS Analizi
        let pVals = [val("bcm_tpms_p1"), val("bcm_tpms_p2"), val("bcm_tpms_p3"), val("bcm_tpms_p4")]
        let tVals = [val("bcm_tpms_t1"), val("bcm_tpms_t2"), val("bcm_tpms_t3"), val("bcm_tpms_t4")]
        let frontDelta = (pVals[0] != nil && pVals[1] != nil) ? abs(pVals[0]! - pVals[1]!) : nil
        let rearDelta = (pVals[2] != nil && pVals[3] != nil) ? abs(pVals[2]! - pVals[3]!) : nil
        let tpmsLowBatt = (val("bcm_tpms_batt_low1") ?? 0) >= 0.5

        let tireNames = ["Ön Sol", "Ön Sağ", "Arka Sol", "Arka Sağ"]
        for (idx, pOpt) in pVals.enumerated() {
            if let p = pOpt, p > 0.2, p < 2.00 {
                tpmsScore -= 20
                alerts.append(VehicleAlert(
                    id: "tpms_low_\(idx)",
                    severity: p < 1.80 ? .critical : .warning,
                    title: "\(tireNames[idx]) Lastik Basıncı Düşük",
                    detail: String(format: "Okunan basınç: %.2f bar (Önerilen: 2.2–2.4 bar).", p),
                    advice: "En yakın istasyonda soğuk lastik basıncını tamamlayın ve kaçak kontrolü yapın.",
                    category: .tpms
                ))
            }
        }
        if tpmsLowBatt {
            tpmsScore -= 10
            alerts.append(VehicleAlert(
                id: "tpms_batt_1",
                severity: .info,
                title: "TPMS Sibop Pili Zayıf (Lastik 1)",
                detail: "BCM modülü Ön Sol TPMS sensör pili için zayıf sinyali raporluyor.",
                advice: "Bir sonraki lastik değişiminde TPMS sensörü değişimi planlanabilir.",
                category: .tpms
            ))
        }

        let tpmsReport = TPMSReport(
            pressuresBar: pVals,
            tempsC: tVals,
            frontDeltaBar: frontDelta,
            rearDeltaBar: rearDelta,
            lowBatteryFlag: tpmsLowBatt
        )

        // 6. Ekspertiz & KM Tutarlılık Analizi
        let cKm = val("cluster_km")
        let extKm = val("cluster_ext_km")
        let absKm = val("abs_km")
        let emmKm = val("emm_km")
        let kmList = [cKm, extKm, absKm, emmKm].compactMap { $0 }.filter { $0 > 0 }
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
                    detail: String(format: "Gösterge, ABS ve EMM kayıtları arasında %.0f km fark tespit edildi.", sp),
                    advice: "Gösterge veya ABS/EMM modüllerinden biri değişmiş ya da müdahale görmüş olabilir.",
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
            absKm: absKm,
            emmKm: emmKm,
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
            SubsystemScore(id: "bat", name: "Akü & Şarj", score: max(0, batScore), statusText: batScore >= 85 ? "Sağlıklı" : "Zayıf"),
            SubsystemScore(id: "tpms", name: "Lastik (TPMS)", score: max(0, tpmsScore), statusText: tpmsScore >= 85 ? "Normal" : "Basınç")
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
            tpms: tpmsReport,
            expertise: expertiseReport
        )
    }
}
