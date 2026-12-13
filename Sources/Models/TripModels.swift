import Foundation

struct TripSample: Identifiable, Codable, Hashable {
    let id: UUID
    let timestamp: Date
    let values: [String: Double]

    init(id: UUID = UUID(), timestamp: Date = Date(), values: [String: Double]) {
        self.id = id
        self.timestamp = timestamp
        self.values = values
    }
}

struct TripSummary: Codable, Hashable {
    let durationSeconds: TimeInterval
    let maxSpeedKmh: Double
    let avgSpeedKmh: Double
    let maxRPM: Double
    let maxBoostRelativeBar: Double
    let maxCoolantC: Double
    let maxOilC: Double
    let dpfRegenOccurred: Bool
    let startSootGrams: Double?
    let endSootGrams: Double?
    let minBatteryVoltage: Double?
    let estimatedFuelLiters: Double
}

struct TripSession: Identifiable, Codable, Hashable {
    let id: UUID
    let title: String
    let startedAt: Date
    let endedAt: Date
    let isDemo: Bool
    let sampleIntervalSeconds: Double
    let samples: [TripSample]
    let summary: TripSummary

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
