import SwiftUI

struct CockpitView: View {
    @ObservedObject var store: TelemetryStore
    let onOpenConnection: () -> Void

    private func val(_ id: String) -> Double? {
        store.readings[id]?.value
    }

    private var gearText: String {
        guard let raw = val("ecm_gear") else { return "—" }
        let g = Int(raw.rounded())
        if g < 0 { return "R" }
        if g == 0 { return "N" }
        return "\(g)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if !store.connectionState.isConnected {
                    welcomeConnectCard
                }

                primaryGaugesCard
                boostAndFuelCard
                thermalStripCard
                chassisDynamicsCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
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
                    onOpenConnection()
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
        }
    }

    private var primaryGaugesCard: some View {
        let rpm = val("ecm_rpm") ?? 0
        let speed = val("ecm_speed") ?? 0
        let load = val("ecm_engine_load") ?? 0
        let pedal = val("ecm_pedal_pos") ?? 0

        return RSCard {
            SectionHeaderRow(
                title: "SÜRÜŞ KOKPİTİ",
                icon: "gauge.with.dots.needle.67percent",
                trailingText: String(format: "Yük %%%.0f · Gaz %%%.0f", load, pedal)
            )

            HStack(spacing: 10) {
                ArcGaugeView(
                    title: "DEVİR",
                    value: rpm,
                    minValue: 0,
                    maxValue: 5500,
                    unit: "RPM",
                    formattedValue: val("ecm_rpm") != nil ? String(format: "%.0f", rpm) : "—",
                    accent: RSTheme.rsYellow,
                    redlineFraction: 4500.0 / 5500.0
                )

                VStack(spacing: 6) {
                    Text("VİTES")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(RSTheme.textMuted)
                    Text(gearText)
                        .font(.system(size: 38, weight: .black, design: .rounded))
                        .foregroundColor(gearText == "R" ? RSTheme.warnOrange : RSTheme.rsYellow)
                        .frame(width: 58, height: 58)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(RSTheme.bgElevated)
                        )
                    if let slope = val("ecm_slope_pct") {
                        Text(String(format: "Eğim %+.0f%%", slope))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(RSTheme.textSecondary)
                    }
                }

                ArcGaugeView(
                    title: "HIZ",
                    value: speed,
                    minValue: 0,
                    maxValue: 200,
                    unit: "km/h",
                    formattedValue: val("ecm_speed") != nil ? String(format: "%.0f", speed) : "—",
                    accent: RSTheme.accentBlue
                )
            }
        }
    }

    private var boostAndFuelCard: some View {
        let relBoost = store.analysis.relativeBoostBar
        let relTarget = store.analysis.boostTargetRelativeBar
        let rail = val("ecm_rail_press")
        let l100 = store.analysis.instantLPer100Km
        let fuelLh = val("ecm_fuel_rate")
        let tankL = val("cluster_fuel_l2")

        return RSCard {
            SectionHeaderRow(title: "TURBO & ENJEKSİYON", icon: "wind")

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Relatif Turbo Basıncı")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(RSTheme.textSecondary)
                    Spacer()
                    Text(relBoost.map { String(format: "%+.2f bar", $0) } ?? "—")
                        .font(.headline.weight(.bold).monospacedDigit())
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
                                .frame(width: 2, height: 14)
                                .offset(x: geo.size.width * tgtFrac)
                        }
                    }
                }
                .frame(height: 10)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(
                    title: "RAIL BASINCI",
                    valueText: rail.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "bar",
                    accent: RSTheme.accentBlue
                )
                MetricTile(
                    title: "ANLIK TÜKETİM",
                    valueText: l100.map { String(format: "%.1f", $0) } ?? (fuelLh.map { String(format: "%.2f", $0) } ?? "—"),
                    unit: l100 != nil ? "L/100" : "L/h",
                    accent: RSTheme.okGreen,
                    subtitle: fuelLh.map { String(format: "%.2f L/saat", $0) }
                )
                MetricTile(
                    title: "DEPO (L2)",
                    valueText: tankL.map { String(format: "%.1f", $0) } ?? "—",
                    unit: "L",
                    accent: (tankL ?? 20) < 7 ? RSTheme.warnOrange : .white
                )
            }
        }
    }

    private var thermalStripCard: some View {
        let coolant = val("ecm_coolant_temp")
        let oil = val("ecm_oil_temp")
        let intake = val("ecm_intake_temp")
        let ambient = val("cluster_ambient_temp")

        return RSCard {
            SectionHeaderRow(title: "SICAKLIKLAR", icon: "thermometer.medium")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(
                    title: "HARARET",
                    valueText: coolant.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: (coolant ?? 80) > 100 ? RSTheme.dangerRed : RSTheme.okGreen
                )
                MetricTile(
                    title: "YAĞ °C",
                    valueText: oil.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: (oil ?? 90) > 120 ? RSTheme.warnOrange : RSTheme.rsYellow
                )
                MetricTile(
                    title: "EMME",
                    valueText: intake.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: RSTheme.accentBlue
                )
                MetricTile(
                    title: "DIŞ HAVA",
                    valueText: ambient.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C"
                )
            }
        }
    }

    private var chassisDynamicsCard: some View {
        let latG = val("abs_lat_g") ?? 0
        let longMS2 = val("abs_long_g") ?? 0
        let steer = val("abs_steer_angle")
        let epsTq = val("eps_torque")
        let brakeBar = val("abs_brake_bar")

        return RSCard {
            SectionHeaderRow(title: "ŞASİ & DİNAMİK (ABS/EPS)", icon: "steeringwheel")
            HStack(spacing: 14) {
                VStack(spacing: 4) {
                    GForceRadarView(latG: latG, longMS2: longMS2)
                        .frame(width: 96, height: 96)
                    Text(String(format: "Lat %+.2fg", latG))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(RSTheme.textSecondary)
                }

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        MetricTile(
                            title: "DİREKSİYON",
                            valueText: steer.map { String(format: "%+.0f", $0) } ?? "—",
                            unit: "°"
                        )
                        MetricTile(
                            title: "EPS TORK",
                            valueText: epsTq.map { String(format: "%+.1f", $0) } ?? "—",
                            unit: "Nm"
                        )
                    }
                    HStack(spacing: 8) {
                        MetricTile(
                            title: "FREN BASINCI",
                            valueText: brakeBar.map { String(format: "%.0f", $0) } ?? "—",
                            unit: "bar",
                            accent: (brakeBar ?? 0) > 5 ? RSTheme.dangerRed : .white
                        )
                        MetricTile(
                            title: "HIZ FARKI (4x)",
                            valueText: store.analysis.wheelSpeedSpreadKmh.map { String(format: "%.1f", $0) } ?? "—",
                            unit: "km/h"
                        )
                    }
                }
            }
        }
    }
}
