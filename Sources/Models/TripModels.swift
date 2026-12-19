import Foundation

struct TripSample: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let timestamp: Date
    let values: [String: Double]

    init(id: UUID = UUID(), timestamp: Date = Date(), values: [String: Double]) {
        self.id = id
        self.timestamp = timestamp
        self.values = values
    }
}

struct TripSummary: Codable, Hashable, Sendable {
    let durationSeconds: TimeInterval
    let distanceKm: Double
    let maxSpeedKmh: Double
    let avgSpeedKmh: Double
    let maxRPM: Double
    let maxBoostRelativeBar: Double
    let maxCoolantC: Double
    let maxOilC: Double
    let maxTurbineC: Double?
    let maxExhaustC: Double?
    let dpfRegenOccurred: Bool
    let startSootGrams: Double?
    let endSootGrams: Double?
    let minBatteryVoltage: Double?
    let estimatedFuelLiters: Double
    let avgLPer100Km: Double?
    let fuelPricePerLiterTRY: Double
    let estimatedCostTRY: Double
    let idleSeconds: TimeInterval
    let coldEngineRatio: Double
    let maxRailBar: Double?
    let avgBoostDeficitMbar: Double?

    var sootDeltaGrams: Double? {
        guard let start = startSootGrams, let end = endSootGrams else { return nil }
        return end - start
    }

    init(
        durationSeconds: TimeInterval,
        distanceKm: Double = 0,
        maxSpeedKmh: Double,
        avgSpeedKmh: Double,
        maxRPM: Double,
        maxBoostRelativeBar: Double,
        maxCoolantC: Double,
        maxOilC: Double,
        maxTurbineC: Double? = nil,
        maxExhaustC: Double? = nil,
        dpfRegenOccurred: Bool,
        startSootGrams: Double?,
        endSootGrams: Double?,
        minBatteryVoltage: Double?,
        estimatedFuelLiters: Double,
        avgLPer100Km: Double? = nil,
        fuelPricePerLiterTRY: Double = 46.50,
        estimatedCostTRY: Double? = nil,
        idleSeconds: TimeInterval = 0,
        coldEngineRatio: Double = 0,
        maxRailBar: Double? = nil,
        avgBoostDeficitMbar: Double? = nil
    ) {
        self.durationSeconds = durationSeconds
        self.distanceKm = distanceKm
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.maxRPM = maxRPM
        self.maxBoostRelativeBar = maxBoostRelativeBar
        self.maxCoolantC = maxCoolantC
        self.maxOilC = maxOilC
        self.maxTurbineC = maxTurbineC
        self.maxExhaustC = maxExhaustC
        self.dpfRegenOccurred = dpfRegenOccurred
        self.startSootGrams = startSootGrams
        self.endSootGrams = endSootGrams
        self.minBatteryVoltage = minBatteryVoltage
        self.estimatedFuelLiters = estimatedFuelLiters
        self.avgLPer100Km = avgLPer100Km
        self.fuelPricePerLiterTRY = fuelPricePerLiterTRY
        self.estimatedCostTRY = estimatedCostTRY ?? (estimatedFuelLiters * fuelPricePerLiterTRY)
        self.idleSeconds = idleSeconds
        self.coldEngineRatio = coldEngineRatio
        self.maxRailBar = maxRailBar
        self.avgBoostDeficitMbar = avgBoostDeficitMbar
    }

    enum CodingKeys: String, CodingKey {
        case durationSeconds
        case distanceKm
        case maxSpeedKmh
        case avgSpeedKmh
        case maxRPM
        case maxBoostRelativeBar
        case maxCoolantC
        case maxOilC
        case maxTurbineC
        case maxExhaustC
        case dpfRegenOccurred
        case startSootGrams
        case endSootGrams
        case minBatteryVoltage
        case estimatedFuelLiters
        case avgLPer100Km
        case fuelPricePerLiterTRY
        case estimatedCostTRY
        case idleSeconds
        case coldEngineRatio
        case maxRailBar
        case avgBoostDeficitMbar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let dur = try c.decode(TimeInterval.self, forKey: .durationSeconds)
        let maxSpd = try c.decode(Double.self, forKey: .maxSpeedKmh)
        let avgSpd = try c.decode(Double.self, forKey: .avgSpeedKmh)
        let maxRpmVal = try c.decode(Double.self, forKey: .maxRPM)
        let maxBoost = try c.decode(Double.self, forKey: .maxBoostRelativeBar)
        let maxCool = try c.decode(Double.self, forKey: .maxCoolantC)
        let maxOil = try c.decode(Double.self, forKey: .maxOilC)
        let regen = try c.decode(Bool.self, forKey: .dpfRegenOccurred)
        let startSoot = try c.decodeIfPresent(Double.self, forKey: .startSootGrams)
        let endSoot = try c.decodeIfPresent(Double.self, forKey: .endSootGrams)
        let minVolt = try c.decodeIfPresent(Double.self, forKey: .minBatteryVoltage)
        let fuelL = try c.decode(Double.self, forKey: .estimatedFuelLiters)

