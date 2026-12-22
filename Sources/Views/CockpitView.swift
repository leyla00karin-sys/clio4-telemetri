import SwiftUI

struct CockpitView: View {
    @ObservedObject var store: TelemetryStore
    let onOpenConnection: () -> Void

    private func val(_ id: String) -> Double? {
        store.readings[id]?.value
    }

    private func isStale(_ id: String, maxAge: TimeInterval = 8.0) -> Bool {
        store.readings[id] != nil && store.isReadingStale(id, maxAge: maxAge)
    }

    private var gearText: String {
        guard let raw = val("ecm_gear") else { return "—" }
        let g = Int(raw.rounded())
        if g < 0 { return "R" }
        if g == 0 { return "N" }
        return "\(g)"
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 7) {
                if !store.connectionState.isConnected {
                    welcomeConnectCard
                }

                primaryGaugesCard
                boostAndFuelCard
                thermalStripCard
                dpfStatusCard
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .background(RSTheme.bgPrimary)
    }

    private var welcomeConnectCard: some View {
        RSCard {
            HStack(spacing: 12) {
                Image(systemName: "bolt.car.fill")
                    .font(.title2)
                    .foregroundColor(RSTheme.rsYellow)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Clio IV 1.5 dCi · K9K 628")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Text("Vgate iCar Pro 2S ile bağlanın veya araç dışında Demo Modu'nu başlatın.")
                        .font(.caption)
                        .foregroundColor(RSTheme.textSecondary)
                }
            }
            HStack(spacing: 10) {
                Button {
                    store.connectToPreferredBLEDevice()
                } label: {
                    Label("Adaptöre Bağlan", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RSTheme.rsYellow)
                        .foregroundColor(.black)
                        .cornerRadius(10)
                }

                Button {
                    store.startDemoMode(scenario: .normalDriving)
                } label: {
                    Label("Demo Başlat", systemImage: "play.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RSTheme.bgElevated)
                        .foregroundColor(RSTheme.accentBlue)
                        .cornerRadius(10)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.caption2)
                    .foregroundColor(RSTheme.rsYellow)
                Text("Designed & Engineered by Tolga Şahin")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(RSTheme.rsYellow.opacity(0.92))
                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private var primaryGaugesCard: some View {
        let rpm = val("ecm_rpm") ?? 0
        let speed = val("ecm_speed") ?? 0
        let load = val("ecm_engine_load") ?? 0
        let pedal = val("ecm_pedal_pos") ?? 0

        return RSCard(padding: 10, spacing: 6) {
            SectionHeaderRow(
                title: "SÜRÜŞ KOKPİTİ",
                icon: "speedometer",
                trailingText: String(format: "Yük %%%.0f · Gaz %%%.0f", load, pedal)
            )

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                ArcGaugeView(
                    title: "DEVİR",
                    value: rpm,
                    minValue: 0,
                    maxValue: 5500,
                    unit: "RPM",
                    formattedValue: val("ecm_rpm") != nil ? String(format: "%.0f", rpm) : "—",
                    accent: RSTheme.rsYellow,
                    redlineFraction: 4500.0 / 5500.0,
                    isStale: isStale("ecm_rpm"),
                    lineWidth: 9,
                    valueFontSize: 22
                )
                .frame(width: 94, height: 94)

                Spacer(minLength: 4)

                VStack(spacing: 3) {
                    Text("VİTES")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(RSTheme.textMuted)
                    Text(gearText)
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .foregroundColor(gearText == "R" ? RSTheme.warnOrange : RSTheme.rsYellow)
                        .frame(width: 48, height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(RSTheme.bgElevated)
                        )
                        .opacity(isStale("ecm_gear") ? 0.55 : 1.0)
                    if let slope = val("ecm_slope_pct") {
                        Text(String(format: "Eğim %+.0f%%", slope))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(RSTheme.textSecondary)
                            .opacity(isStale("ecm_slope_pct") ? 0.55 : 1.0)
                    }
                }

                Spacer(minLength: 4)

                ArcGaugeView(
                    title: "HIZ",
                    value: speed,
                    minValue: 0,
                    maxValue: 200,
                    unit: "km/h",
                    formattedValue: val("ecm_speed") != nil ? String(format: "%.0f", speed) : "—",
                    accent: RSTheme.accentBlue,
                    isStale: isStale("ecm_speed"),
                    lineWidth: 9,
                    valueFontSize: 22
                )
                .frame(width: 94, height: 94)

                Spacer(minLength: 0)
            }
            .padding(.bottom, -6)
        }
    }

    private var boostAndFuelCard: some View {
        let relBoost = store.analysis.relativeBoostBar
        let relTarget = store.analysis.boostTargetRelativeBar
        let rail = val("ecm_rail_press")
        let l100 = store.analysis.instantLPer100Km
        let fuelLh = val("ecm_fuel_rate")
        let tankL = val("cluster_fuel_l2")

        return RSCard(padding: 10, spacing: 6) {
            SectionHeaderRow(title: "TURBO & ENJEKSİYON", icon: "wind")

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Relatif Turbo Basıncı")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(RSTheme.textSecondary)
                    Spacer()
                    Text(relBoost.map { String(format: "%+.2f bar", $0) } ?? "—")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundColor(RSTheme.rsYellow)
                    if let relTarget {
                        Text(String(format: "(Hedef %+.2f)", relTarget))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(RSTheme.textMuted)
                    }
                }
                GeometryReader { geo in
                    let frac = min(1.0, max(0.0, (relBoost ?? 0) / 1.8))
                    let tgtFrac = min(1.0, max(0.0, (relTarget ?? 0) / 1.8))
                    ZStack(alignment: .leading) {
                        Capsule().fill(RSTheme.bgElevated)
                        Capsule()
                            .fill(LinearGradient(colors: [RSTheme.accentBlue, RSTheme.rsYellow], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * frac)
                        if relTarget != nil {
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 2, height: 12)
                                .offset(x: min(max(0.0, geo.size.width * tgtFrac), max(0.0, geo.size.width - 2.0)))
                        }
                    }
                }
                .frame(height: 8)
            }
            .opacity(isStale("ecm_boost_abs") ? 0.55 : 1.0)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                MetricTile(
                    title: "RAIL BASINCI",
                    valueText: rail.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "bar",
                    accent: RSTheme.accentBlue,
                    isStale: isStale("ecm_rail_press"),
                    compact: true
                )
                MetricTile(
                    title: "TÜKETİM",
                    valueText: l100.map { String(format: "%.1f", $0) } ?? (fuelLh.map { String(format: "%.2f", $0) } ?? "—"),
                    unit: l100 != nil ? "L/100" : "L/h",
                    accent: RSTheme.okGreen,
                    subtitle: fuelLh.map { String(format: "%.2f L/saat", $0) },
                    isStale: isStale("ecm_fuel_rate"),
                    compact: true
                )
                MetricTile(
                    title: "DEPO (L2)",
                    valueText: tankL.map { String(format: "%.1f", $0) } ?? "—",
                    unit: "L",
                    accent: (tankL ?? 20) < 7 ? RSTheme.warnOrange : .white,
                    isStale: isStale("cluster_fuel_l2", maxAge: 45.0),
                    compact: true
                )
            }
        }
    }

    private var thermalStripCard: some View {
        let coolant = val("ecm_coolant_temp")
        let turbine = val("ecm_turbine_temp")
        let intake = val("ecm_intake_temp")
        let ambient = val("cluster_ambient_temp")

        return RSCard(padding: 10, spacing: 6) {
            SectionHeaderRow(title: "SICAKLIKLAR", icon: "thermometer.medium")
            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 6
            ) {
                MetricTile(
                    title: "HARARET",
                    valueText: coolant.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: (coolant ?? 80) > 100 ? RSTheme.dangerRed : RSTheme.okGreen,
                    isStale: isStale("ecm_coolant_temp", maxAge: 15.0),
                    compact: true
                )
                MetricTile(
                    title: "TURBO",
                    valueText: turbine.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: (turbine ?? 0) > 750 ? RSTheme.dangerRed : ((turbine ?? 0) > 550 ? RSTheme.warnOrange : RSTheme.rsYellow),
                    isStale: isStale("ecm_turbine_temp", maxAge: 15.0),
                    compact: true
                )
                MetricTile(
                    title: "EMME",
                    valueText: intake.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: RSTheme.accentBlue,
                    isStale: isStale("ecm_intake_temp", maxAge: 15.0),
                    compact: true
                )
                MetricTile(
                    title: "DIŞ HAVA",
                    valueText: ambient.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    isStale: isStale("cluster_ambient_temp", maxAge: 45.0),
                    compact: true
                )
            }
        }
    }

    private var dpfStatusCard: some View {
        let dpf = store.analysis.dpf
        let sootPct = (dpf.sootPercent ?? 0) / 100.0
        let sootColor: Color = sootPct >= 0.78 ? RSTheme.warnOrange : (sootPct >= 0.60 ? RSTheme.rsYellow : RSTheme.okGreen)

        return RSCard(padding: 10, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "aqi.medium")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(dpf.isRegenActive ? RSTheme.warnOrange : RSTheme.rsYellow)
                Text("DPF PARTİKÜL")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(RSTheme.textPrimary)
                Spacer(minLength: 4)
                if dpf.isNoxPurgeActive {
                    StatusPill(text: "NOx", color: RSTheme.accentBlue)
                }
                if dpf.isSoxPurgeActive {
                    StatusPill(text: "SOx", color: RSTheme.warnOrange)
                }
                StatusPill(
                    text: dpf.isRegenActive ? "REJEN AKTİF" : "Normal",
                    color: dpf.isRegenActive ? RSTheme.warnOrange : RSTheme.okGreen
                )
            }

            // Tek bakışta belirgin Kurum Doluluğu paneli (23 g = %100, ~18 g = rejen eşiği)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("KURUM DOLULUĞU")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(RSTheme.textSecondary)
                        if let grams = dpf.sootGrams {
                            HStack(alignment: .lastTextBaseline, spacing: 4) {
                                Text(String(format: "%.1f", grams))
                                    .font(.system(size: 28, weight: .black, design: .rounded).monospacedDigit())
                                    .foregroundColor(sootPct >= 0.78 ? RSTheme.warnOrange : .white)
                                Text("g / 23 g")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundColor(RSTheme.textMuted)
                            }
                        } else {
                            Text("—")
                                .font(.system(size: 26, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                        }
                    }

                    Spacer()

                    if let pct = dpf.sootPercent {
                        Text(String(format: "%%%.0f", pct))
                            .font(.system(size: 20, weight: .black, design: .rounded).monospacedDigit())
                            .foregroundColor(sootColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(sootColor.opacity(0.16))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(sootColor.opacity(0.45), lineWidth: 1)
                            )
                    }
                }

                GeometryReader { geo in
                    let regenMarkFrac = 18.0 / 23.0
                    ZStack(alignment: .leading) {
                        Capsule().fill(RSTheme.bgElevated)
                        Capsule()
                            .fill(sootColor)
                            .frame(width: geo.size.width * min(1.0, max(0.0, sootPct)))
                        // 18 g (~%78) tipik rejenerasyon başlangıç işaret çizgisi
                        Rectangle()
                            .fill(Color.white.opacity(0.75))
                            .frame(width: 2, height: 12)
                            .offset(x: max(0.0, geo.size.width * regenMarkFrac - 1.0))
                    }
                }
                .frame(height: 10)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(RSTheme.bgElevated.opacity(0.65))
            )
            .opacity(isStale("ecm_dpf_soot", maxAge: 15.0) ? 0.55 : 1.0)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                MetricTile(
                    title: "EGZOZ °C",
                    valueText: dpf.exhaustTempC.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: (dpf.exhaustTempC ?? 0) > 520 ? RSTheme.warnOrange : .white,
                    isStale: isStale("ecm_dpf_temp", maxAge: 15.0),
                    compact: true,
                    valueFontSize: 22
                )
                MetricTile(
                    title: "FARK BASINCI",
                    valueText: dpf.diffPressureMbar.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "mbar",
                    accent: (dpf.diffPressureMbar ?? 0) > 120 ? RSTheme.warnOrange : RSTheme.accentBlue,
                    isStale: isStale("ecm_dpf_diff_press", maxAge: 15.0),
                    compact: true
                )
                MetricTile(
                    title: "YAĞ SEYRELME",
                    valueText: dpf.oilSootPercent.map { String(format: "%.2f", $0) } ?? "—",
                    unit: "%",
                    accent: (dpf.oilSootPercent ?? 0) >= 6.0 ? RSTheme.dangerRed : ((dpf.oilSootPercent ?? 0) >= 3.5 ? RSTheme.warnOrange : RSTheme.okGreen),
                    subtitle: dpf.oilVerdict,
                    isStale: isStale("ecm_oil_dilution", maxAge: 12.0),
                    compact: true
                )
            }
        }
    }
}
