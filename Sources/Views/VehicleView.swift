import SwiftUI

struct VehicleView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(VehicleSection.allCases) { sec in
                        let selected = store.vehicleSection == sec
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                store.vehicleSection = sec
                            }
                        } label: {
                            Text(sec.rawValue)
                                .font(.caption.weight(.bold))
                                .foregroundColor(selected ? .black : RSTheme.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule()
                                        .fill(selected ? RSTheme.rsYellow : RSTheme.bgCard)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(selected ? Color.clear : RSTheme.borderSubtle, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(RSTheme.bgPrimary)

            ScrollView {
                VStack(spacing: 12) {
                    switch store.vehicleSection {
                    case .park:
                        parkRadarSection
                    case .climateWinter:
                        climateWinterSection
                    case .expertise:
                        expertiseSection
                    case .dtc:
                        dtcSection
                    case .identity:
                        ECUIdentityView(store: store)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(RSTheme.bgPrimary)
    }

    // MARK: - 1. Park Radarı

    private var parkRadarSection: some View {
        let parkSD = store.readings["park_sd"]?.value
        let parkSI = store.readings["park_si"]?.value
        let parkSgI = store.readings["park_sgi"]?.value
        let parkSgD = store.readings["park_sgd"]?.value
        let closest = store.readings["park_closest"]?.value
        let gearVal = store.readings["ecm_gear"]?.value
        let emmRevVal = store.readings["emm_reverse_sw"]?.value
        let revKnown = gearVal != nil || emmRevVal != nil
        let revActive = (gearVal.map { Int($0.rounded()) < 0 } ?? false) || ((emmRevVal ?? 0) >= 0.5)
        let hbVal = store.readings["cluster_handbrake"]?.value
        let hbCode = hbVal.map { Int($0.rounded()) }
        let hbKnown = (hbCode == 0 || hbCode == 1)
        let hbActive = (hbCode == 1)

        let closestValid = closest != nil && (closest ?? 255) < 250
        let closestColor: Color = {
            guard let c = closest, c < 250 else { return RSTheme.textMuted }
            if c < 45 { return RSTheme.dangerRed }
            if c < 95 { return RSTheme.warnOrange }
            return RSTheme.okGreen
        }()

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "ARKA PARK SENSÖR RADARI (74E)",
                    icon: "sensor.tag.radiowaves.forward",
                    accent: revActive ? RSTheme.warnOrange : RSTheme.accentBlue,
                    trailingText: revActive ? "GERİ VİTES" : (closestValid ? String(format: "En Yakın: %.0f cm", closest ?? 0) : nil)
                )

                HStack(spacing: 8) {
                    parkBar(label: "Sol Dış", cm: parkSD)
                    parkBar(label: "Sol İç", cm: parkSI)
                    parkBar(label: "Sağ İç", cm: parkSgI)
                    parkBar(label: "Sağ Dış", cm: parkSgD)
                }
            }

            RSCard {
                SectionHeaderRow(title: "MANEVRA & PARK DURUMU", icon: "parkingsign.circle.fill")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "EN YAKIN",
                        valueText: closestValid ? String(format: "%.0f", closest ?? 0) : "—",
                        unit: closestValid ? "cm" : "",
                        accent: closestColor
                    )
                    MetricTile(
                        title: "GERİ VİTES",
                        valueText: revKnown ? (revActive ? "AKTİF" : "KAPALI") : "—",
                        unit: "",
                        accent: revActive ? RSTheme.warnOrange : RSTheme.textSecondary
                    )
                    MetricTile(
                        title: "EL FRENİ",
                        valueText: hbKnown ? (hbActive ? "ÇEKİLİ" : "İNİK") : "—",
                        unit: "",
                        accent: hbActive ? RSTheme.rsYellow : RSTheme.okGreen
                    )
                }
            }
        }
    }

    private func parkBar(label: String, cm: Double?) -> some View {
        let val = cm ?? 255
        let color: Color = val < 45 ? RSTheme.dangerRed : (val < 95 ? RSTheme.warnOrange : RSTheme.okGreen)
        let fillFrac = val >= 250 ? 0.08 : max(0.15, 1.0 - min(1.0, val / 180.0))

        return VStack(spacing: 6) {
            Text(cm != nil && val < 250 ? "\(Int(val))" : "—")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundColor(val < 250 ? color : RSTheme.textMuted)
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 6).fill(RSTheme.bgElevated)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(val < 250 ? color : RSTheme.textMuted.opacity(0.3))
                        .frame(height: geo.size.height * fillFrac)
                }
            }
            .frame(height: 68)
            Text(label)
                .font(.caption2)
                .foregroundColor(RSTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 2. Klima & Kışlık Termal Sistem

    private var climateWinterSection: some View {
        func v(_ id: String) -> Double? { store.readings[id]?.value }

        return Group {
            RSCard {
                SectionHeaderRow(title: "MANUEL KLİMA (CAMAN 744 & ECM)", icon: "snowflake", accent: RSTheme.accentBlue)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "EVAPORATÖR",
                        valueText: v("caman_evap_temp").map { String(format: "%.1f", $0) } ?? "—",
                        unit: "°C",
                        accent: RSTheme.accentBlue
                    )
                    MetricTile(
                        title: "KOMPRESÖR",
                        valueText: v("caman_comp_watts").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "W",
                        accent: (v("caman_comp_watts") ?? 0) > 100 ? RSTheme.rsYellow : .white,
                        subtitle: v("ecm_ac_request").map { Int($0.rounded()) >= 1 ? "AC Talebi: Açık" : "AC Talebi: Kapalı" }
                    )
                    MetricTile(
                        title: "KLİMA GAZ BASINCI",
                        valueText: v("ecm_ac_pressure").map { String(format: "%.1f", $0) } ?? "—",
                        unit: "bar",
                        accent: RSTheme.accentBlue
                    )
                    MetricTile(
                        title: "SU / DIŞ HAVA",
                        valueText: v("ecm_coolant_temp").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "°C",
                        subtitle: v("cluster_ambient_temp").map { String(format: "Dış ortam %.0f °C", $0) }
                    )
                }
            }

            RSCard {
                SectionHeaderRow(title: "KIŞLIK ISITMA & SOĞUTMA FANLARI", icon: "thermometer.snowflake")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "PTC ISITICI",
                        valueText: v("ecm_ptc_watts").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "W",
                        subtitle: v("ecm_ptc_stage").map { "Kademe: \(Int($0.rounded())) / 3" }
                    )
                    MetricTile(
                        title: "KIZDIRMA BUJİSİ",
                        valueText: v("ecm_glow_pwm").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "%",
                        accent: (v("ecm_glow_pwm") ?? 0) > 1 ? RSTheme.warnOrange : .white
                    )
                    MetricTile(
                        title: "RADYATÖR FANI",
                        valueText: v("ecm_fan_pwm").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "%",
                        subtitle: "K1: \(Int(v("ecm_fan_stage1") ?? 0)) · K2: \(Int(v("ecm_fan_stage2") ?? 0))"
                    )
                    MetricTile(
                        title: "EGR SU POMPASI",
                        valueText: v("ecm_egr_pump_pwm").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "%"
                    )
                }
            }
        }
    }

    // MARK: - 3. Ekspertiz & KM Doğrulama

    private var expertiseSection: some View {
        let exp = store.analysis.expertise
        let waterVal = store.readings["ecm_water_in_diesel"]?.value
        let brakeFluidVal = store.readings["cluster_brake_fluid_min"]?.value

        return Group {
            RSCard {
                SectionHeaderRow(title: "EKSPERTİZ TARAMASI (6 BEYİN KM)", icon: "checkmark.shield.fill")

                Button {
                    store.runExpertiseScan()
                } label: {
                    HStack {
                        if store.isScanningExpertise {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: "magnifyingglass.circle.fill")
                        }
                        Text(store.isScanningExpertise ? "Tüm Beyinler Okunuyor..." : "Ekspertiz Taramasını Başlat")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(store.connectionState.isConnected ? RSTheme.rsYellow : RSTheme.bgElevated)
                    .foregroundColor(store.connectionState.isConnected ? .black : RSTheme.textMuted)
                    .cornerRadius(12)
                }
                .disabled(!store.connectionState.isConnected || store.isScanningExpertise || store.isScanningDTCs || store.isScanningECUIdentities)

                HStack {
                    StatusPill(text: exp.verdict, color: RSTheme.color(for: exp.severity))
                    Spacer()
                    if let dt = store.lastExpertiseScanDate {
                        Text(dt, style: .time)
                            .font(.caption2)
                            .foregroundColor(RSTheme.textMuted)
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(title: "GÖSTERGE (743)", valueText: exp.clusterKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                    MetricTile(title: "MOTOR BEYNİ (7E0)", valueText: exp.ecmKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                    MetricTile(title: "GÖSTERGE DIŞ (743)", valueText: exp.clusterExtKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                    MetricTile(title: "ABS BEYNİ (740)", valueText: exp.absKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                    MetricTile(
                        title: "EMM BEYNİ (74D)",
                        valueText: exp.emmKm.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "km",
                        subtitle: exp.emmKmSaturated ? "24-bit sayaç tavanı" : nil
                    )
                    MetricTile(
                        title: "EPS BEYNİ (742)",
                        valueText: exp.epsKm.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "km",
                        subtitle: exp.epsKmSaturated ? "24-bit sayaç tavanı" : nil
                    )
                }
            }

            RSCard {
                SectionHeaderRow(title: "GÜVENLİK, ANAHTAR & BAKIM İZLERİ", icon: "key.fill")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "AİRBAG KAZA",
                        valueText: exp.airbagCrashFlag.map { $0 ? "KAYIT VAR" : "TEMİZ (0)" } ?? "—",
                        unit: "",
                        accent: exp.airbagCrashFlag == true ? RSTheme.dangerRed : RSTheme.okGreen
                    )
                    MetricTile(
                        title: "TANIMLI KART",
                        valueText: exp.keyCount.map { "\($0)" } ?? "—",
                        unit: "adet"
                    )
                    MetricTile(
                        title: "1. KUMANDA",
                        valueText: exp.key1Presses.map { "\($0)" } ?? "—",
                        unit: ""
                    )
                    MetricTile(
                        title: "2. KUMANDA",
                        valueText: exp.key2Presses.map { "\($0)" } ?? "—",
                        unit: ""
                    )
                    MetricTile(
                        title: "ENJEKTÖR DEĞİŞİM",
                        valueText: exp.injectorChangeKm.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "km"
                    )
                    MetricTile(
                        title: "ARIZA SİLME",
                        valueText: exp.dtcClearedHours.map { String(format: "%.0f sa", $0) } ?? "—",
                        unit: exp.dtcClearedKm.map { String(format: "%.0f km", $0) } ?? ""
                    )
                    MetricTile(
                        title: "MAZOTTA SU",
                        valueText: waterVal.map { $0 >= 0.5 ? "SU ALGILANDI" : "TEMİZ" } ?? "—",
                        unit: "",
                        accent: (waterVal ?? 0) >= 0.5 ? RSTheme.dangerRed : RSTheme.okGreen
                    )
                    MetricTile(
                        title: "FREN HİDROLİĞİ",
                        valueText: brakeFluidVal.map { $0 >= 0.5 ? "SEVİYE DÜŞÜK" : "NORMAL" } ?? "—",
                        unit: "",
                        accent: (brakeFluidVal ?? 0) >= 0.5 ? RSTheme.dangerRed : RSTheme.okGreen
                    )
                }
            }

            RSCard {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.vehicleSection = .identity
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(RSTheme.rsYellow)
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: 8).fill(RSTheme.rsYellow.opacity(0.14)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ECU Kimlik & Yazılım Bilgileri")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                            Text("11 beyin UDS 22F1xx, VIN tutarlılığı ve EDC17C84 Enjektör IMA")
                                .font(.caption2)
                                .foregroundColor(RSTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundColor(RSTheme.textMuted)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 4. Salt Okunur Arıza Kodu (DTC) Tarayıcısı

    private var dtcSection: some View {
        let totalDTCs = store.dtcReports.reduce(0) { $0 + $1.entries.count }

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "ARIZA KODU TARAMA (SALT OKUNUR)",
                    icon: "stethoscope",
                    trailingText: store.dtcReports.isEmpty ? nil : "\(totalDTCs) kayıt"
                )

                Text("Güvenlik kilidi aktif: Uygulama yalnızca gerçek arıza kodlarını okur (Mod 03/07 + PyREN UDS 19 02 AF). Hiçbir beyne silme veya yazma komutu göndermez.")
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)

                Button {
                    store.runDTCScan()
                } label: {
                    HStack {
                        if store.isScanningDTCs {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: "waveform.path.ecg")
                        }
                        Text(store.isScanningDTCs ? store.dtcScanProgressText : "\(ECUModule.allCases.count) Beyni Tara (Salt Okunur)")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(store.connectionState.isConnected ? RSTheme.rsYellow : RSTheme.bgElevated)
                    .foregroundColor(store.connectionState.isConnected ? .black : RSTheme.textMuted)
                    .cornerRadius(12)
                }
                .disabled(!store.connectionState.isConnected || store.isScanningDTCs || store.isScanningExpertise || store.isScanningECUIdentities)
            }

            ForEach(store.dtcReports) { report in
                let badge: (String, Color) = {
                    switch report.scanState {
                    case .clean:
                        return ("Temiz", RSTheme.okGreen)
                    case .faultsFound:
                        return ("\(report.entries.count) DTC", RSTheme.dangerRed)
                    case .noResponse:
                        return ("Yanıt Yok", RSTheme.textMuted)
                    case .unsupported:
                        return ("Destek Yok", RSTheme.textMuted)
                    case .error:
                        return ("Okuma Hatası", RSTheme.warnOrange)
                    }
                }()
                RSCard {
                    HStack {
                        Image(systemName: report.ecu.symbolName)
                            .foregroundColor(report.ecu.accentColor)
                        Text(report.ecu.displayNameTR)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Spacer()
                        StatusPill(text: badge.0, color: badge.1)
                    }

                    if report.entries.isEmpty {
                        Text(report.statusNote)
                            .font(.caption2)
                            .foregroundColor(RSTheme.textMuted)
                    } else {
                        ForEach(report.entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.formattedCode)
                                        .font(.subheadline.weight(.black).monospaced())
                                        .foregroundColor(RSTheme.rsYellow)
                                    Spacer()
                                    ForEach(entry.statusFlags.labelsTR, id: \.self) { lbl in
                                        StatusPill(text: lbl, color: RSTheme.warnOrange)
                                    }
                                }
                                Text(entry.descriptionTR)
                                    .font(.caption)
                                    .foregroundColor(.white)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
                        }
                    }
                }
            }
        }
    }
}
