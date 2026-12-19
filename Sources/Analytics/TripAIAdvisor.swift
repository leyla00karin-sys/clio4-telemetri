import Foundation
import Security

enum KeychainSecretStore {
    private static let service = "com.tolga.clio4telemetry"
    private static let geminiAccount = "gemini_api_key"

    static func saveGeminiKey(_ rawKey: String) -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            deleteGeminiKey()
            return false
        }

        deleteGeminiKey()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: geminiAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func loadGeminiKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: geminiAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    @discardableResult
    static func deleteGeminiKey() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: geminiAccount
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

struct TripInsightItem: Identifiable {
    let id: String
    let category: String
    let icon: String
    let severity: AlertSeverity
    let title: String
    let body: String
}

struct LocalTripAIReport {
    let score: Int
    let grade: String
    let headline: String
    let summaryParagraph: String
    let items: [TripInsightItem]
    let nextDriveTips: [String]
}

enum TripAIError: LocalizedError {
    case emptyAPIKey
    case invalidResponse
    case unauthorized
    case quotaExceeded
    case httpError(Int, String)
    case emptyCommentary

    var errorDescription: String? {
        switch self {
        case .emptyAPIKey:
            return "Gemini API anahtarı tanımlı değil."
        case .invalidResponse:
            return "Sunucudan geçersiz yanıt alındı."
        case .unauthorized:
            return "API anahtarı geçersiz veya yetkisiz (401/403). Google AI Studio anahtarınızı kontrol edin."
        case .quotaExceeded:
            return "Gemini API istek kotası geçici olarak doldu (429). Bir süre sonra tekrar deneyin."
        case .httpError(let code, let detail):
            return "Gemini API hatası (HTTP \(code)): \(detail)"
        case .emptyCommentary:
            return "Yapay zeka boş yanıt döndürdü."
        }
    }
}

enum TripAIAdvisor {
    static let geminiModelName = "gemini-2.5-flash"
    private static let modelCacheLock = NSLock()
    private static var cachedResolvedModel: String?

    private static func getCachedModel() -> String? {
        modelCacheLock.lock()
        defer { modelCacheLock.unlock() }
        return cachedResolvedModel
    }

    private static func setCachedModel(_ name: String) {
        modelCacheLock.lock()
        cachedResolvedModel = name
        modelCacheLock.unlock()
    }