        let decodedDist = try c.decodeIfPresent(Double.self, forKey: .distanceKm)
            ?? ((avgSpd * dur) / 3600.0)
        let decodedPrice = try c.decodeIfPresent(Double.self, forKey: .fuelPricePerLiterTRY)
            ?? 46.50
        let decodedCost = try c.decodeIfPresent(Double.self, forKey: .estimatedCostTRY)
            ?? (fuelL * decodedPrice)
        let decodedL100 = try c.decodeIfPresent(Double.self, forKey: .avgLPer100Km)
            ?? ((decodedDist >= 0.2 && fuelL > 0) ? min(45.0, (fuelL * 100.0) / decodedDist) : nil)

        self.durationSeconds = dur
        self.distanceKm = decodedDist
        self.maxSpeedKmh = maxSpd
        self.avgSpeedKmh = avgSpd
        self.maxRPM = maxRpmVal
        self.maxBoostRelativeBar = maxBoost
        self.maxCoolantC = maxCool
        self.maxOilC = maxOil
        self.maxTurbineC = try c.decodeIfPresent(Double.self, forKey: .maxTurbineC)
        self.maxExhaustC = try c.decodeIfPresent(Double.self, forKey: .maxExhaustC)
        self.dpfRegenOccurred = regen
        self.startSootGrams = startSoot
        self.endSootGrams = endSoot
        self.minBatteryVoltage = minVolt
        self.estimatedFuelLiters = fuelL
        self.avgLPer100Km = decodedL100
        self.fuelPricePerLiterTRY = decodedPrice
        self.estimatedCostTRY = decodedCost
        self.idleSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .idleSeconds) ?? 0
        self.coldEngineRatio = try c.decodeIfPresent(Double.self, forKey: .coldEngineRatio) ?? 0
        self.maxRailBar = try c.decodeIfPresent(Double.self, forKey: .maxRailBar)
        self.avgBoostDeficitMbar = try c.decodeIfPresent(Double.self, forKey: .avgBoostDeficitMbar)
    }
}

struct TripSession: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let title: String
    let startedAt: Date
    let endedAt: Date
    let isDemo: Bool
    let sampleIntervalSeconds: Double
    let samples: [TripSample]
    let summary: TripSummary
    var aiCommentary: String?
    var aiCommentaryModel: String?
    var aiCommentaryDate: Date?

    init(
        id: UUID,
        title: String,
        startedAt: Date,
        endedAt: Date,
        isDemo: Bool,
        sampleIntervalSeconds: Double,
        samples: [TripSample],
        summary: TripSummary,
        aiCommentary: String? = nil,
        aiCommentaryModel: String? = nil,
        aiCommentaryDate: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.isDemo = isDemo
        self.sampleIntervalSeconds = sampleIntervalSeconds
        self.samples = samples
        self.summary = summary
        self.aiCommentary = aiCommentary
        self.aiCommentaryModel = aiCommentaryModel
        self.aiCommentaryDate = aiCommentaryDate
    }

    var formattedDuration: String {
        let total = Int(summary.durationSeconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    func toCSV() -> String {
        let preferredColumns: [String] = [
            "ecm_rpm", "ecm_speed", "ecm_gear", "ecm_coolant_temp", "ecm_turbine_temp", "ecm_oil_temp",
            "ecm_boost_abs", "ecm_atmo_press", "ecm_rail_press", "ecm_fuel_qty", "ecm_fuel_rate",
            "ecm_pedal_pos", "ecm_dpf_soot", "ecm_dpf_temp", "ecm_dpf_diff_press",
            "ecm_comb_mode", "ecm_dpf_state", "ecm_oil_dilution", "ecm_slope_pct",
            "ecm_batt_voltage", "ecm_batt_soc", "bcm_crank_min_v", "bcm_sof_status", "bcm_alt_load",
            "bcm_voltage", "cluster_voltage", "cluster_fuel_l2", "cluster_ambient_temp"
        ]
        var extraKeys = Set<String>()
        for sample in samples {
            for k in sample.values.keys where !preferredColumns.contains(k) {
                extraKeys.insert(k)
            }
        }
        let columns = preferredColumns + extraKeys.sorted()
        let iso = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append((["timestamp"] + columns).joined(separator: ","))
        for sample in samples {
            var row: [String] = [iso.string(from: sample.timestamp)]
            for col in columns {
                if let val = sample.values[col] {
                    row.append(String(format: "%.3f", val))
                } else {
                    row.append("")
                }
            }
            lines.append(row.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    func toJSONData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
