import Charts
import SwiftUI

struct SensorsCatalogView: View {
    @ObservedObject var store: TelemetryStore
    @State private var searchText: String = ""
    @State private var selectedECU: ECUModule? = nil
    @State private var inspectedSensor: SensorDefinition?

    private var filteredSensors: [SensorDefinition] {
        SensorCatalog.allSensors.filter { s in
            if let ecu = selectedECU, s.ecu != ecu {
                return false
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return s.name.lowercased().contains(q)
                || s.shortName.lowercased().contains(q)
                || s.modeAndPID.lowercased().contains(q)
                || s.ecu.shortName.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchAndFilterBar

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(filteredSensors) { sensor in
                        SensorCatalogRow(
                            sensor: sensor,
                            reading: store.readings[sensor.id]
                        )
                        .onTapGesture {
                            inspectedSensor = sensor
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(RSTheme.bgPrimary)
        .onChange(of: inspectedSensor) { newSensor in
            store.watchedSensorID = newSensor?.id
        }
        .sheet(item: $inspectedSensor) { sensor in
            SensorInspectorSheet(sensor: sensor, store: store)
        }
    }

    private var searchAndFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(RSTheme.textMuted)
                TextField("Sensör, PID veya ECU ara (\(SensorCatalog.allSensors.count) sensör)...", text: $searchText)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(RSTheme.textMuted)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(RSTheme.bgCard))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ecuChip(title: "Tümü (\(SensorCatalog.allSensors.count))", isSelected: selectedECU == nil) {
                        selectedECU = nil
                    }
                    ForEach(ECUModule.allCases) { ecu in
                        let count = SensorCatalog.sensors(for: ecu).count
                        if count > 0 {
                            ecuChip(title: "\(ecu.shortName) (\(count))", isSelected: selectedECU == ecu) {
                                selectedECU = ecu
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RSTheme.bgPrimary)
    }

    private func ecuChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundColor(isSelected ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(isSelected ? RSTheme.rsYellow : RSTheme.bgCard))
                .overlay(Capsule().strokeBorder(RSTheme.borderSubtle, lineWidth: 1))
        }
    }
}

private struct SensorCatalogRow: View {
    let sensor: SensorDefinition
    let reading: SensorReading?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sensor.name)
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(sensor.ecu.txHeader)
                        .font(.caption2.weight(.bold).monospaced())
                        .foregroundColor(sensor.ecu.accentColor)
                    Text(sensor.modeAndPID)
                        .font(.caption2.monospaced())
                        .foregroundColor(RSTheme.textMuted)
                    Text("·")
                        .foregroundColor(RSTheme.textMuted)
                    Text(sensor.sourceTag.rawValue)
                        .font(.caption2)
                        .foregroundColor(RSTheme.textMuted)
                        .lineLimit(1)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                if let r = reading {
                    Text("\(sensor.formatValue(r.value)) \(sensor.unit)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundColor(RSTheme.rsYellow)
                } else {
                    Text("—")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(RSTheme.textMuted)
                }
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12).fill(RSTheme.bgCard))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(RSTheme.borderSubtle, lineWidth: 1))
    }
}

private struct SensorInspectorSheet: View {
    let sensor: SensorDefinition
    @ObservedObject var store: TelemetryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let reading = store.readings[sensor.id]
        let points = store.history[sensor.id] ?? []

        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    RSCard {
                        SectionHeaderRow(title: sensor.ecu.displayNameTR, icon: sensor.ecu.symbolName, accent: sensor.ecu.accentColor)
                        HStack(alignment: .lastTextBaseline, spacing: 6) {
                            Text(reading.map { sensor.formatValue($0.value) } ?? "—")
                                .font(.system(size: 44, weight: .black, design: .rounded).monospacedDigit())
                                .foregroundColor(RSTheme.rsYellow)
                            Text(sensor.unit)
                                .font(.title3.weight(.bold))
                                .foregroundColor(RSTheme.textSecondary)
                        }
                        if let raw = reading?.rawBytes {
                            let hexStr = raw.map { String(format: "%02X", $0) }.joined(separator: " ")
                            Text("Ham Payload: \(hexStr)")
                                .font(.caption2.monospaced())
                                .foregroundColor(RSTheme.textMuted)
                        }
                    }

                    RSCard {
                        SectionHeaderRow(title: "CANLI TREND", icon: "waveform.path.ecg")
                        if points.count < 2 {
                            Text("Sensör canlı olarak izleniyor, grafik için veri birikiyor...")
                                .font(.caption)
                                .foregroundColor(RSTheme.textSecondary)
                                .padding(.vertical, 24)
                        } else {
                            Chart(points) { pt in
                                AreaMark(
                                    x: .value("Zaman", pt.timestamp),
                                    y: .value(sensor.shortName, pt.value)
                                )
                                .foregroundStyle(sensor.ecu.accentColor.opacity(0.2))
                                LineMark(
                                    x: .value("Zaman", pt.timestamp),
                                    y: .value(sensor.shortName, pt.value)
                                )
                                .foregroundStyle(sensor.ecu.accentColor)
                            }
                            .frame(height: 170)
                            .chartXAxis(.hidden)
                        }
                    }

                    RSCard {
                        SectionHeaderRow(title: "TEKNİK TANIM", icon: "cpu")
                        detailRow("TX / RX", "\(sensor.ecu.txHeader) / \(sensor.ecu.rxHeader)")
                        detailRow("Mode & PID", sensor.modeAndPID)
                        detailRow("Formül", sensor.equation)
                        detailRow("Aralık", "\(sensor.minValue) .. \(sensor.maxValue) \(sensor.unit)")
                        detailRow("Flow Control", sensor.requiresFlowControl ? "Aktif (ATFCSH/ATFCSM1)" : "Standart")
                    }
                }
                .padding(14)
            }
            .background(RSTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle(sensor.shortName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            store.watchedSensorID = sensor.id
        }
        .onDisappear {
            if store.watchedSensorID == sensor.id {
                store.watchedSensorID = nil
            }
        }
    }

    private func detailRow(_ key: String, _ val: String) -> some View {
        HStack {
            Text(key)
                .font(.caption)
                .foregroundColor(RSTheme.textSecondary)
            Spacer()
            Text(val)
                .font(.caption.monospaced())
                .foregroundColor(.white)
        }
    }
}
