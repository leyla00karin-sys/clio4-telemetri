import Foundation

final class TripRecorder: ObservableObject {
    @Published private(set) var isRecording: Bool = false
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var sampleCount: Int = 0
    @Published private(set) var savedTrips: [TripSession] = []

    private var startedAt: Date?
    private var isDemoSession: Bool = false
    private var activeSamples: [TripSample] = []
    private var lastRecordedTimestamps: [String: Date] = [:]

    private let tripsDirectory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("ClioTrips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        loadTrips()
    }

    func startRecording(isDemo: Bool) {
        guard !isRecording else { return }
        startedAt = Date()
        isDemoSession = isDemo
        activeSamples.removeAll()
        lastRecordedTimestamps.removeAll()
        elapsedSeconds = 0
        sampleCount = 0
        isRecording = true
    }

    /// Yalnızca taze (son `maxFreshnessSeconds` saniye içinde ve bir önceki örnekten sonra güncellenmiş)
    /// sensör değerlerini kaydeder; bayat/eski önbellek değerlerini CSV satırlarında tekrarlamaz.
    func recordSnapshot(readings: [String: SensorReading], maxFreshnessSeconds: TimeInterval = 3.0) {
        guard isRecording, let started = startedAt else { return }
        let now = Date()
        elapsedSeconds = now.timeIntervalSince(started)

        var freshValues: [String: Double] = [:]
        for (sensorID, reading) in readings {
            let age = now.timeIntervalSince(reading.timestamp)
            guard age <= maxFreshnessSeconds else { continue }
            if let prevTS = lastRecordedTimestamps[sensorID], reading.timestamp <= prevTS {
                continue
            }
            freshValues[sensorID] = reading.value
            lastRecordedTimestamps[sensorID] = reading.timestamp
        }

        guard !freshValues.isEmpty else { return }
        activeSamples.append(TripSample(timestamp: now, values: freshValues))
        sampleCount = activeSamples.count
    }

    @discardableResult
    func stopRecording(fuelPriceTRY: Double = 46.50) -> TripSession? {
        guard isRecording, let started = startedAt else { return nil }
        let ended = Date()
        isRecording = false
        lastRecordedTimestamps.removeAll()

        guard !activeSamples.isEmpty else {
            elapsedSeconds = 0
            sampleCount = 0
            return nil
        }

        let summary = buildSummary(
            samples: activeSamples,
            duration: max(1, ended.timeIntervalSince(started)),
            fuelPriceTRY: fuelPriceTRY
        )
        let formatter = DateFormatter()
        formatter.dateFormat = "dd MMM HH:mm"
        let prefix = isDemoSession ? "Demo Sürüş" : "Clio4 Sürüş"
        let session = TripSession(
            id: UUID(),
            title: "\(prefix) · \(formatter.string(from: started))",
            startedAt: started,
            endedAt: ended,
            isDemo: isDemoSession,
            sampleIntervalSeconds: 1.0,
            samples: activeSamples,
            summary: summary
        )

        saveTrip(session)
        savedTrips.insert(session, at: 0)
        elapsedSeconds = 0
        sampleCount = 0
        activeSamples.removeAll()
        return session
    }

    @discardableResult
    func updateTripCommentary(tripID: UUID, commentary: String, model: String) -> TripSession? {
        guard let idx = savedTrips.firstIndex(where: { $0.id == tripID }) else { return nil }
        var updated = savedTrips[idx]
        updated.aiCommentary = commentary
        updated.aiCommentaryModel = model
        updated.aiCommentaryDate = Date()
        savedTrips[idx] = updated
        saveTrip(updated)
        return updated
    }

    func deleteTrip(_ trip: TripSession) {
        let url = tripsDirectory.appendingPathComponent("\(trip.id.uuidString).json")
        try? FileManager.default.removeItem(at: url)
        savedTrips.removeAll { $0.id == trip.id }
    }