    static func generateLocalAnalysis(for trip: TripSession, fuelPriceTRY: Double) -> LocalTripAIReport {
        let s = trip.summary
        var score = 100
        var items: [TripInsightItem] = []
        var tips: [String] = []

        let sorted = trip.samples.sorted { $0.timestamp < $1.timestamp }
        var coldHighRPMCount = 0
        var lastCoolant: Double?
        for sample in sorted {
            if let c = sample.values["ecm_coolant_temp"] {
                lastCoolant = c
            }
            if let rpm = sample.values["ecm_rpm"], let coolant = lastCoolant, coolant < 65.0, rpm > 2600.0 {
                coldHighRPMCount += 1
            }
        }

        let endWindowCutoff = sorted.last?.timestamp.addingTimeInterval(-15.0)
        let hotShutdownTurbine = sorted.reversed().first { sample in
            if let cutoff = endWindowCutoff, sample.timestamp < cutoff { return false }
            return sample.values["ecm_turbine_temp"] != nil || sample.values["ecm_dpf_temp"] != nil
        }.flatMap { $0.values["ecm_turbine_temp"] ?? $0.values["ecm_dpf_temp"] }

        // 1. Yakıt & Verimlilik
        let costTRY = s.estimatedFuelLiters * fuelPriceTRY
        let costPerKm = s.distanceKm >= 0.2 ? (costTRY / s.distanceKm) : nil
        let idleRatio = s.durationSeconds > 0 ? (s.idleSeconds / s.durationSeconds) : 0.0

        if let l100 = s.avgLPer100Km {
            if l100 <= 4.8 {
                items.append(TripInsightItem(
                    id: "fuel_eff",
                    category: "Yakıt",
                    icon: "fuelpump.fill",
                    severity: .info,
                    title: String(format: "Ekonomik Tüketim (%.1f L/100 km)", l100),
                    body: String(
                        format: "%.1f km sürüşte %.2f L mazot (%.2f ₺%@) ile K9K 628 için çok verimli bir tüketim yakalandı.",
                        s.distanceKm, s.estimatedFuelLiters, costTRY,
                        costPerKm.map { String(format: " · %.2f ₺/km", $0) } ?? ""
                    )
                ))
            } else if l100 <= 6.2 {
                items.append(TripInsightItem(
                    id: "fuel_eff",
                    category: "Yakıt",
                    icon: "fuelpump.fill",
                    severity: .info,
                    title: String(format: "Dengeli Tüketim (%.1f L/100 km)", l100),
                    body: String(
                        format: "Şehir içi/karma tempo altında %.2f L tüketim (%.2f ₺) normal aralıkta.%@",
                        s.estimatedFuelLiters, costTRY,
                        idleRatio > 0.25 ? String(format: " Rölanti oranı %%%.0f oldu.", idleRatio * 100.0) : ""
                    )
                ))
                if idleRatio > 0.30 {
                    score -= 6
                    tips.append("Dur-kalk/rölanti oranı %30'un üzerinde; uzun beklemelerde yakıt ortalamasını düşürmek için rölantiyi azaltın.")
                }
            } else {
                score -= 10
                items.append(TripInsightItem(
                    id: "fuel_eff",
                    category: "Yakıt",
                    icon: "fuelpump.fill",
                    severity: .warning,
                    title: String(format: "Yüksek Tüketim (%.1f L/100 km)", l100),
                    body: String(
                        format: "Tüketim %.1f L/100 km'ye çıktı (%.2f ₺).%@%@",
                        l100, costTRY,
                        s.dpfRegenOccurred ? " Aktif DPF rejenerasyonu ekstra mazot harcamış." : "",
                        s.coldEngineRatio > 0.45 ? " Sürüşün büyük kısmı soğuk motorda geçmiş." : ""
                    )
                ))
                if !s.dpfRegenOccurred {
                    tips.append("1.5 dCi en verimli bandını 1.750–2.300 rpm aralığında verir; kısa mesafe soğuk sürüşlerde tüketim doğal olarak yükselir.")
                }
            }
        } else {
            items.append(TripInsightItem(
                id: "fuel_idle",
                category: "Yakıt",
                icon: "fuelpump.fill",
                severity: .info,
                title: String(format: "Kısa / Sabit Kayıt (%.2f L · %.2f ₺)", s.estimatedFuelLiters, costTRY),
                body: String(format: "Ölçülen mesafe %.2f km olduğu için L/100 km ortalaması yerine toplam yakıt (%.2f L) esas alındı.", s.distanceKm, s.estimatedFuelLiters)
            ))
        }

        // 2. Turbo & Termal Koruma
        let peakTurbo = s.maxTurbineC ?? s.maxExhaustC
        let peakLabel = s.maxTurbineC != nil ? "Türbin Giriş" : "DPF Egzoz"
        if coldHighRPMCount > 3 {
            score -= 12
            items.append(TripInsightItem(
                id: "cold_rpm",
                category: "Motor",
                icon: "thermometer.snowflake",
                severity: .warning,
                title: "Soğuk Motorda Yüksek Devir",
                body: "Hararet 65 °C altındayken \(coldHighRPMCount) saniye boyunca 2.600 rpm üzeri devir görüldü. Yağ viskozitesi oturana kadar 2.500 rpm altı kalmak turbo milini korur."
            ))
            tips.append("Hararet 70 °C'ye ulaşana kadar 2.500 rpm altında ve yarım gazla ilerleyin.")
        } else if let peakT = peakTurbo {
            if peakT > 780 {
                score -= 10
                items.append(TripInsightItem(
                    id: "thermal",
                    category: "Turbo",
                    icon: "flame.fill",
                    severity: .warning,
                    title: String(format: "Yüksek %@ Sıcaklığı (%.0f °C)", peakLabel, peakT),
                    body: String(format: "Sürüş sırasında %@ tepe sıcaklığı %.0f °C'ye ulaştı. Max hararet %.0f °C.", peakLabel.lowercased(), peakT, s.maxCoolantC)
                ))
            } else {
                items.append(TripInsightItem(
                    id: "thermal",
                    category: "Turbo",
                    icon: "thermometer.medium",
                    severity: .info,
                    title: String(format: "Sağlıklı Termal Profil (Tepe %.0f °C)", peakT),
                    body: String(format: "%@ tepe %.0f °C, soğutma suyu max %.0f °C ile güvenli aralıkta seyretti.", peakLabel, peakT, s.maxCoolantC)
                ))
            }
        }

        if s.maxOilC > 125 {
            score -= 12
            items.append(TripInsightItem(
                id: "oil_temp",
                category: "Motor Yağı",
                icon: "drop.fill",
                severity: s.maxOilC > 132 ? .critical : .warning,
                title: String(format: "Yüksek Motor Yağı Sıcaklığı (%.0f °C)", s.maxOilC),
                body: String(format: "Sürüşte motor yağı %.1f °C tepe değerine çıktı; uzun yüklenmelerde yağ viskozitesi düşebilir.", s.maxOilC)
            ))
            tips.append("Yağ sıcaklığı 125 °C üzerine çıktığında devri düşürüp hava akışıyla soğumasına izin verin.")
        }

        if let endHot = hotShutdownTurbine, endHot > 320, s.dpfRegenOccurred || (s.maxTurbineC ?? 0) > 450 {
            score -= 5
            items.append(TripInsightItem(
                id: "cooldown",
                category: "Turbo",
                icon: "clock.arrow.circlepath",
                severity: .warning,
                title: String(format: "Kayıt Sonunda Sıcak Türbin (%.0f °C)", endHot),
                body: "Kayıt durduğunda egzoz/türbin sıcaklığı hâlâ yüksekti. Stop etmeden önce 30–60 sn rölantide soğutmak turbo yağlamasını korur."
            ))
            tips.append("Yüksek tempolu sürüş veya DPF rejenerasyonu sonrası motoru durdurmadan 30–60 sn rölantide bekletin.")
        }

        // 3. DPF & Kurum Dengesi
        if s.dpfRegenOccurred {
            let deltaStr = s.sootDeltaGrams.map { String(format: "%+.2f g", $0) } ?? "takip edildi"
            items.append(TripInsightItem(
                id: "dpf",
                category: "DPF",
                icon: "aqi.medium",
                severity: .warning,
                title: "Sürüşte DPF Rejenerasyonu Çalıştı",
                body: "Aktif rejenerasyon tespit edildi (kurum değişimi: \(deltaStr))."
            ))
            if let delta = s.sootDeltaGrams, delta > -1.0 {
                score -= 8
                tips.append("Rejenerasyon tam tamamlanmadan durmuş olabilir; bir sonraki çevre yolu sürüşünde DPF yüzdesini kontrol edin.")
            }
        } else if let delta = s.sootDeltaGrams, let startG = s.startSootGrams, let endG = s.endSootGrams {
            if delta <= 0 {
                items.append(TripInsightItem(
                    id: "dpf",
                    category: "DPF",
                    icon: "aqi.medium",
                    severity: .info,
                    title: String(format: "Pasif DPF Temizliği (%+.2f g)", delta),
                    body: String(format: "Kurum yükü %.2f g → %.2f g'a geriledi; egzoz sıcaklığı kurum birikimini baskıladı.", startG, endG)
                ))
            } else {
                let per100 = s.distanceKm >= 2.0 ? (delta * 100.0 / s.distanceKm) : nil
                if let rate100 = per100, rate100 > 4.5 {
                    score -= 6
                    tips.append(String(format: "100 km başına %.1f g kurum birikimi gözlendi; ara sıra 2.200+ rpm akıcı sürüş DPF aralığını uzatır.", rate100))
                }
                items.append(TripInsightItem(
                    id: "dpf",
                    category: "DPF",
                    icon: "aqi.medium",
                    severity: .info,
                    title: String(format: "DPF Kurum Değişimi %+.2f g", delta),
                    body: String(
                        format: "Kurum %.2f g → %.2f g%@.",
                        startG, endG,
                        per100.map { String(format: " (≈ %.1f g/100 km hız)", $0) } ?? ""
                    )
                ))
            }
        }

        // 4. Turbo Basınç Sapması & Akü
        if let deficit = s.avgBoostDeficitMbar, deficit < -130 {
            score -= 10
            items.append(TripInsightItem(
                id: "boost_deficit",
                category: "Basınç",
                icon: "wind",
                severity: .warning,
                title: String(format: "Yükte Turbo Basıncı Geride (%.0f mbar)", deficit),
                body: "Gaz talebi %25 üzerindeyken mutlak basınç hedefin ortalama \(Int(abs(deficit))) mbar altında kaldı. Hortum/kelepçe ve VNT aktüatörü izlenmeli."
            ))
        } else if s.maxBoostRelativeBar > 0.1 {
            items.append(TripInsightItem(
                id: "boost_ok",
                category: "Basınç",
                icon: "wind",
                severity: .info,
                title: String(format: "Tepe Turbo %+.2f bar · Rail %.0f bar", s.maxBoostRelativeBar, s.maxRailBar ?? 0),
                body: String(
                    format: "Maksimum %+.2f bar aşırı doldurma ve %.0f rpm devirle sistem sağlıklı çalıştı.",
                    s.maxBoostRelativeBar, s.maxRPM
                )
            ))
        }

        if let minV = s.minBatteryVoltage, minV < 12.2 {
            score -= 10
            items.append(TripInsightItem(
                id: "batt",
                category: "Akü",
                icon: "battery.50",
                severity: .warning,
                title: String(format: "Düşük Seyir/Şarj Voltajı (Min %.2f V)", minV),
                body: "Sürüş sırasında sistem voltajı \(String(format: "%.2f", minV)) V seviyesine indi."
            ))
        }

        score = max(35, min(100, score))
        let grade: String
        let headline: String
        switch score {
        case 92...100:
            grade = "A+"
            headline = "Mükemmel Denge ve Koruma"
        case 84..<92:
            grade = "A"
            headline = "Sağlıklı ve Verimli Sürüş"
        case 72..<84:
            grade = "B"
            headline = "İyi Sürüş · Küçük İyileştirme Fırsatı"
        case 60..<72:
            grade = "C"
            headline = "Orta Skor · Dikkat Edilecek Noktalar Var"
        default:
            grade = "D"
            headline = "Yüksek Yük / Termal Uyarıları İnceleyin"
        }

        if tips.isEmpty {
            tips.append("Mevcut sürüş disiplininiz K9K 628 motor, turbo ve DPF ömrü için ideal görünüyor.")
        }

        let summaryParagraph = buildSummaryParagraph(trip: trip, costTRY: costTRY, score: score)
        return LocalTripAIReport(
            score: score,
            grade: grade,
            headline: headline,
            summaryParagraph: summaryParagraph,
            items: items,
            nextDriveTips: tips
        )
    }

