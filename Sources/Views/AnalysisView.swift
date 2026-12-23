import Charts
import SwiftUI

struct AnalysisView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        VStack(spacing: 0) {
            Picker("Analiz Bölümü", selection: $store.analysisSection) {
                ForEach(AnalysisSection.allCases) { sec in
                    Text(sec.rawValue).tag(sec)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(RSTheme.bgPrimary)

            ScrollView {
                VStack(spacing: 12) {
                    switch store.analysisSection {
                    case .overview:
                        overviewSection
                    case .dpf:
                        dpfSection
                    case .injectors:
                        injectorsSection
                    case .battery:
                        batterySection
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(RSTheme.bgPrimary)
        .sheet(isPresented: $store.isDPFServiceSheetPresented, onDismiss: {
            store.handleDPFServiceSheetDismissed()
        }) {
            DPFServiceRegenSheet(store: store)
        }
    }

    // MARK: - 1. Özet & Akıllı Uyarılar

    private var overviewSection: some View {
        let rep = store.analysis
        return Group {
            RSCard {
                SectionHeaderRow(title: "ARAÇ SAĞLIK PUANI", icon: "heart.text.square.fill")
                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .stroke(RSTheme.bgElevated, lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: CGFloat(rep.overallScore) / 100.0)
                            .stroke(
                                RSTheme.scoreColor(rep.overallScore),
                                style: StrokeStyle(lineWidth: 10, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 1) {
                            Text("\(rep.overallScore)")
                                .font(.system(size: 30, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                            Text("/ 100")
                                .font(.caption2)
                                .foregroundColor(RSTheme.textMuted)
                        }
                    }
                    .frame(width: 92, height: 92)

                    VStack(spacing: 6) {
                        ForEach(rep.subsystemScores) { sub in
                            HStack {
                                Text(sub.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(RSTheme.textSecondary)
                                Spacer()
                                Text(sub.statusText)
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(RSTheme.scoreColor(sub.score))
                                Text("\(sub.score)")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundColor(.white)
                                    .frame(width: 28, alignment: .trailing)
                            }
                        }
                    }
                }
            }

            RSCard {
                SectionHeaderRow(
                    title: "AKILLI ANALİZ & UYARILAR",
                    icon: "exclamationmark.triangle.fill",
                    accent: rep.alerts.isEmpty ? RSTheme.okGreen : RSTheme.warnOrange,
                    trailingText: "\(rep.alerts.count) kayıt"
                )

                if rep.alerts.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(RSTheme.okGreen)
                            .font(.title3)
                        Text(store.connectionState.isConnected
                             ? "Şu anda kritik veya uyarı düzeyinde anomali tespit edilmedi."
                             : "Canlı analiz için adaptöre bağlanın veya Demo Modu başlatın.")
                            .font(.caption)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(rep.alerts) { alert in
                        AlertRowCard(alert: alert)
                    }
                }
            }
        }
    }

    // MARK: - 2. DPF & Emisyon Derin Analiz

    private var dpfSection: some View {
        let dpf = store.analysis.dpf
        let sootPct = (dpf.sootPercent ?? 0) / 100.0
        let sootBarColor: Color = sootPct >= 0.78 ? RSTheme.warnOrange : (sootPct >= 0.60 ? RSTheme.rsYellow : RSTheme.okGreen)
        func rv(_ id: String) -> Double? { store.readings[id]?.value }

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "DPF PARTİKÜL FİLTRESİ",
                    icon: "aqi.medium",
                    accent: dpf.isRegenActive ? RSTheme.warnOrange : RSTheme.rsYellow
                )

                HStack(spacing: 8) {
                    StatusPill(
                        text: dpf.isRegenActive ? "REJEN AKTİF" : "Normal Sürüş",
                        color: dpf.isRegenActive ? RSTheme.warnOrange : RSTheme.okGreen
                    )
                    StatusPill(
                        text: dpf.isNoxPurgeActive ? "NOx Purge Aktif" : "NOx Beklemede",
                        color: dpf.isNoxPurgeActive ? RSTheme.accentBlue : RSTheme.textMuted
                    )
                    if dpf.isSoxPurgeActive {
                        StatusPill(text: "SOx Temizlik", color: RSTheme.warnOrange)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Kurum Doluluğu (CSF · 23 g Ölçeği)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(RSTheme.textSecondary)
                        Spacer()
                        Text(dpf.sootGrams.map { String(format: "%.2f g (%%%.0f)", $0, dpf.sootPercent ?? 0) } ?? "—")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundColor(.white)
                    }
                    GeometryReader { geo in
                        let regenMarkFrac = 18.0 / 23.0
                        ZStack(alignment: .leading) {
                            Capsule().fill(RSTheme.bgElevated)
                            Capsule()
                                .fill(sootBarColor)
                                .frame(width: geo.size.width * min(1.0, max(0.0, sootPct)))
                            Rectangle()
                                .fill(Color.white.opacity(0.75))
                                .frame(width: 2, height: 12)
                                .offset(x: max(0.0, geo.size.width * regenMarkFrac - 1.0))
                        }
                    }
                    .frame(height: 10)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "EGZOZ °C",
                        valueText: dpf.exhaustTempC.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "°C",
                        accent: (dpf.exhaustTempC ?? 0) > 520 ? RSTheme.warnOrange : .white,
                        subtitle: rv("ecm_dpf_temp_target").map { String(format: "Hedef %.0f°C", $0) }
                    )
                    MetricTile(
                        title: "FARK BASINCI",
                        valueText: dpf.diffPressureMbar.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "mbar",
                        accent: (dpf.diffPressureMbar ?? 0) > 120 ? RSTheme.warnOrange : RSTheme.accentBlue,
                        subtitle: rv("ecm_dpf_gas_flow").map { String(format: "%.0f m³/h", $0) }
                    )
                    MetricTile(
                        title: "YAĞ SEYRELME",
                        valueText: dpf.oilSootPercent.map { String(format: "%.2f", $0) } ?? "—",
                        unit: "%",
                        accent: (dpf.oilSootPercent ?? 0) >= 6.0 ? RSTheme.dangerRed : ((dpf.oilSootPercent ?? 0) >= 3.5 ? RSTheme.warnOrange : RSTheme.okGreen),
                        subtitle: dpf.oilVerdict
                    )
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "SON REJENDEN",
                        valueText: rv("ecm_dpf_dist_since_regen").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "km",
                        subtitle: rv("ecm_dpf_last_regen_dur").map { String(format: "Süre %.1f dk", $0) }
                    )
                    MetricTile(
                        title: "EGR KONUMU",
                        valueText: rv("ecm_egr_pos").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "%",
                        accent: RSTheme.accentBlue,
                        subtitle: rv("ecm_egr_cmd").map { String(format: "İstek %.0f%%", $0) }
                    )
                    MetricTile(
                        title: "REJEN SAYACI",
                        valueText: rv("ecm_dpf_regen_ok_cnt").map { String(format: "%.0f OK", $0) } ?? "—",
                        unit: "",
                        subtitle: rv("ecm_dpf_regen_fail_cnt").map { String(format: "İptal: %.0f", $0) }
                    )
                }
            }

            RSCard {
                SectionHeaderRow(
                    title: "DPF SERVİS REJENERASYONU (CLIP SC017)",
                    icon: "flame.fill",
                    accent: RSTheme.warnOrange,
                    trailingText: "EDC17C84 · 7E0"
                )

                Text("Yolda doğal rejenerasyonun tamamlanamadığı durumlar için Renault CLIP SC017 statik partikül filtresi temizleme sihirbazı. Ön-koşul doğrulaması, canlı sıcaklık/faz takibi ve Acil Durdur (VP267) içerir.")
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)

                Button {
                    store.openDPFServiceWizard()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "flame.fill")
                        Text(store.connectionState.isConnected
                             ? "DPF Servis Rejenerasyonu Sihirbazını Aç"
                             : "Servis Rejenerasyonu İçin Adaptöre Bağlanın")
                            .font(.caption.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(store.connectionState.isConnected ? RSTheme.warnOrange : RSTheme.bgElevated)
                    .foregroundColor(store.connectionState.isConnected ? .black : RSTheme.textMuted)
                    .cornerRadius(10)
                }
                .disabled(!store.connectionState.isConnected || store.isScanningDTCs || store.isScanningExpertise || store.isScanningECUIdentities)
            }

            RSCard {
                SectionHeaderRow(
                    title: "SON 10 DPF REJEN ARALIĞI (KM)",
                    icon: "chart.bar.fill",
                    trailingText: dpf.averageIntervalKm.map { String(format: "Ort: %.0f km", $0) }
                )

                if dpf.intervalsKm.isEmpty {
                    Text("10 döngülük DPF geçmişi için Araç → Ekspertiz taraması çalıştırın veya bekleyin.")
                        .font(.caption)
                        .foregroundColor(RSTheme.textSecondary)
                } else {
                    Chart(Array(dpf.intervalsKm.enumerated()), id: \.offset) { idx, km in
                        BarMark(
                            x: .value("Döngü", "#\(idx + 1)"),
                            y: .value("KM", km)
                        )
                        .foregroundStyle(km < 300 ? RSTheme.warnOrange : RSTheme.rsYellow)
                        .cornerRadius(4)
                    }
                    .frame(height: 160)
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                }
            }
        }
    }

    // MARK: - 3. Enjektör ZFC Denge Analizi

    private var injectorsSection: some View {
        let inj = store.analysis.injectors
        let hasZFCData = inj.values.contains { $0 != nil }
        let cylData: [(String, Double)] = inj.values.enumerated().map { idx, val in
            ("Sil.\(idx + 1)", val ?? 0)
        }
        func rv(_ id: String) -> Double? { store.readings[id]?.value }

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "ENJEKTÖR ZFC DÜZELTME DENGESİ",
                    icon: "drop.fill",
                    accent: RSTheme.color(for: inj.severity)
                )

                HStack {
                    StatusPill(text: inj.verdict, color: RSTheme.color(for: inj.severity))
                    Spacer()
                    if let spread = inj.spreadUs {
                        Text(String(format: "Max Fark: %.1f µs", spread))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(.white)
                    }
                }

                if hasZFCData {
                    Chart(cylData, id: \.0) { item in
                        RuleMark(y: .value("Sıfır", 0.0))
                            .foregroundStyle(Color.white.opacity(0.25))
                        BarMark(
                            x: .value("Silindir", item.0),
                            y: .value("µs", item.1)
                        )
                        .foregroundStyle(abs(item.1) > 50 ? RSTheme.dangerRed : (abs(item.1) > 28 ? RSTheme.warnOrange : RSTheme.okGreen))
                        .cornerRadius(6)
                    }
                    .chartYScale(domain: -100.0...100.0)
                    .frame(height: 190)
                } else {
                    Text("Canlı Pilot-1 ZFC düzeltme verisi için OBD veya Demo bağlantısı bekleniyor.")
                        .font(.caption)
                        .foregroundColor(RSTheme.textSecondary)
                        .padding(.vertical, 16)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(0..<4, id: \.self) { idx in
                        let v = inj.values[idx]
                        MetricTile(
                            title: "\(idx + 1). SİLİNDİR ZFC",
                            valueText: v.map { String(format: "%+.1f", $0) } ?? "—",
                            unit: "µs",
                            accent: abs(v ?? 0) > 50 ? RSTheme.dangerRed : .white
                        )
                    }
                }
            }

            fbcBalanceCard(inj: inj)

            RSCard {
                SectionHeaderRow(title: "RAIL HATTI, DEBİ & MOTOR TORKU", icon: "fuelpump.fill")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "RAIL BASINCI",
                        valueText: rv("ecm_rail_press").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "bar",
                        accent: RSTheme.accentBlue,
                        subtitle: rv("ecm_rail_target").map { String(format: "Hedef %.0f", $0) }
                    )
                    MetricTile(
                        title: "MAZOT °C",
                        valueText: rv("ecm_fuel_temp").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "°C",
                        accent: (rv("ecm_fuel_temp") ?? 30) > 75 ? RSTheme.warnOrange : .white
                    )
                    MetricTile(
                        title: "MOTOR TORKU",
                        valueText: rv("ecm_engine_torque").map { String(format: "%.0f", $0) } ?? "—",
                        unit: "Nm",
                        accent: RSTheme.rsYellow
                    )
                    MetricTile(
                        title: "TOPLAM ENJ.",
                        valueText: rv("ecm_fuel_qty").map { String(format: "%.1f", $0) } ?? "—",
                        unit: "mg/stk"
                    )
                    MetricTile(
                        title: "ANA ENJ.",
                        valueText: rv("ecm_main_inj_flow").map { String(format: "%.1f", $0) } ?? "—",
                        unit: "mg/cp"
                    )
                    MetricTile(
                        title: "POST ENJ.",
                        valueText: rv("ecm_post_inj_flow").map { String(format: "%.1f", $0) } ?? "—",
                        unit: "mg/cp",
                        accent: (rv("ecm_post_inj_flow") ?? 0) > 0.5 ? RSTheme.warnOrange : .white
                    )
                }
            }
        }
    }

    private func fbcBalanceCard(inj: InjectorHealthReport) -> some View {
        RSCard {
            SectionHeaderRow(
                title: "FBC CANLI YAKIT DENGELEME",
                icon: "dial.medium.fill",
                accent: RSTheme.accentBlue,
                trailingText: inj.fbcSpreadMg.map { String(format: "Yayılım: %.2f mg/hub", $0) }
            )
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(0..<4, id: \.self) { idx in
                    let v = inj.fbcValues[idx]
                    let absVal = abs(v ?? 0)
                    let color: Color = absVal > 2.5 ? RSTheme.dangerRed : (absVal > 1.5 ? RSTheme.warnOrange : RSTheme.okGreen)
                    MetricTile(
                        title: "\(idx + 1). SİLİNDİR FBC",
                        valueText: v.map { String(format: "%+.2f", $0) } ?? "—",
                        unit: "mg/hub",
                        accent: v == nil ? .white : color
                    )
                }
            }
        }
    }

    // MARK: - 4. Akü & EMM Enerji Yönetimi

    private var batterySection: some View {
        let bat = store.analysis.battery
        let totalStarts = store.readings["emm_total_starts"]?.value ?? store.readings["ecm_total_starts"]?.value
        let normalStarts = store.readings["emm_normal_starts"]?.value
        let ssStarts = store.readings["emm_ss_starts"]?.value

        let isFallbackOnly = bat.voltageV == nil
            && bat.socPercent == nil
            && bat.currentAmps == nil
            && bat.crankMinV == nil
            && bat.sleepV == nil
            && bat.altLoadPercent == nil
            && (bat.fallbackVoltageV != nil || bat.fallbackBatteryTempC != nil)

        let displayVoltage = bat.voltageV ?? bat.fallbackVoltageV
        let showFallbackNote = bat.voltageV == nil && (bat.fallbackVoltageV != nil || bat.fallbackBatteryTempC != nil)

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "AKÜ & ŞARJ YÖNETİMİ",
                    icon: "battery.100.bolt",
                    accent: RSTheme.color(for: bat.crankSeverity),
                    trailingText: bat.batterySourceLabel
                )

                HStack {
                    StatusPill(text: bat.crankVerdict, color: RSTheme.color(for: bat.crankSeverity))
                    if let sofText = bat.sofStatusText {
                        StatusPill(text: sofText, color: RSTheme.color(for: bat.sofSeverity))
                    }
                    Spacer()
                    if let amps = bat.currentAmps {
                        Text(amps >= 0 ? String(format: "Şarj: +%.1f A", amps) : String(format: "Deşarj: %.1f A", amps))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(amps >= 0 ? RSTheme.okGreen : RSTheme.warnOrange)
                    } else if let tempC = bat.fallbackBatteryTempC {
                        Text(String(format: "Akü: %.0f °C", tempC))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(RSTheme.textSecondary)
                    }
                }

                if showFallbackNote {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundColor(RSTheme.accentBlue)
                        Text("Birincil enerji sensörleri yerine sistem voltajı \(bat.batterySourceLabel) üzerinden gösteriliyor.")
                            .font(.caption2)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.accentBlue.opacity(0.10)))
                }

                if isFallbackOnly {
                    batteryFallbackGrid(bat: bat)
                } else {
                    batteryFullGrid(bat: bat, displayVoltage: displayVoltage)
                }
            }

            if !isFallbackOnly || totalStarts != nil || normalStarts != nil || ssStarts != nil {
                RSCard {
                    SectionHeaderRow(title: "MARŞ & ENERJİ ÖZETİ", icon: "arrow.triangle.2.circlepath")
                    if normalStarts == nil && ssStarts == nil {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            MetricTile(title: "TOPLAM MARŞ", valueText: totalStarts.map { String(format: "%.0f", $0) } ?? "—", unit: "")
                            MetricTile(
                                title: "AKÜ SICAKLIK",
                                valueText: bat.batteryTempC.map { String(format: "%.0f", $0) } ?? "—",
                                unit: "°C",
                                accent: RSTheme.accentBlue
                            )
                            MetricTile(
                                title: "ALT. GÜÇ",
                                valueText: bat.altMechanicalWatts.map { String(format: "%.0f", $0) } ?? "—",
                                unit: "W",
                                accent: RSTheme.rsYellow
                            )
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            MetricTile(title: "TOPLAM MARŞ", valueText: totalStarts.map { String(format: "%.0f", $0) } ?? "—", unit: "")
                            MetricTile(title: "NORMAL MARŞ", valueText: normalStarts.map { String(format: "%.0f", $0) } ?? "—", unit: "")
                            MetricTile(title: "START&STOP", valueText: ssStarts.map { String(format: "%.0f", $0) } ?? "—", unit: "")
                        }
                    }
                }
            }
        }
    }

    private func batteryFallbackGrid(bat: BatteryHealthReport) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            MetricTile(
                title: "SİSTEM VOLTAJ",
                valueText: bat.fallbackVoltageV.map { String(format: "%.2f", $0) } ?? "—",
                unit: "V",
                accent: RSTheme.rsYellow,
                subtitle: bat.batterySourceLabel
            )
            MetricTile(
                title: "AKÜ SICAKLIK",
                valueText: bat.fallbackBatteryTempC.map { String(format: "%.1f", $0) } ?? "—",
                unit: "°C",
                accent: RSTheme.accentBlue
            )
        }
    }

    private func batteryFullGrid(bat: BatteryHealthReport, displayVoltage: Double?) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            MetricTile(
                title: "DOLULUK (SOC)",
                valueText: bat.socPercent.map { String(format: "%.1f", $0) } ?? "—",
                unit: "%",
                accent: (bat.socPercent ?? 85) < 75 ? RSTheme.warnOrange : RSTheme.okGreen
            )
            MetricTile(
                title: bat.voltageV != nil ? "AKÜ VOLTAJ" : "SİSTEM V",
                valueText: displayVoltage.map { String(format: "%.2f", $0) } ?? "—",
                unit: "V",
                accent: RSTheme.rsYellow
            )
            MetricTile(
                title: "AKÜ AKIMI",
                valueText: bat.currentAmps.map { String(format: "%+.1f", $0) } ?? "—",
                unit: "A",
                accent: (bat.currentAmps ?? 0) >= 0 ? RSTheme.okGreen : RSTheme.warnOrange
            )
            MetricTile(
                title: "MARŞ MİN V",
                valueText: bat.crankMinV.map { String(format: "%.2f", $0) } ?? "—",
                unit: "V",
                accent: RSTheme.color(for: bat.crankSeverity),
                subtitle: bat.crankMinV != nil ? "IBS dip" : nil
            )
            MetricTile(
                title: "UYKU VOLTAJ",
                valueText: bat.sleepV.map { String(format: "%.2f", $0) } ?? "—",
                unit: "V"
            )
            MetricTile(
                title: "ALT. YÜK",
                valueText: bat.altLoadPercent.map { String(format: "%.0f%%", $0) } ?? "—",
                unit: bat.altMechanicalWatts.map { String(format: "%.0fW", $0) } ?? ""
            )
        }
    }
}

private struct AlertRowCard: View {
    let alert: VehicleAlert

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(RSTheme.color(for: alert.severity))
                    .frame(width: 8, height: 8)
                Text(alert.title)
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
            }
            Text(alert.detail)
                .font(.caption2)
                .foregroundColor(RSTheme.textSecondary)
            Text("Öneri: \(alert.advice)")
                .font(.caption2)
                .foregroundColor(RSTheme.rsYellow.opacity(0.9))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(RSTheme.bgElevated)
        )
    }
}
