import SwiftUI

struct ConnectionSheetView: View {
    @ObservedObject var store: TelemetryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showConsole: Bool = false
    @State private var apiKeyInput: String = ""
    @State private var apiKeyFeedback: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    currentStatusCard
                    bleScannerCard
                    miBandCard
                    demoModeCard
                    preferencesCard
                    consoleCard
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

            if store.connectionState.isConnected && store.pollCycleMs > 0 {
                pollingMetricsRow
            }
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
                    if store.bleTransport.isScanning {
                        store.bleTransport.stopScan()
                    } else {
                        store.bleTransport.startScan()
                    }
                } label: {
                    Label(
                        store.bleTransport.isScanning ? "Taramayı Durdur" : "BLE Adaptör Tara",
                        systemImage: store.bleTransport.isScanning ? "stop.circle.fill" : "magnifyingglass"
                    )
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RSTheme.rsYellow)
                    .foregroundColor(.black)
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

    private var miBandCard: some View {
        let isStreamingNow = store.miBandBridge.isLiveStreamEnabled && store.connectionState.isConnected
        let statusText: String = isStreamingNow ? "YAYINDA" : (store.miBandBridge.isLiveStreamEnabled ? "HAZIR" : "KAPALI")
        let statusColor: Color = isStreamingNow ? RSTheme.okGreen : (store.miBandBridge.isLiveStreamEnabled ? RSTheme.rsYellow : RSTheme.textMuted)

        return RSCard {
            HStack {
                SectionHeaderRow(
                    title: "Mİ BAND 6 CEP MODU",
                    icon: "applewatch.radiowaves.left.and.right",
                    accent: RSTheme.accentBlue
                )
                StatusPill(text: statusText, color: statusColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("BİLEKLİK EKRANI ÖNİZLEME")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(RSTheme.textMuted)
                Text(store.miBandBridge.lastPushedTitle)
                    .font(.system(size: 16, weight: .heavy, design: .monospaced))
                    .foregroundColor(RSTheme.rsYellow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(store.miBandBridge.lastPushedArtist)
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(RSTheme.bgPrimary))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(RSTheme.borderSubtle, lineWidth: 1))

            Picker(
                "Bileklik Sayfası",
                selection: Binding(
                    get: { store.miBandBridge.currentPage },
                    set: { store.miBandBridge.selectPage($0) }
                )
            ) {
                ForEach(MiBandDisplayPage.allCases) { page in
                    Text(page.title).tag(page)
                }
            }
            .pickerStyle(.segmented)

            VStack(spacing: 10) {
                Toggle(
                    isOn: Binding(
                        get: { store.miBandBridge.isLiveStreamEnabled },
                        set: { store.setMiBandLiveStreamEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Canlı Bileklik Akışı (Müzik Ekranı)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Text("iPhone cebinizde kilitliyken Hararet, DPF ve Turbo sıcaklıklarını sessiz medya yayınıyla Mi Band 6 Müzik ekranına gönderir. Bileklikteki İleri/Geri tuşları sayfayı değiştirir, Oynat anlık özet atar. (Spotify ile çakışır)")
                            .font(.caption2)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                }
                .tint(RSTheme.okGreen)

                Toggle(
                    isOn: Binding(
                        get: { store.miBandBridge.isPocketPollingOnlyInBackground },
                        set: { store.miBandBridge.isPocketPollingOnlyInBackground = $0 }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Kilitli Ekranda Pil Tasarrufu (Cep Modu)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Text("Ekran kapalıyken yalnızca bileklik için gereken ECM sensörlerini düşük hızda okur.")
                            .font(.caption2)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                }
                .tint(RSTheme.rsYellow)

                Toggle(
                    isOn: Binding(
                        get: { store.miBandBridge.isThresholdAlertsEnabled },
                        set: { store.miBandBridge.isThresholdAlertsEnabled = $0 }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Kritik Sıcaklık Uyarıları (ANCS)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Text("Hararet ≥100°C, DPF ≥600°C, Turbo ≥780°C olunca bilekliği titretir (müzik çalarken de çalışır).")
                            .font(.caption2)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                }
                .tint(RSTheme.rsYellow)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Periyodik Özet Bildirimi")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(RSTheme.textSecondary)
                Picker(
                    "Periyodik Özet Bildirimi",
                    selection: Binding(
                        get: { store.miBandBridge.periodicSummaryMinutes },
                        set: { store.miBandBridge.periodicSummaryMinutes = $0 }
                    )
                ) {
                    Text("Kapalı").tag(0)
                    Text("1 dk").tag(1)
                    Text("2 dk").tag(2)
                    Text("5 dk").tag(5)
                }
                .pickerStyle(.segmented)
            }

            Button {
                store.miBandBridge.sendOnDemandSummaryNotification()
            } label: {
                Label("Bilekliğe Test Özeti Gönder", systemImage: "bell.badge.fill")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(RSTheme.bgElevated)
                    .foregroundColor(RSTheme.accentBlue)
                    .cornerRadius(10)
            }

            if let errorText = store.miBandBridge.lastErrorText {
                Text(errorText)
                    .font(.caption2)
                    .foregroundColor(RSTheme.dangerRed)
            }

            Text("Zepp Life / Mi Fitness → Uygulama Uyarıları altından 'Clio4 Telemetri'yi açın; Vgate bağlanınca iPhone'u kilitleyip cebinize koyabilirsiniz.")
                .font(.caption2)
                .foregroundColor(RSTheme.textMuted)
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
}
