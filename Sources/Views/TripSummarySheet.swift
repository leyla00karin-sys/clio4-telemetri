import SwiftUI
import UIKit

struct TripSummarySheet: View {
    let initialTrip: TripSession
    @ObservedObject var store: TelemetryStore
    @Environment(\.dismiss) private var dismiss

    @State private var isLoadingAI: Bool = false
    @State private var aiErrorMessage: String?
    @State private var copiedPrompt: Bool = false
    @State private var showAPIKeyInput: Bool = false
    @State private var apiKeyDraft: String = ""
    @State private var cachedCSVURL: URL?
    @State private var cachedJSONURL: URL?
    @State private var sheetFuelPriceTRY: Double
    @State private var cachedLocalReport: LocalTripAIReport

    init(trip: TripSession, store: TelemetryStore) {
        self.initialTrip = trip
        self.store = store
        let effectivePrice = trip.summary.fuelPricePerLiterTRY >= 1.0
            ? trip.summary.fuelPricePerLiterTRY
            : store.fuelPricePerLiterTRY
        _sheetFuelPriceTRY = State(initialValue: effectivePrice)
        _cachedLocalReport = State(initialValue: TripAIAdvisor.generateLocalAnalysis(for: trip, fuelPriceTRY: effectivePrice))
    }

    private var trip: TripSession {
        store.tripRecorder.savedTrips.first(where: { $0.id == initialTrip.id }) ?? initialTrip
    }

    private var localReport: LocalTripAIReport {
        cachedLocalReport
    }

    private var effectiveCostTRY: Double {
        if abs(sheetFuelPriceTRY - trip.summary.fuelPricePerLiterTRY) < 0.001, trip.summary.estimatedCostTRY > 0 {
            return trip.summary.estimatedCostTRY
        }
        return trip.summary.estimatedFuelLiters * sheetFuelPriceTRY
    }

    private var costPerKmTRY: Double? {
        guard trip.summary.distanceKm >= 0.2 else { return nil }
        return effectiveCostTRY / trip.summary.distanceKm
    }