    static func buildPrompt(for trip: TripSession, fuelPriceTRY: Double) -> String {
        let s = trip.summary
        let costTRY = s.estimatedFuelLiters * fuelPriceTRY
        let l100Str = s.avgLPer100Km.map { String(format: "%.2f L/100 km", $0) } ?? "hesaplanamadı (kısa mesafe)"
        let sootStr: String = {
            if let st = s.startSootGrams, let en = s.endSootGrams {
                return String(format: "%.2f g -> %.2f g (%+.2f g)", st, en, en - st)
            }
            return "veri yok"
        }()
        let oilStr = s.maxOilC > 0 ? String(format: "%.1f °C", s.maxOilC) : "veri yok"
        let turbineStr = s.maxTurbineC.map { String(format: "%.0f °C", $0) } ?? "veri yok"
        let exhaustStr = s.maxExhaustC.map { String(format: "%.0f °C", $0) } ?? "veri yok"
        let railStr = s.maxRailBar.map { String(format: "%.0f bar", $0) } ?? "veri yok"
        let voltStr = s.minBatteryVoltage.map { String(format: "%.2f V", $0) } ?? "veri yok"
        let boostDefStr = s.avgBoostDeficitMbar.map { String(format: "%+.0f mbar", $0) } ?? "veri yok"

        return """
        Araç: 2018 Renault Clio IV Ph2 1.5 dCi 90 hp (K9K 628, Bosch EDC17C84, Manuel, Start-Stop kapalı).
        Aşağıdaki OBD-II/UDS sürüş telemetri özetini Türkçe, teknik ama anlaşılır bir dille yorumla:
        - Sürüş Başlığı: \(trip.title)
        - Süre: \(trip.formattedDuration) (Rölanti: \(Int(s.idleSeconds)) sn, Soğuk motor (<70°C) oranı: %\(Int((s.coldEngineRatio * 100.0).rounded())))
        - Mesafe: \(String(format: "%.2f km", s.distanceKm)) | Ort Hız: \(String(format: "%.1f km/h", s.avgSpeedKmh)) | Max Hız: \(String(format: "%.0f km/h", s.maxSpeedKmh))
        - Tüketim & Maliyet: \(String(format: "%.2f L", s.estimatedFuelLiters)) | Ortalama: \(l100Str) | Motorin Fiyatı: \(String(format: "%.2f ₺/L", fuelPriceTRY)) | Toplam Maliyet: \(String(format: "%.2f ₺", costTRY))
        - Motor & Turbo: Max Devir \(String(format: "%.0f rpm", s.maxRPM)) | Max Relatif Boost \(String(format: "%+.2f bar", s.maxBoostRelativeBar)) | Yükte Boost Sapması: \(boostDefStr) | Max Rail: \(railStr)
        - Sıcaklıklar: Max Hararet \(String(format: "%.1f °C", s.maxCoolantC)) | Max Motor Yağı \(oilStr) | Max Türbin Giriş \(turbineStr) | Max DPF Egzoz \(exhaustStr)
        - DPF Durumu: Rejenerasyon oldu mu? \(s.dpfRegenOccurred ? "EVET" : "HAYIR") | Kurum değişimi: \(sootStr)
        - Akü Min Seyir Voltajı: \(voltStr)

        Lütfen şu 4 başlıkta kısa ve net madde işaretleriyle yanıt ver:
        1) Genel Sürüş Özeti & Verimlilik
        2) Yakıt Maliyeti ve Gaz/Devir Kullanımı
        3) DPF, Türbin ve Motor Sağlığı Yorumu
        4) Bir Sonraki Sürüş İçin 2-3 Pratik Tavsiye
        """
    }

