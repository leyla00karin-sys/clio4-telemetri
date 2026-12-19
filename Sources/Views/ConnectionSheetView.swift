import SwiftUI

struct ConnectionSheetView: View {
    @ObservedObject var store: TelemetryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showConsole: Bool = false
    @State private var apiKeyInput: String = ""
    @State private var apiKeyFeedback: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    currentStatusCard
                    bleScannerCard
                    demoModeCard
                    preferencesCard
                    consoleCard
                    developerSignatureCard
                }
                .padding(14)
            }
            .background(RSTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("Bağlantı & Ayarlar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var currentStatusCard: some View {
        RSCard {
            SectionHeaderRow(title: "AKTİF DURUM", icon: "dot.radiowaves.left.and.right")
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.connectionState.badgeText)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Text(store.bleTransport.bluetoothStateText)
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
                Spacer()
                if store.connectionState.isConnected {
                    Button("Bağlantıyı Kes") {
                        Task {
                            await store.disconnect()
                            dismiss()
                        }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RSTheme.dangerRed.opacity(0.2))
                    .foregroundColor(RSTheme.dangerRed)
                    .cornerRadius(8)
                }
            }

            Divider().background(RSTheme.borderSubtle)

            VStack(spacing: 5) {
                statusKeyValueRow(
                    title: "ELM Bağlantısı",
                    value: store.isELMConnected ? "Bağlandı" : "Bağlı Değil",
                    valueColor: store.isELMConnected ? RSTheme.okGreen : RSTheme.textMuted
                )
                statusKeyValueRow(
                    title: "ECU Bağlantısı",
                    value: store.isECUConnected ? "Bağlandı" : (store.isELMConnected ? "Bekleniyor..." : "Bağlı Değil"),
                    valueColor: store.isECUConnected ? RSTheme.okGreen : (store.isELMConnected ? RSTheme.rsYellow : RSTheme.textMuted)
                )

                if store.connectionState.isConnected {
                    statusKeyValueRow(
                        title: "OBD2 Protokol",
                        value: "ISO 15765-4 CAN (11 bit, 500 kbaud)",
                        valueColor: RSTheme.textSecondary
                    )
                    if let summary = store.quickECMSummary {
                        statusKeyValueRow(title: "ECU İsmi", value: summary.ecuName, valueColor: .white)
                        if let vin = summary.vin, !vin.isEmpty {
                            statusKeyValueRow(title: "VIN", value: vin, valueColor: RSTheme.rsYellow, monospaced: true)
                        }
                        if let cal = summary.calibrationID, !cal.isEmpty {
                            statusKeyValueRow(title: "Kalibrasyon ID", value: cal, valueColor: RSTheme.accentBlue, monospaced: true)
                        }
                    }
                }
            }

            if store.connectionState.isConnected && store.pollCycleMs > 0 {
                pollingMetricsRow
            }
        }
    }

    private func statusKeyValueRow(
        title: String,
        value: String,
        valueColor: Color,
        monospaced: Bool = false
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(RSTheme.textMuted)
            Spacer()
            Text(value)
                .font(monospaced ? .caption2.weight(.bold).monospaced() : .caption2.weight(.bold))
                .foregroundColor(valueColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
        }
    }

    private var pollingMetricsRow: some View {
        let hz = 1000.0 / Double(max(1, store.pollCycleMs))
        return HStack(spacing: 12) {
            Label(String(format: "%d ms (%.1f Hz)", store.pollCycleMs, hz), systemImage: "speedometer")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundColor(RSTheme.okGreen)
            if store.skippedECUCount > 0 {
                Label("\(store.skippedECUCount) modül beklemede", systemImage: "pause.circle")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(RSTheme.textMuted)
            }
            Spacer()
        }
    }

    private var bleScannerCard: some View {
        RSCard {
            SectionHeaderRow(
                title: "VGATE ICAR PRO 2S (BLE)",
                icon: "antenna.radiowaves.left.and.right",
                trailingText: store.bleTransport.isScanning ? "Taranıyor..." : nil
            )

            Text("Not: iPhone Bluetooth Ayarları'ndan eşleştirmeyin; Vgate BLE adaptörü doğrudan uygulama içinden bağlanır (genelde 'IOS-Vlink' adıyla görünür).")
                .font(.caption2)
                .foregroundColor(RSTheme.textSecondary)

            HStack(spacing: 10) {
                Button {
                    store.connectToPreferredBLEDevice()
                    dismiss()
                } label: {
                    Label("IOS-Vlink'e Bağlan", systemImage: "bolt.car.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RSTheme.rsYellow)
                        .foregroundColor(.black)
                        .cornerRadius(10)
                }

                Button {
                    if store.bleTransport.isScanning {
                        store.bleTransport.stopScan()
                    } else {
                        store.bleTransport.startScan()
                    }
                } label: {
                    Label(
                        store.bleTransport.isScanning ? "Durdur" : "Manuel Tara",
                        systemImage: store.bleTransport.isScanning ? "stop.circle.fill" : "magnifyingglass"
                    )
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RSTheme.bgElevated)
                    .foregroundColor(.white)
                    .cornerRadius(10)
                }
            }

            if !store.bleTransport.discoveredDevices.isEmpty {
                ForEach(store.bleTransport.discoveredDevices) { device in
                    Button {
                        store.connectToBLEDevice(device)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: device.isLikelyOBD ? "bolt.car.fill" : "wave.3.right")
                                .foregroundColor(device.isLikelyOBD ? RSTheme.rsYellow : RSTheme.textSecondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                Text("Sinyal: \(device.rssi) dBm")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(RSTheme.textMuted)
                            }
                            Spacer()
                            Text("Bağlan")
                                .font(.caption.weight(.bold))
                                .foregroundColor(RSTheme.rsYellow)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
                    }
                }
            }
        }
    }

    private var demoModeCard: some View {
        RSCard {
            SectionHeaderRow(title: "DEMO / SİMÜLASYON MODU", icon: "play.rectangle.fill", accent: RSTheme.accentBlue)

            ForEach(DemoScenario.allCases) { scenario in
                Button {
                    store.startDemoMode(scenario: scenario)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(scenario.rawValue)
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white)
                            Text(scenario.subtitleTR)
                                .font(.caption2)
                                .foregroundColor(RSTheme.textSecondary)
                        }
                        Spacer()
                        if store.connectionState == .connectedDemo(scenario) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(RSTheme.accentBlue)
                        } else {
                            Text("Başlat")
                                .font(.caption.weight(.bold))
                                .foregroundColor(RSTheme.accentBlue)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
                }
            }
        }
    }

    private var preferencesCard: some View {
        RSCard {
            SectionHeaderRow(title: "TELEMETRİ AYARLARI", icon: "gearshape.fill")

            VStack(alignment: .leading, spacing: 6) {
                Text("Okuma Hızı")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(RSTheme.textSecondary)
                Picker("Okuma Hızı", selection: $store.pollingSpeed) {
                    ForEach(PollingSpeed.allCases) { spd in
                        Text(spd.rawValue).tag(spd)
                    }
                }
                .pickerStyle(.segmented)
            }

            Toggle(isOn: $store.udsMultiDIDOptimizationEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("UDS $22 Çoklu-PID Hızlandırma")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                    Text("Car Scanner Pro seviye 4 modu: Aynı beyindeki 3 sensörü tek CAN çerçevesinde birleştirir, desteklenmezse otomatik tekli okumaya düşer.")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
            }
            .tint(RSTheme.okGreen)

            Toggle(isOn: $store.keepScreenAwake) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bağlıyken Ekranı Açık Tut")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                    Text("Sürüş sırasında iPhone ekranının kapanmasını engeller.")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
            }
            .tint(RSTheme.rsYellow)

            Toggle(isOn: $store.autoRecordOnBLEConnect) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Araca Bağlanınca Otomatik Kaydet")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                    Text("BLE bağlantısı kurulunca sürüş kaydını otomatik başlatır; bağlantı kesilince kaydedip karneyi açar.")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
            }
            .tint(RSTheme.rsYellow)

            Divider().background(RSTheme.borderSubtle)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Motorin Litre Fiyatı")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                    Text("Sürüş sonu maliyet karnesi için kullanılır.")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
                Spacer()
                Stepper(
                    String(format: "%.2f ₺/L", store.fuelPricePerLiterTRY),
                    value: $store.fuelPricePerLiterTRY,
                    in: 1.0...200.0,
                    step: 0.50
                )
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundColor(RSTheme.rsYellow)
                .fixedSize()
            }

            Divider().background(RSTheme.borderSubtle)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Gemini AI Anahtarı (Opsiyonel)")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                    Spacer()
                    StatusPill(
                        text: store.hasGeminiAPIKey ? "Kayıtlı (Keychain)" : "Eklenmedi",
                        color: store.hasGeminiAPIKey ? RSTheme.okGreen : RSTheme.textMuted
                    )
                }
                Text("İsteğe bağlı: Google AI Studio API anahtarı eklerseniz sürüş sonunda tek dokunuşla bulut AI yorumu alabilirsiniz; anahtarsız da yerleşik K9K 628 AI ve kopyalanabilir prompt çalışır.")
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)

                HStack(spacing: 8) {
                    SecureField("AIza... API Anahtarı", text: $apiKeyInput)
                        .textFieldStyle(.plain)
                        .font(.caption.monospaced())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(RSTheme.bgElevated))

                    Button("Kaydet") {
                        if store.saveGeminiAPIKey(apiKeyInput) {
                            apiKeyInput = ""
                            apiKeyFeedback = "Anahtar Keychain'e güvenle kaydedildi."
                        } else {
                            apiKeyFeedback = "Geçerli bir API anahtarı girin."
                        }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RSTheme.rsYellow)
                    .foregroundColor(.black)
                    .cornerRadius(8)

                    if store.hasGeminiAPIKey {
                        Button("Sil") {
                            store.clearGeminiAPIKey()
                            apiKeyFeedback = "Kayıtlı anahtar silindi."
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RSTheme.dangerRed.opacity(0.2))
                        .foregroundColor(RSTheme.dangerRed)
                        .cornerRadius(8)
                    }
                }
                if let apiKeyFeedback {
                    Text(apiKeyFeedback)
                        .font(.caption2)
                        .foregroundColor(RSTheme.accentBlue)
                }
            }
        }
    }

    private var consoleCard: some View {
        RSCard {
            Button {
                showConsole.toggle()
                store.refreshLogs()
            } label: {
                SectionHeaderRow(
                    title: "CANLI OBD TX/RX KONSOLU",
                    icon: "terminal.fill",
                    trailingText: showConsole ? "Gizle" : "Göster"
                )
            }

            if showConsole {
                if store.obdLogs.isEmpty {
                    Text("Henüz OBD trafiği yok.")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textMuted)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.obdLogs.suffix(30).reversed()) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(entry.direction)
                                    .font(.caption2.weight(.bold).monospaced())
                                    .foregroundColor(entry.direction == "TX" ? RSTheme.rsYellow : (entry.direction == "BLOCKED" ? RSTheme.dangerRed : RSTheme.accentBlue))
                                    .frame(width: 48, alignment: .leading)
                                Text(entry.message)
                                    .font(.caption2.monospaced())
                                    .foregroundColor(RSTheme.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(RSTheme.bgPrimary))
                }
            }
        }
    }

    private var developerSignatureCard: some View {
        RSCard {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(RSTheme.rsYellow.opacity(0.16))
                        .frame(width: 42, height: 42)
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title3)
                        .foregroundColor(RSTheme.rsYellow)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Designed & Engineered by Tolga Şahin")
                        .font(.footnote.weight(.heavy))
                        .foregroundColor(RSTheme.rsYellow)
                    Text("Clio IV Ph2 1.5 dCi (K9K 628 · EDC17C84) Özel UDS/ISO-TP Telemetri Sistemi")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
