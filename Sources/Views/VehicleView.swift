import SwiftUI

struct VehicleView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        VStack(spacing: 0) {
            Picker("Araç Bölümü", selection: $store.vehicleSection) {
                ForEach(VehicleSection.allCases) { sec in
                    Text(sec.rawValue).tag(sec)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(RSTheme.bgPrimary)

            ScrollView {
                VStack(spacing: 12) {
                    switch store.vehicleSection {
                    case .tpmsPark:
                        tpmsAndParkSection
                    case .climateWinter:
                        climateWinterSection
                    case .expertise:
                        expertiseSection
                    case .dtc:
                        dtcSection
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(RSTheme.bgPrimary)
    }

    // MARK: - 1. TPMS & Park Radarı

    private var tpmsAndParkSection: some View {
        let tpms = store.analysis.tpms
        let parkSD = store.readings["park_sd"]?.value
        let parkSI = store.readings["park_si"]?.value
        let parkSgI = store.readings["park_sgi"]?.value
        let parkSgD = store.readings["park_sgd"]?.value
        let closest = store.readings["park_closest"]?.value
        let revActive = (store.readings["emm_reverse_sw"]?.value ?? 0) >= 0.5

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "LASTİK BASINÇ & SICAKLIK (TPMS)",
                    icon: "circle.dotted.and.circle",
                    trailingText: tpms.lowBatteryFlag ? "Pil Zayıf (L1)" : nil
                )

                HStack(spacing: 12) {
                    VStack(spacing: 10) {
                        tireBox(title: "ÖN SOL", p: tpms.pressuresBar[0], t: tpms.tempsC[0])
                        tireBox(title: "ARKA SOL", p: tpms.pressuresBar[2], t: tpms.tempsC[2])
                    }

                    VStack(spacing: 6) {
                        Image(systemName: "car.top.door.frontleft.open")
                            .font(.system(size: 46))
                            .foregroundColor(RSTheme.textMuted)
                        if let fd = tpms.frontDeltaBar {
                            Text(String(format: "Ön Δ %.2f", fd))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(fd > 0.25 ? RSTheme.warnOrange : RSTheme.textSecondary)
                        }
                        if let rd = tpms.rearDeltaBar {
                            Text(String(format: "Arka Δ %.2f", rd))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(rd > 0.25 ? RSTheme.warnOrange : RSTheme.textSecondary)
                        }
                    }
                    .frame(width: 78)

                    VStack(spacing: 10) {
                        tireBox(title: "ÖN SAĞ", p: tpms.pressuresBar[1], t: tpms.tempsC[1])
                        tireBox(title: "ARKA SAĞ", p: tpms.pressuresBar[3], t: tpms.tempsC[3])
                    }
                }
            }

            RSCard {
                SectionHeaderRow(
                    title: "ARKA PARK SENSÖR RADARI (74E)",
                    icon: "sensor.tag.radiowaves.forward",
                    accent: revActive ? RSTheme.warnOrange : RSTheme.accentBlue,
                    trailingText: revActive ? "GERİ VİTES AKTİF" : (closest.map { String(format: "En Yakın: %.0f cm", $0) })
                )

                HStack(spacing: 8) {
                    parkBar(label: "Sol Dış", cm: parkSD)
                    parkBar(label: "Sol İç", cm: parkSI)
                    parkBar(label: "Sağ İç", cm: parkSgI)
                    parkBar(label: "Sağ Dış", cm: parkSgD)
                }
            }
        }
    }

    private func tireBox(title: String, p: Double?, t: Double?) -> some View {
        let low = (p ?? 2.3) < 2.00 && (p ?? 0) > 0.2
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundColor(RSTheme.textSecondary)
            Text(p.map { String(format: "%.2f bar", $0) } ?? "—")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundColor(low ? RSTheme.dangerRed : RSTheme.okGreen)
            Text(t.map { String(format: "%.0f °C", $0) } ?? "— °C")
                .font(.caption2.monospacedDigit())
                .foregroundColor(RSTheme.textMuted)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(RSTheme.bgElevated))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(low ? RSTheme.dangerRed.opacity(0.6) : RSTheme.borderSubtle, lineWidth: 1)
        )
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
                SectionHeaderRow(title: "MANUEL KLİMA (CAMAN 744)", icon: "snowflake", accent: RSTheme.accentBlue)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "EVAPORATÖR PETEK",
                        valueText: v("caman_evap_temp").map { String(format: "%.1f", $0) } ?? "—",
                        unit: "°C",
                        accent: RSTheme.accentBlue
                    )
                    MetricTile(
                        title: "KOMPRESÖR GÜCÜ",
                        valueText: v("caman_comp_watts").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "W",
                        accent: (v("caman_comp_watts") ?? 0) > 100 ? RSTheme.rsYellow : .white
                    )
                }
            }

            RSCard {
                SectionHeaderRow(title: "KIŞLIK ISITMA & SOĞUTMA FANLARI", icon: "thermometer.snowflake")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "PTC KALORİFER GÜCÜ",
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

        return Group {
            RSCard {
                SectionHeaderRow(title: "EKSPERTİZ TARAMASI (4 BEYİN)", icon: "checkmark.shield.fill")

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
                .disabled(!store.connectionState.isConnected || store.isScanningExpertise)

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
                    MetricTile(title: "GÖSTERGE DIŞ (743)", valueText: exp.clusterExtKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                    MetricTile(title: "ABS BEYNİ (740)", valueText: exp.absKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                    MetricTile(title: "EMM BEYNİ (74D)", valueText: exp.emmKm.map { String(format: "%.0f", $0) } ?? "—", unit: "km")
                }
            }

            RSCard {
                SectionHeaderRow(title: "GÜVENLİK, ANAHTAR & BAKIM İZLERİ", icon: "key.radiowaves.forward")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "AİRBAG KAZA BAYRAĞI",
                        valueText: exp.airbagCrashFlag.map { $0 ? "KAYIT VAR" : "TEMİZ (0)" } ?? "—",
                        unit: "",
                        accent: exp.airbagCrashFlag == true ? RSTheme.dangerRed : RSTheme.okGreen
                    )
                    MetricTile(
                        title: "TANIMLI KART SAYISI",
                        valueText: exp.keyCount.map { "\($0)" } ?? "—",
                        unit: "adet"
                    )
                    MetricTile(
                        title: "1. KUMANDA BASIM",
                        valueText: exp.key1Presses.map { "\($0)" } ?? "—",
                        unit: ""
                    )
                    MetricTile(
                        title: "2. KUMANDA BASIM",
                        valueText: exp.key2Presses.map { "\($0)" } ?? "—",
                        unit: ""
                    )
                    MetricTile(
                        title: "SON ENJEKTÖR DEĞİŞİM",
                        valueText: exp.injectorChangeKm.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "km"
                    )
                    MetricTile(
                        title: "ARIZA SİLME SONRASI",
                        valueText: exp.dtcClearedHours.map { String(format: "%.0f sa", $0) } ?? "—",
                        unit: exp.dtcClearedKm.map { String(format: "%.0f km", $0) } ?? ""
                    )
                }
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

                Text("Güvenlik kilidi aktif: Uygulama yalnızca arıza kodlarını okur (Mod 03/07 + UDS 19 02 FF). Hiçbir beyne silme veya yazma komutu göndermez.")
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
                        Text(store.isScanningDTCs ? store.dtcScanProgressText : "11 Beyni Tara (Salt Okunur)")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(store.connectionState.isConnected ? RSTheme.rsYellow : RSTheme.bgElevated)
                    .foregroundColor(store.connectionState.isConnected ? .black : RSTheme.textMuted)
                    .cornerRadius(12)
                }
                .disabled(!store.connectionState.isConnected || store.isScanningDTCs)
            }

            ForEach(store.dtcReports) { report in
                RSCard {
                    HStack {
                        Image(systemName: report.ecu.symbolName)
                            .foregroundColor(report.ecu.accentColor)
                        Text(report.ecu.displayNameTR)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Spacer()
                        StatusPill(
                            text: report.entries.isEmpty ? "Temiz" : "\(report.entries.count) DTC",
                            color: report.entries.isEmpty ? RSTheme.okGreen : RSTheme.dangerRed
                        )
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