    static func requestGeminiCommentary(
        for trip: TripSession,
        fuelPriceTRY: Double,
        apiKey: String
    ) async throws -> (commentary: String, model: String) {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw TripAIError.emptyAPIKey
        }

        let prompt = buildPrompt(for: trip, fuelPriceTRY: fuelPriceTRY)
        let primaryModel = getCachedModel() ?? geminiModelName
        do {
            let text = try await callGenerateContent(model: primaryModel, prompt: prompt, apiKey: cleanKey)
            setCachedModel(primaryModel)
            return (text, primaryModel)
        } catch TripAIError.httpError(let code, let detail) where shouldFallbackModel(statusCode: code, detail: detail) {
            let fallbackModel = await discoverPreferredFlashModel(apiKey: cleanKey)
            guard fallbackModel != primaryModel else {
                throw TripAIError.httpError(code, detail)
            }
            let text = try await callGenerateContent(model: fallbackModel, prompt: prompt, apiKey: cleanKey)
            setCachedModel(fallbackModel)
            return (text, fallbackModel)
        }
    }

    private static func shouldFallbackModel(statusCode: Int, detail: String) -> Bool {
        if statusCode == 404 {
            return true
        }
        guard statusCode == 400 else { return false }
        let lower = detail.lowercased()
        return lower.contains("deprecated")
            || lower.contains("not found")
            || lower.contains("update")
            || lower.contains("models")
    }

    private static func callGenerateContent(model: String, prompt: String, apiKey: String) async throws -> String {
        let endpointString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let url = URL(string: endpointString) else {
            throw TripAIError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let payload = GeminiGenerateRequest(
            contents: [GeminiContent(parts: [GeminiPart(text: prompt)])],
            generationConfig: GeminiGenerationConfig(maxOutputTokens: 2048)
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TripAIError.invalidResponse
        }

        switch http.statusCode {
        case 200...299:
            let decoded = try JSONDecoder().decode(GeminiGenerateResponse.self, from: data)
            let parts = decoded.candidates?.first?.content?.parts ?? []
            // Thinking (thought == true) parçalarını filtrele; yalnızca görünür kullanıcı metnini birleştir
            let visibleParts = parts.filter { $0.thought != true }.compactMap(\.text)
            let fallbackParts = visibleParts.isEmpty ? parts.compactMap(\.text) : visibleParts
            let text = fallbackParts
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw TripAIError.emptyCommentary
            }
            return text
        case 401, 403:
            throw TripAIError.unauthorized
        case 429:
            throw TripAIError.quotaExceeded
        default:
            let errBody = (try? JSONDecoder().decode(GeminiErrorEnvelope.self, from: data))?.error?.message
                ?? String(data: data, encoding: .utf8)
                ?? "Bilinmeyen sunucu hatası"
            throw TripAIError.httpError(http.statusCode, errBody)
        }
    }

    private static func discoverPreferredFlashModel(apiKey: String) async -> String {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=100") else {
            return geminiModelName
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return geminiModelName
            }
            let list = try JSONDecoder().decode(GeminiModelsListResponse.self, from: data)
            let excludedTokens = ["tts", "audio", "image", "live", "embedding", "vision", "8b"]
            let candidates = (list.models ?? []).compactMap { info -> (name: String, score: Int)? in
                guard info.supportedGenerationMethods?.contains("generateContent") == true else {
                    return nil
                }
                let shortName = info.name.replacingOccurrences(of: "models/", with: "")
                let lower = shortName.lowercased()
                guard lower.hasPrefix("gemini-"), lower.contains("flash") else {
                    return nil
                }
                if excludedTokens.contains(where: { lower.contains($0) }) {
                    return nil
                }
                let isPreviewOrExp = lower.contains("preview") || lower.contains("exp")
                var score = flashVersionScore(lower)
                // Kararlı GA modelleri her zaman deneysel (-preview / -exp) modellerin önünde tut
                if !isPreviewOrExp { score += 5000 }
                if !lower.contains("lite") { score += 150 }
                if lower == "gemini-2.5-flash" { score += 80 }
                if lower == "gemini-flash-latest" { score += 40 }
                return (shortName, score)
            }
            return candidates.max(by: { $0.score < $1.score })?.name ?? geminiModelName
        } catch {
            return geminiModelName
        }
    }

    private static func flashVersionScore(_ modelName: String) -> Int {
        let stripped = modelName.replacingOccurrences(of: "gemini-", with: "")
        let parts = stripped.split(separator: "-", maxSplits: 1)
        guard let versionPart = parts.first else { return 0 }
        let nums = versionPart.split(separator: ".").compactMap { Int($0) }
        if nums.count >= 2 {
            return nums[0] * 1000 + nums[1] * 100
        } else if let major = nums.first {
            return major * 1000
        }
        return 0
    }

    private static func buildSummaryParagraph(trip: TripSession, costTRY: Double, score: Int) -> String {
        let s = trip.summary
        let distText = s.distanceKm >= 0.1
            ? String(format: "%.1f km", s.distanceKm)
            : String(format: "%.0f sn süren", s.durationSeconds)
        let l100Text = s.avgLPer100Km.map { String(format: " ortalama %.1f L/100 km", $0) } ?? ""
        let sootText = s.sootDeltaGrams.map { String(format: " DPF kurumu %+.2f g değişti.", $0) } ?? ""
        return "\(distText) sürüşte \(String(format: "%.2f L (%.2f ₺)", s.estimatedFuelLiters, costTRY))\(l100Text) tüketildi.\(sootText) K9K 628 sürüş sağlık puanı: \(score)/100."
    }
}

private struct GeminiGenerateRequest: Encodable {
    let contents: [GeminiContent]
    let generationConfig: GeminiGenerationConfig
}

private struct GeminiContent: Encodable {
    let parts: [GeminiPart]
}

private struct GeminiPart: Encodable {
    let text: String
}

private struct GeminiGenerationConfig: Encodable {
    let maxOutputTokens: Int
}

private struct GeminiModelsListResponse: Decodable {
    let models: [GeminiModelInfo]?
}

private struct GeminiModelInfo: Decodable {
    let name: String
    let supportedGenerationMethods: [String]?
}

private struct GeminiGenerateResponse: Decodable {
    let candidates: [GeminiCandidate]?
}

private struct GeminiCandidate: Decodable {
    let content: GeminiResponseContent?
}

private struct GeminiResponseContent: Decodable {
    let parts: [GeminiResponsePart]?
}

private struct GeminiResponsePart: Decodable {
    let text: String?
    let thought: Bool?
}

private struct GeminiErrorEnvelope: Decodable {
    let error: GeminiAPIErrorDetail?
}

private struct GeminiAPIErrorDetail: Decodable {
    let message: String?
}