    static func writeExportFiles(for trip: TripSession) -> (csv: URL?, json: URL?) {
        let ts = Int(trip.startedAt.timeIntervalSince1970)
        let csvURL = FileManager.default.temporaryDirectory.appendingPathComponent("Clio4_\(ts).csv")
        let jsonURL = FileManager.default.temporaryDirectory.appendingPathComponent("Clio4_\(ts).json")
        let outCSV: URL?
        do {
            try trip.toCSV().write(to: csvURL, atomically: true, encoding: .utf8)
            outCSV = csvURL
        } catch {
            outCSV = nil
        }
        let outJSON: URL?
        do {
            let data = try trip.toJSONData()
            try data.write(to: jsonURL, options: .atomic)
            outJSON = jsonURL
        } catch {
            outJSON = nil
        }
        return (outCSV, outJSON)
    }

    func exportCSVFile(for trip: TripSession) -> URL? {
        Self.writeExportFiles(for: trip).csv
    }

    func exportJSONFile(for trip: TripSession) -> URL? {
        Self.writeExportFiles(for: trip).json
    }

    // MARK: - Persistence & Summary

    private func saveTrip(_ trip: TripSession) {
        let url = tripsDirectory.appendingPathComponent("\(trip.id.uuidString).json")
        if let data = try? trip.toJSONData() {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func loadTrips() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: tripsDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [TripSession] = []
        for url in urls where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let trip = try? decoder.decode(TripSession.self, from: data) {
                loaded.append(trip)
            }
        }
        savedTrips = loaded.sorted { $0.startedAt > $1.startedAt }
    }