    private var exportCacheKey: String {
        "\(trip.id.uuidString)|\(trip.aiCommentary ?? "")"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    headerScoreCard
                    metricsAndCostCard
                    aiAnalysisCard
                    exportAndDeleteCard
                }
                .padding(14)
            }
            .background(RSTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("Sürüş Karnesi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: sheetFuelPriceTRY) { newPrice in
            store.fuelPricePerLiterTRY = newPrice
            cachedLocalReport = TripAIAdvisor.generateLocalAnalysis(for: trip, fuelPriceTRY: newPrice)
        }
        .task(id: exportCacheKey) {
            let currentTrip = trip
            let exported = await Task.detached(priority: .utility) {
                TripRecorder.writeExportFiles(for: currentTrip)
            }.value
            cachedCSVURL = exported.csv
            cachedJSONURL = exported.json
        }
    }

    private var headerScoreCard: some View {
        let report = localReport
        let scoreColor = RSTheme.scoreColor(report.score)

        return RSCard {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(scoreColor.opacity(0.16))
                        .frame(width: 62, height: 62)
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(scoreColor.opacity(0.45), lineWidth: 1.5)
                        .frame(width: 62, height: 62)
                    VStack(spacing: 1) {
                        Text(report.grade)
                            .font(.title2.weight(.black).monospacedDigit())
                            .foregroundColor(scoreColor)
                        Text("\(report.score)/100")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundColor(.white)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        StatusPill(
                            text: trip.isDemo ? "DEMO SÜRÜŞ" : "CANLI KAYIT",
                            color: trip.isDemo ? RSTheme.accentBlue : RSTheme.okGreen
                        )
                        Text(trip.formattedDuration)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundColor(RSTheme.textMuted)
                    }
                    Text(report.headline)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Text(trip.title)
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                }
                Spacer()
            }
        }
    }

    private var metricsAndCostCard: some View {
        let s = trip.summary
        let peakTemp = s.maxTurbineC ?? s.maxExhaustC
        let peakTempTitle = s.maxTurbineC != nil ? "MAX TÜRBİN" : "MAX EGZOZ"
        let sootDeltaText: String = s.sootDeltaGrams.map { String(format: "%+.2f", $0) } ?? "—"
        let sootSubText: String? = {
            if let st = s.startSootGrams, let en = s.endSootGrams {
                return String(format: "%.1f → %.1f g", st, en)
            }
            return s.dpfRegenOccurred ? "Rejen çalıştı" : nil
        }()
        let sootAccent: Color = {
            if let delta = s.sootDeltaGrams {
                return delta <= 0 ? RSTheme.okGreen : (delta > 1.5 ? RSTheme.warnOrange : .white)
            }
            return .white
        }()
        let idlePct = s.durationSeconds > 0 ? Int(((s.idleSeconds / s.durationSeconds) * 100.0).rounded()) : 0

        return RSCard {
            SectionHeaderRow(
                title: "SÜRÜŞ & YAKIT MALİYET KARNESİ",
                icon: "flag.checkered",
                trailingText: String(format: "%.2f L mazot", s.estimatedFuelLiters)
            )

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(
                    title: "MESAFE",
                    valueText: s.distanceKm >= 0.05 ? String(format: "%.1f", s.distanceKm) : String(format: "%.0f m", s.distanceKm * 1000.0),
                    unit: s.distanceKm >= 0.05 ? "km" : "",
                    accent: .white,
                    subtitle: String(format: "Ort %.0f km/h", s.avgSpeedKmh)
                )
                MetricTile(
                    title: "ORT. TÜKETİM",
                    valueText: s.avgLPer100Km.map { String(format: "%.1f", $0) } ?? "—",
                    unit: "L/100",
                    accent: (s.avgLPer100Km ?? 5.0) > 6.5 ? RSTheme.warnOrange : RSTheme.okGreen,
                    subtitle: String(format: "%.2f L toplam", s.estimatedFuelLiters)
                )
                MetricTile(
                    title: "MALİYET",
                    valueText: String(format: "%.2f", effectiveCostTRY),
                    unit: "₺",
                    accent: RSTheme.rsYellow,
                    subtitle: costPerKmTRY.map { String(format: "%.2f ₺/km", $0) } ?? String(format: "%.1f ₺/L", sheetFuelPriceTRY)
                )
                MetricTile(
                    title: "MAX TURBO",
                    valueText: String(format: "%+.2f", s.maxBoostRelativeBar),
                    unit: "bar",
                    accent: RSTheme.accentBlue,
                    subtitle: String(format: "%.0f rpm tepe", s.maxRPM)
                )
                MetricTile(
                    title: peakTempTitle,
                    valueText: peakTemp.map { String(format: "%.0f", $0) } ?? "—",
                    unit: "°C",
                    accent: (peakTemp ?? 0) > 750 ? RSTheme.dangerRed : ((peakTemp ?? 0) > 550 ? RSTheme.warnOrange : RSTheme.rsYellow),
                    subtitle: s.maxOilC > 0
                        ? String(format: "Su %.0f° · Yağ %.0f°", s.maxCoolantC, s.maxOilC)
                        : String(format: "Hararet %.0f °C", s.maxCoolantC)
                )
                MetricTile(
                    title: "DPF KURUM",
                    valueText: sootDeltaText,
                    unit: s.sootDeltaGrams != nil ? "g" : "",
                    accent: sootAccent,
                    subtitle: sootSubText
                )
            }

            HStack {
                Text("Motorin Fiyatı:")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(RSTheme.textSecondary)
                Spacer()
                Stepper(
                    String(format: "%.2f ₺/L", sheetFuelPriceTRY),
                    value: $sheetFuelPriceTRY,
                    in: 1.0...200.0,
                    step: 0.50
                )
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundColor(RSTheme.rsYellow)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                MetricTile(title: "SÜRE", valueText: trip.formattedDuration, unit: "")
                MetricTile(title: "MAX HIZ", valueText: String(format: "%.0f", s.maxSpeedKmh), unit: "km/h")
                MetricTile(title: "RÖLANTİ", valueText: "\(idlePct)", unit: "%", accent: idlePct > 30 ? RSTheme.warnOrange : .white)
                MetricTile(
                    title: "MİN AKÜ",
                    valueText: s.minBatteryVoltage.map { String(format: "%.2f", $0) } ?? "—",
                    unit: "V",
                    accent: (s.minBatteryVoltage ?? 13.0) < 12.2 ? RSTheme.warnOrange : RSTheme.okGreen
                )
            }
        }
    }

    private var aiAnalysisCard: some View {
        let report = localReport

        return RSCard {
            SectionHeaderRow(
                title: "YAPAY ZEKA SÜRÜŞ YORUMU",
                icon: "sparkles",
                accent: RSTheme.accentBlue,
                trailingText: "K9K 628 Analiz"
            )

            Text(report.summaryParagraph)
                .font(.caption)
                .foregroundColor(.white)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.accentBlue.opacity(0.10)))

            ForEach(report.items) { item in
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: item.icon)
                        .font(.caption.weight(.bold))
                        .foregroundColor(RSTheme.color(for: item.severity))
                        .frame(width: 18)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Text(item.body)
                            .font(.caption2)
                            .foregroundColor(RSTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
            }

            if !report.nextDriveTips.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SONRAKİ SÜRÜŞ İÇİN ÖNERİLER")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(RSTheme.rsYellow)
                    ForEach(report.nextDriveTips, id: \.self) { tip in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•")
                                .foregroundColor(RSTheme.rsYellow)
                            Text(tip)
                                .font(.caption2)
                                .foregroundColor(RSTheme.textSecondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
            }

            Divider().background(RSTheme.borderSubtle)

            geminiSection
        }
    }

    private var geminiSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Gemini Bulut AI Yorumu", systemImage: "brain.head.profile")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
                Spacer()
                if let model = trip.aiCommentaryModel {
                    StatusPill(text: model, color: RSTheme.okGreen)
                }
            }

            if let commentary = trip.aiCommentary, !commentary.isEmpty {
                Text(commentary)
                    .font(.caption)
                    .foregroundColor(.white)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated))
            }

            if let aiErrorMessage {
                Text(aiErrorMessage)
                    .font(.caption2)
                    .foregroundColor(RSTheme.dangerRed)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(RSTheme.dangerRed.opacity(0.12)))
            }

            HStack(spacing: 8) {
                Button {
                    triggerGeminiAnalysis()
                } label: {
                    HStack(spacing: 6) {
                        if isLoadingAI {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .black))
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(trip.aiCommentary == nil ? "Gemini AI ile Yorumla" : "Yeniden Yorumla")
                            .font(.caption.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RSTheme.rsYellow)
                    .foregroundColor(.black)
                    .cornerRadius(10)
                }
                .disabled(isLoadingAI)

                Button {
                    UIPasteboard.general.string = TripAIAdvisor.buildPrompt(
                        for: trip,
                        fuelPriceTRY: sheetFuelPriceTRY
                    )
                    copiedPrompt = true
                } label: {
                    Label(copiedPrompt ? "Kopyalandı" : "Prompt Kopyala", systemImage: copiedPrompt ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RSTheme.bgElevated)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
            }

            if showAPIKeyInput {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Gemini AI yorumu için Google AI Studio API anahtarınızı bir kez girin (iPhone Keychain'de güvenle saklanır):")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textSecondary)
                    HStack(spacing: 8) {
                        SecureField("AIza... API Anahtarı", text: $apiKeyDraft)
                            .textFieldStyle(.plain)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(RSTheme.bgElevated))

                        Button("Kaydet & Çalıştır") {
                            if store.saveGeminiAPIKey(apiKeyDraft) {
                                apiKeyDraft = ""
                                showAPIKeyInput = false
                                triggerGeminiAnalysis()
                            } else {
                                aiErrorMessage = "Lütfen geçerli bir API anahtarı girin."
                            }
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RSTheme.accentBlue)
                        .foregroundColor(.black)
                        .cornerRadius(8)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(RSTheme.bgElevated.opacity(0.6)))
            }
        }
    }

    private var exportAndDeleteCard: some View {
        RSCard {
            SectionHeaderRow(title: "DIŞA AKTAR", icon: "square.and.arrow.up")
            if let csvURL = cachedCSVURL {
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
            if let jsonURL = cachedJSONURL {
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
                store.tripRecorder.deleteTrip(trip)
                dismiss()
            } label: {
                Label("Sürüş Kaydını Sil", systemImage: "trash")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
    }

    private func triggerGeminiAnalysis() {
        guard let key = store.currentGeminiAPIKey(), !key.isEmpty else {
            aiErrorMessage = nil
            showAPIKeyInput = true
            return
        }
        isLoadingAI = true
        aiErrorMessage = nil
        let targetTrip = trip
        let price = sheetFuelPriceTRY

        Task {
            do {
                let result = try await TripAIAdvisor.requestGeminiCommentary(
                    for: targetTrip,
                    fuelPriceTRY: price,
                    apiKey: key
                )
                store.tripRecorder.updateTripCommentary(
                    tripID: targetTrip.id,
                    commentary: result.commentary,
                    model: result.model
                )
            } catch {
                aiErrorMessage = error.localizedDescription
            }
            isLoadingAI = false
        }
    }
}
