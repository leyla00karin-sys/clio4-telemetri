import Charts
import SwiftUI

struct ChartsAndTripsView: View {
    @ObservedObject var store: TelemetryStore
    @State private var selectedPreset: ChartPreset = .turboRail
    @State private var selectedTripForDetail: TripSession?

    enum ChartPreset: String, CaseIterable, Identifiable {
        case turboRail = "Turbo & Rail"
        case dpfExhaust = "DPF & Egzoz"
        case batteryCharge = "Akü & Şarj"
        case driving = "Devir & Hız"

        var id: String { rawValue }

        var sensorIDs: [String] {
            switch self {
            case .turboRail: return ["ecm_boost_abs", "ecm_boost_target", "ecm_rail_press"]
            case .dpfExhaust: return ["ecm_dpf_temp", "ecm_dpf_soot", "ecm_dpf_diff_press"]
            case .batteryCharge: return ["ecm_batt_voltage", "ecm_batt_current", "ecm_alt_load"]
            case .driving: return ["ecm_rpm", "ecm_speed", "ecm_pedal_pos"]
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                liveChartCard
                recordingControlCard
                savedTripsCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(RSTheme.bgPrimary)
        .onChange(of: selectedPreset) { preset in
            store.selectedChartSensorIDs = preset.sensorIDs
        }
        .sheet(item: $selectedTripForDetail) { trip in
            TripDetailSheet(trip: trip, recorder: store.tripRecorder)
        }
    }

    private var liveChartCard: some View {
        RSCard {
            SectionHeaderRow(title: "CANLI ÇOKLU GRAFİK", icon: "chart.xyaxis.line")

            Picker("Grafik Grubu", selection: $selectedPreset) {
                ForEach(ChartPreset.allCases) { p in
                    Text(p.rawValue).tag(p)
                }
            }
            .pickerStyle(.segmented)

            let activeIDs = store.selectedChartSensorIDs
            let hasPoints = activeIDs.contains { !(store.history[$0]?.isEmpty ?? true) }

            if !hasPoints {
                Text("Canlı grafik verisi bekleniyor (Demo veya OBD bağlantısı başlatın).")
                    .font(.caption)
                    .foregroundColor(RSTheme.textSecondary)
                    .padding(.vertical, 24)
            } else {
                ForEach(activeIDs, id: \.self) { sensorID in
                    if let sensor = SensorCatalog.sensor(id: sensorID) {
                        let pts = store.history[sensorID] ?? []
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(sensor.shortName)
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                Spacer()
                                if let latest = store.readings[sensorID]?.value {
                                    Text("\(sensor.formatValue(latest)) \(sensor.unit)")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundColor(sensor.ecu.accentColor)
                                }
                            }
                            Chart(pts) { pt in
                                LineMark(
                                    x: .value("Zaman", pt.timestamp),
                                    y: .value(sensor.shortName, pt.value)
                                )
                                .foregroundStyle(sensor.ecu.accentColor)
                                .interpolationMethod(.catmullRom)
                            }
                            .frame(height: 82)
                            .chartXAxis(.hidden)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
                    }
                }
            }
        }
    }

    private var recordingControlCard: some View {
        RSCard {
            SectionHeaderRow(
                title: "SÜRÜŞ KAYDI (TELEMETRİ LOG)",
                icon: "record.circle",
                accent: store.tripRecorder.isRecording ? RSTheme.dangerRed : RSTheme.rsYellow
            )

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.tripRecorder.isRecording ? "Kayıt Devam Ediyor (1 Hz)" : "Yeni Sürüş Kaydı")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Text(store.tripRecorder.isRecording
                         ? "Örnek: \(store.tripRecorder.sampleCount) · Süre: \(Int(store.tripRecorder.elapsedSeconds)) sn"
                         : "Kaydedilen tüm sensörler CSV ve JSON olarak dışa aktarılabilir.")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
                Spacer()
                Button {
                    store.toggleRecording()
                } label: {
                    Text(store.tripRecorder.isRecording ? "Durdur" : "Başlat")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(store.tripRecorder.isRecording ? RSTheme.dangerRed : RSTheme.rsYellow)
                        .foregroundColor(store.tripRecorder.isRecording ? .white : .black)
                        .cornerRadius(10)
                }
                .disabled(!store.connectionState.isConnected && !store.tripRecorder.isRecording)
            }
        }
    }

    private var savedTripsCard: some View {
        RSCard {
            SectionHeaderRow(
                title: "KAYITLI SÜRÜŞLER",
                icon: "folder.fill",
                trailingText: "\(store.tripRecorder.savedTrips.count) kayıt"
            )

            if store.tripRecorder.savedTrips.isEmpty {
                Text("Henüz kaydedilmiş sürüş yok.")
                    .font(.caption)
                    .foregroundColor(RSTheme.textSecondary)
            } else {
                ForEach(store.tripRecorder.savedTrips) { trip in
                    Button {
                        selectedTripForDetail = trip
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(trip.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                Text(String(
                                    format: "Süre: %@ · Max: %.0f km/h · Max Turbo: %+.2f bar",
                                    trip.formattedDuration,
                                    trip.summary.maxSpeedKmh,
                                    trip.summary.maxBoostRelativeBar
                                ))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(RSTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(RSTheme.textMuted)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
                    }
                }
            }
        }
    }
}

private struct TripDetailSheet: View {
    let trip: TripSession
    @ObservedObject var recorder: TripRecorder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    RSCard {
                        SectionHeaderRow(title: "SÜRÜŞ ÖZETİ", icon: "flag.checkered")
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            MetricTile(title: "SÜRE", valueText: trip.formattedDuration, unit: "")
                            MetricTile(title: "MAX HIZ", valueText: String(format: "%.0f", trip.summary.maxSpeedKmh), unit: "km/h")
                            MetricTile(title: "ORT HIZ", valueText: String(format: "%.0f", trip.summary.avgSpeedKmh), unit: "km/h")
                            MetricTile(title: "MAX DEVİR", valueText: String(format: "%.0f", trip.summary.maxRPM), unit: "rpm")
                            MetricTile(title: "MAX TURBO", valueText: String(format: "%+.2f", trip.summary.maxBoostRelativeBar), unit: "bar")
                            MetricTile(title: "YAKIT", valueText: String(format: "%.2f", trip.summary.estimatedFuelLiters), unit: "L")
                        }
                    }

                    RSCard {
                        SectionHeaderRow(title: "DIŞA AKTAR", icon: "square.and.arrow.up")
                        if let csvURL = recorder.exportCSVFile(for: trip) {
                            ShareLink(item: csvURL) {
                                Label("CSV Olarak Paylaş / Kaydet", systemImage: "tablecells")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(RSTheme.rsYellow)
                                    .foregroundColor(.black)
                                    .cornerRadius(10)
                            }
                        }
                        if let jsonURL = recorder.exportJSONFile(for: trip) {
                            ShareLink(item: jsonURL) {
                                Label("JSON Olarak Paylaş / Kaydet", systemImage: "curlybraces")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(RSTheme.bgElevated)
                                    .foregroundColor(.white)
                                    .cornerRadius(10)
                            }
                        }

                        Button(role: .destructive) {
                            recorder.deleteTrip(trip)
                            dismiss()
                        } label: {
                            Label("Sürüş Kaydını Sil", systemImage: "trash")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(14)
            }
            .background(RSTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle(trip.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