    private func buildSummary(samples: [TripSample], duration: TimeInterval, fuelPriceTRY: Double) -> TripSummary {
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        let speeds = sorted.compactMap { $0.values["ecm_speed"] }
        let rpms = sorted.compactMap { $0.values["ecm_rpm"] }
        let coolants = sorted.compactMap { $0.values["ecm_coolant_temp"] }
        let oils = sorted.compactMap { $0.values["ecm_oil_temp"] }
        let turbines = sorted.compactMap { $0.values["ecm_turbine_temp"] }
        let exhausts = sorted.compactMap { $0.values["ecm_dpf_temp"] }
        let rails = sorted.compactMap { $0.values["ecm_rail_press"] }
        let soots = sorted.compactMap { $0.values["ecm_dpf_soot"] }
        let volts = sorted.compactMap {
            $0.values["emm_voltage"] ?? $0.values["ecm_batt_voltage"] ?? $0.values["bcm_voltage"] ?? $0.values["cluster_voltage"]
        }

        let regenHappened = sorted.contains { sample in
            let temp = sample.values["ecm_dpf_temp"]
            let combMode = sample.values["ecm_comb_mode"].map { Int($0.rounded()) }
            let dpfState = sample.values["ecm_dpf_state"].map { Int($0.rounded()) }
            let activeFlag = (combMode == 2 || combMode == 3 || dpfState == 32 || dpfState == 56)
            if activeFlag && (temp == nil || (temp ?? 0) > 350) {
                return true
            }
            return (temp ?? 0) > 530
        }

        var lastSeen: [String: (value: Double, ts: Date)] = [:]
        func freshVal(_ key: String, at ts: Date, maxAge: TimeInterval = 5.0) -> Double? {
            guard let entry = lastSeen[key], ts.timeIntervalSince(entry.ts) <= maxAge else {
                return nil
            }
            return entry.value
        }

        var distanceKm = 0.0
        var fuelLiters = 0.0
        var idleSeconds: TimeInterval = 0.0
        var maxRelBoost = 0.0
        var boostDeficitSum = 0.0
        var boostDeficitCount = 0
        var prevSpeedForStep: Double?
        var prevTimestamp: Date?

        for sample in sorted {
            let ts = sample.timestamp
            for (k, v) in sample.values {
                lastSeen[k] = (v, ts)
            }

            let curSpeed = freshVal("ecm_speed", at: ts)
            let curRPM = freshVal("ecm_rpm", at: ts)

            if let prevTS = prevTimestamp {
                // On-demand DTC/Ekspertiz taraması sırasındaki 6-12 sn boşluklarda mesafe ve yakıt entegrasyonunun kırpılmaması için 15 sn tavan
                let dtSec = min(15.0, max(0.0, ts.timeIntervalSince(prevTS)))
                let dtHours = dtSec / 3600.0

                if let curSpd = curSpeed {
                    let prevSpd = prevSpeedForStep ?? curSpd
                    distanceKm += ((prevSpd + curSpd) * 0.5) * dtHours
                }

                let directRate = freshVal("ecm_fuel_rate", at: ts)
                let derivedRate: Double? = {
                    if let mgStrk = freshVal("ecm_fuel_qty", at: ts), let rpmVal = curRPM {
                        return (mgStrk * rpmVal * 120.0) / 835_000.0
                    }
                    return nil
                }()
                if let rate = directRate ?? derivedRate, rate >= 0 {
                    fuelLiters += rate * dtHours
                }

                if let curSpd = curSpeed, let rpmVal = curRPM, curSpd < 1.5, rpmVal > 400 {
                    idleSeconds += dtSec
                }
            }

            if let b = sample.values["ecm_boost_abs"] ?? freshVal("ecm_boost_abs", at: ts, maxAge: 2.0) {
                let atmo = lastSeen["ecm_atmo_press"]?.value ?? 1013.0
                maxRelBoost = max(maxRelBoost, (b - atmo) / 1000.0)
            }

            if let pedal = freshVal("ecm_pedal_pos", at: ts, maxAge: 3.0), pedal > 25,
               let bAbs = freshVal("ecm_boost_abs", at: ts, maxAge: 3.0),
               let bTgt = freshVal("ecm_boost_target", at: ts, maxAge: 3.0) {
                boostDeficitSum += (bAbs - bTgt)
                boostDeficitCount += 1
            }

            if let curSpeed {
                prevSpeedForStep = curSpeed
            }
            prevTimestamp = ts
        }

        let sampleMeanSpeed = speeds.isEmpty ? 0 : speeds.reduce(0, +) / Double(speeds.count)
        if distanceKm == 0, sampleMeanSpeed > 0 {
            distanceKm = (sampleMeanSpeed * duration) / 3600.0
        }
        let avgSpeed = (distanceKm > 0 && duration >= 5.0)
            ? min(250.0, (distanceKm * 3600.0) / duration)
            : sampleMeanSpeed

        let avgL100: Double? = (distanceKm >= 0.2 && fuelLiters > 0)
            ? min(45.0, (fuelLiters * 100.0) / distanceKm)
            : nil
        let estimatedCost = fuelLiters * fuelPriceTRY
        let coldRatio = coolants.isEmpty
            ? 0.0
            : Double(coolants.filter { $0 < 70.0 }.count) / Double(coolants.count)
        let avgBoostDeficit = boostDeficitCount > 0
            ? boostDeficitSum / Double(boostDeficitCount)
            : nil

        return TripSummary(
            durationSeconds: duration,
            distanceKm: distanceKm,
            maxSpeedKmh: speeds.max() ?? 0,
            avgSpeedKmh: avgSpeed,
            maxRPM: rpms.max() ?? 0,
            maxBoostRelativeBar: maxRelBoost,
            maxCoolantC: coolants.max() ?? 0,
            maxOilC: oils.max() ?? 0,
            maxTurbineC: turbines.max(),
            maxExhaustC: exhausts.max(),
            dpfRegenOccurred: regenHappened,
            startSootGrams: soots.first,
            endSootGrams: soots.last,
            minBatteryVoltage: volts.min(),
            estimatedFuelLiters: fuelLiters,
            avgLPer100Km: avgL100,
            fuelPricePerLiterTRY: fuelPriceTRY,
            estimatedCostTRY: estimatedCost,
            idleSeconds: idleSeconds,
            coldEngineRatio: coldRatio,
            maxRailBar: rails.max(),
            avgBoostDeficitMbar: avgBoostDeficit
        )
    }
}
