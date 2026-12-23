import SwiftUI

struct DPFServiceRegenSheet: View {
    @ObservedObject var store: TelemetryStore

    @State private var checkOutdoorSurface: Bool = false
    @State private var checkConsumersAndOil: Bool = false
    @State private var checkDurationAndControls: Bool = false
    @State private var isStartConfirmPresented: Bool = false
    @State private var isStopConfirmPresented: Bool = false

    private func val(_ id: String) -> Double? {
        store.readings[id]?.value
    }

    private var allSafetyChecksAccepted: Bool {
        checkOutdoorSurface && checkConsumersAndOil && checkDurationAndControls
    }

    private var formattedElapsed: String {
        let s = store.dpfServiceElapsedSeconds
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let err = store.dpfServiceErrorBanner {
                        errorBannerCard(message: err)
                    }

                    switch store.dpfWizardStage {
                    case .safetyChecklist:
                        safetyChecklistContent
                    case .preFlightCheck:
                        preFlightContent(isStarting: false)
                    case .starting:
                        preFlightContent(isStarting: true)
                    case .running:
                        liveRegenContent(isStopping: false)
                    case .stopping:
                        liveRegenContent(isStopping: true)
                    case .completedSuccess(let msg):
                        terminalResultContent(
                            title: "DPF REJENERASYONU BAŞARILI",
                            message: msg,
                            icon: "checkmark.seal.fill",
                            accent: RSTheme.okGreen
                        )
                    case .completedFailure(let msg):
                        terminalResultContent(
                            title: "REJENERASYON SONLANDIRILDI",
                            message: msg,
                            icon: "exclamationmark.triangle.fill",
                            accent: RSTheme.dangerRed
                        )
                    case .stoppedByUser(let msg):
                        terminalResultContent(
                            title: "ACİL DURDURMA UYGULANDI",
                            message: msg,
                            icon: "hand.raised.fill",
                            accent: RSTheme.warnOrange
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(RSTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("DPF Servis Rejen (SC017)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if store.dpfWizardStage.isLockedAgainstDismiss {
                        StatusPill(text: "AKTİF KİLİT", color: RSTheme.warnOrange)
                    } else {
                        Button("Kapat") {
                            store.closeDPFServiceWizard()
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(RSTheme.rsYellow)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(store.dpfWizardStage.isLockedAgainstDismiss)
        .alert("Statik DPF Rejenerasyonu Başlatılsın mı?", isPresented: $isStartConfirmPresented) {
            Button("İptal", role: .cancel) {}
            Button("Başlat (VP266)", role: .destructive) {
                store.triggerStaticDPFRegeneration()
            }
        } message: {
            Text("Motor rölanti devri otomatik olarak ~2500 RPM seviyesine yükselecek ve egzoz sıcaklığı 600°C üzerine çıkacaktır. Araç açık havada ve sabit olmalıdır.")
        }
        .alert("Rejenerasyonu Acil Durdur", isPresented: $isStopConfirmPresented) {
            Button("Devam Et", role: .cancel) {}
            Button("Hemen Durdur (VP267)", role: .destructive) {
                store.emergencyStopStaticDPFRegeneration()
            }
        } message: {
            Text("ECU'ya resmi durdurma komutu (31 02 02 0D 30) gönderilecek.")
        }
    }

    // MARK: - Hata Bandı

    private func errorBannerCard(message: String) -> some View {
        RSCard(padding: 12, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundColor(RSTheme.dangerRed)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Servis Uyarısı")
                        .font(.caption.weight(.bold))
                        .foregroundColor(RSTheme.dangerRed)
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.white)
                }
            }
        }
    }

    // MARK: - Adım 1: Resmi Renault CLIP Güvenlik Onay Listesi

    private var safetyChecklistContent: some View {
        Group {
            RSCard {
                SectionHeaderRow(
                    title: "ADIM 1 / 3 · GÜVENLİK PROSEDÜRÜ",
                    icon: "shield.lefthalf.filled",
                    accent: RSTheme.warnOrange,
                    trailingText: store.connectionState.isDemo ? "DEMO" : "7E0 · EDC17C84"
                )

                Text("Bu işlem Renault CLIP resmi SC017 (Atölye Statik Partikül Filtresi Rejenerasyonu) senaryosudur. Başlamadan önce aşağıdaki güvenlik şartlarının tamamını doğrulayın:")
                    .font(.caption)
                    .foregroundColor(RSTheme.textSecondary)

                VStack(spacing: 8) {
                    safetyToggleRow(
                        isOn: $checkOutdoorSurface,
                        icon: "flame.fill",
                        title: "Açık Hava ve Yanıcı Olmayan Zemin",
                        detail: "Araç kapalı garajda değil; kuru ot, yaprak veya yağlı zemin üzerinde bulunmuyor. Egzoz çevresi tamamen boş."
                    )

                    safetyToggleRow(
                        isOn: $checkConsumersAndOil,
                        icon: "drop.fill",
                        title: "Motor Yağ Seviyesi ve Elektrik Tüketicileri",
                        detail: "Motor yağ çubuğu seviyesi min–max arasında (aşırı yüksek değil). Klima ve tüm elektrik tüketicileri kapatıldı."
                    )

                    safetyToggleRow(
                        isOn: $checkDurationAndControls,
                        icon: "clock.fill",
                        title: "~30 Dakika Sabit İşlem Kuralları",
                        detail: "İşlem en az 30 dk sürebilir. Süreç boyunca araca hareket ettirilmeyecek, fren/gaz pedalına basılmayacak ve OBD adaptörü sökülmeyecek."
                    )
                }
            }

            RSCard(padding: 12, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundColor(RSTheme.accentBlue)
                    Text("Servis Notu")
                        .font(.caption.weight(.bold))
                        .foregroundColor(RSTheme.accentBlue)
                }
                Text("Statik servis rejenerasyonu yoğun post-enjeksiyon kullandığı için yalnızca yolda doğal rejenerasyon tamamlanamadığında uygulanmalıdır. İşlem sonrası yağ seyrelmesi oranını takip edin.")
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)
            }

            Button {
                store.proceedToDPFPreFlight()
            } label: {
                HStack {
                    Image(systemName: "checkmark.shield.fill")
                    Text("Güvenlik Şartlarını Onayla ve İlerle")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(allSafetyChecksAccepted ? RSTheme.rsYellow : RSTheme.bgElevated)
                .foregroundColor(allSafetyChecksAccepted ? .black : RSTheme.textMuted)
                .cornerRadius(12)
            }
            .disabled(!allSafetyChecksAccepted)
        }
    }

    private func safetyToggleRow(isOn: Binding<Bool>, icon: String, title: String, detail: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isOn.wrappedValue ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundColor(isOn.wrappedValue ? RSTheme.okGreen : RSTheme.textMuted)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.caption)
                            .foregroundColor(RSTheme.rsYellow)
                        Text(title)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                    }
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(RSTheme.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isOn.wrappedValue ? RSTheme.okGreen.opacity(0.45) : RSTheme.borderSubtle, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Adım 2: Canlı ECU Ön-Koşul Kontrolü

    private func preFlightContent(isStarting: Bool) -> some View {
        let report = store.dpfPreFlightReport
        let passedCount = report.items.filter(\.isPassed).count

        return Group {
            RSCard {
                SectionHeaderRow(
                    title: "ADIM 2 / 3 · CANLI ECU ÖN-KOŞULLARI",
                    icon: "checklist",
                    accent: report.allPassed ? RSTheme.okGreen : RSTheme.rsYellow,
                    trailingText: "\(passedCount)/\(report.items.count) Hazır"
                )

                if store.isPreparingDPFSession {
                    HStack(spacing: 10) {
                        ProgressView().tint(RSTheme.rsYellow)
                        Text("EDC17C84 Teşhis Oturumu (10 03) açılıyor ve sensörler doğrulanıyor...")
                            .font(.caption)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                    .padding(.vertical, 6)
                }

                VStack(spacing: 8) {
                    ForEach(report.items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.isPassed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(item.isPassed ? RSTheme.okGreen : RSTheme.warnOrange)
                                .font(.body)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                Text(item.detail)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(item.isPassed ? RSTheme.textSecondary : RSTheme.warnOrange)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(RSTheme.bgElevated)
                        )
                    }
                }
            }

            Button {
                isStartConfirmPresented = true
            } label: {
                HStack(spacing: 8) {
                    if isStarting {
                        ProgressView().tint(.black)
                        Text("ECU Rutini Başlatılıyor (31 01 02 0D)...")
                            .font(.subheadline.weight(.bold))
                    } else {
                        Image(systemName: "flame.fill")
                        Text("Servis Rejenerasyonunu Başlat (SC017)")
                            .font(.subheadline.weight(.bold))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background((report.allPassed && !isStarting && !store.isPreparingDPFSession) ? RSTheme.warnOrange : RSTheme.bgElevated)
                .foregroundColor((report.allPassed && !isStarting && !store.isPreparingDPFSession) ? .black : RSTheme.textMuted)
                .cornerRadius(12)
            }
            .disabled(!report.allPassed || isStarting || store.isPreparingDPFSession)
        }
    }

    // MARK: - Adım 3: Canlı İzleme & Acil Durdur

    private func liveRegenContent(isStopping: Bool) -> some View {
        let phase = store.dpfStaticPhase
        let progress = min(100.0, max(0.0, store.dpfStaticProgressPercent ?? 0.0))
        let dpfTemp = val("ecm_dpf_temp")
        let dpfTarget = val("ecm_dpf_temp_target")
        let turbineTemp = val("ecm_turbine_temp")
        let soot = val("ecm_dpf_soot")
        let rpm = val("ecm_rpm")
        let coolant = val("ecm_coolant_temp")
        let altWatts = val("ecm_alt_power_w")

        return Group {
            RSCard {
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "flame.fill")
                            .foregroundColor(RSTheme.warnOrange)
                        Text(phase.titleTR.uppercased())
                            .font(.subheadline.weight(.black))
                            .foregroundColor(.white)
                    }
                    Spacer()
                    Text(formattedElapsed)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundColor(RSTheme.rsYellow)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(RSTheme.bgElevated))
                }

                Text(phase.detailTR)
                    .font(.caption)
                    .foregroundColor(RSTheme.textSecondary)

                phaseStepStrip(activePhase: phase)

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Rejenerasyon İlerleme Seviyesi")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(RSTheme.textSecondary)
                        Spacer()
                        Text(String(format: "%%%.1f", progress))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(RSTheme.rsYellow)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(RSTheme.bgElevated)
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [RSTheme.warnOrange, RSTheme.rsYellow, RSTheme.okGreen],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: geo.size.width * (progress / 100.0))
                        }
                    }
                    .frame(height: 10)
                }
            }

            // Isınma fazında alternatör yükü < 1000 W ise resmi Renault CLIP yük ipucu (SCEN_ECRI_FAP5 AltValueMin = 1000W)
            if phase == .heating, let altW = altWatts, altW < DPFPreFlightReport.minAlternatorLoadWatts {
                RSCard(padding: 11, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.fill")
                            .foregroundColor(RSTheme.rsYellow)
                        Text("CLIP Isınma İpucu (Alternatör < 1000 W)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(RSTheme.rsYellow)
                    }
                    Text("Egzoz ısınması yavaş kalırsa klimayı (AC) açmadan araç içi fanını tam hızda ve uzun farları çalıştırarak motor yükünü destekleyebilirsiniz.")
                        .font(.caption2)
                        .foregroundColor(.white)
                }
            }

            RSCard {
                SectionHeaderRow(
                    title: "CANLI SC017 TELEMETRİSİ",
                    icon: "thermometer.medium",
                    accent: RSTheme.warnOrange,
                    trailingText: "3E 00 KeepAlive Aktif"
                )

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    MetricTile(
                        title: "DPF GİRİŞ °C",
                        valueText: dpfTemp.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "°C",
                        accent: (dpfTemp ?? 0) >= 550 ? RSTheme.warnOrange : .white,
                        subtitle: dpfTarget.map { String(format: "Hedef %.0f °C", $0) }
                    )
                    MetricTile(
                        title: "TÜRBİN GİRİŞ °C",
                        valueText: turbineTemp.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "°C",
                        accent: (turbineTemp ?? 0) >= 600 ? RSTheme.warnOrange : RSTheme.rsYellow
                    )
                    MetricTile(
                        title: "KALAN KURUM",
                        valueText: soot.map { String(format: "%.2f", $0) } ?? "—",
                        unit: "g",
                        accent: (soot ?? 20) <= 6.0 ? RSTheme.okGreen : .white,
                        subtitle: "Sınır: 1.0 – 46.1 g"
                    )
                    MetricTile(
                        title: "MOTOR DEVRİ",
                        valueText: rpm.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "RPM",
                        accent: RSTheme.rsYellow
                    )
                    MetricTile(
                        title: "SOĞUTMA SUYU",
                        valueText: coolant.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "°C",
                        accent: (coolant ?? 80) > 102 ? RSTheme.dangerRed : RSTheme.okGreen
                    )
                    MetricTile(
                        title: "ALTERNATÖR YÜKÜ",
                        valueText: altWatts.map { String(format: "%.0f", $0) } ?? "—",
                        unit: "W",
                        accent: RSTheme.accentBlue,
                        subtitle: "Hedef: 1000–5000 W"
                    )
                }
            }

            RSCard(padding: 12, spacing: 8) {
                Button {
                    isStopConfirmPresented = true
                } label: {
                    HStack(spacing: 8) {
                        if isStopping {
                            ProgressView().tint(.white)
                            Text("Durdurma Komutu Gönderiliyor (VP267)...")
                                .font(.subheadline.weight(.black))
                        } else {
                            Image(systemName: "octagon.fill")
                            Text("ACİL DURDUR (VP267)")
                                .font(.subheadline.weight(.black))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(RSTheme.dangerRed)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }
                .disabled(isStopping)

                Text("Fiziksel Yedek (Renault CLIP 1148): Acil durumda aracın START/STOP marş butonuna 2 kez kısa basarak (< 3 sn) motoru durdurabilir; tekrar çalıştırmadan önce 9 dakika bekleyebilirsiniz. İşlem sürerken frene basmayın ve adaptörü sökmeyin.")
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)
            }
        }
    }

    private func phaseStepStrip(activePhase: DPFStaticRegenPhase) -> some View {
        let steps: [(DPFStaticRegenPhase, String)] = [
            (.waiting, "Bekleme"),
            (.heating, "Isınma"),
            (.regenerating, "Temizleme"),
            (.cooling, "Soğutma")
        ]

        return HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, pair in
                let isCurrent = activePhase == pair.0
                let isDone = activePhase.rawValue > pair.0.rawValue && activePhase.rawValue >= 0
                Text(pair.1)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(isCurrent ? .black : (isDone ? RSTheme.okGreen : RSTheme.textMuted))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isCurrent ? RSTheme.warnOrange : RSTheme.bgElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isDone ? RSTheme.okGreen.opacity(0.45) : Color.clear, lineWidth: 1)
                    )
            }
        }
    }

    // MARK: - Nihai Sonuç Ekranı

    private func terminalResultContent(
        title: String,
        message: String,
        icon: String,
        accent: Color
    ) -> some View {
        let soot = val("ecm_dpf_soot")
        let dpfTemp = val("ecm_dpf_temp")
        let oilDil = val("ecm_oil_dilution")

        return Group {
            RSCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: icon)
                            .font(.title2)
                            .foregroundColor(accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.subheadline.weight(.black))
                                .foregroundColor(accent)
                            Text("Geçen Süre: \(formattedElapsed)")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(RSTheme.textSecondary)
                        }
                    }

                    Text(message)
                        .font(.caption)
                        .foregroundColor(.white)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        MetricTile(
                            title: "GÜNCEL KURUM",
                            valueText: soot.map { String(format: "%.2f", $0) } ?? "—",
                            unit: "g",
                            accent: RSTheme.okGreen,
                            compact: true
                        )
                        MetricTile(
                            title: "EGZOZ °C",
                            valueText: dpfTemp.map { String(format: "%.0f", $0) } ?? "—",
                            unit: "°C",
                            compact: true
                        )
                        MetricTile(
                            title: "YAĞ SEYRELME",
                            valueText: oilDil.map { String(format: "%.2f", $0) } ?? "—",
                            unit: "%",
                            compact: true
                        )
                    }
                }
            }

            Button {
                store.closeDPFServiceWizard()
            } label: {
                Text("Sihirbazı Kapat ve Normal Telemetriye Dön")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(RSTheme.rsYellow)
                    .foregroundColor(.black)
                    .cornerRadius(12)
            }
        }
    }
}
