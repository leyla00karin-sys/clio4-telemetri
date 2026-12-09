import Foundation

final class TripRecorder: ObservableObject {
    @Published private(set) var isRecording: Bool = false
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var sampleCount: Int = 0
    @Published private(set) var savedTrips: [TripSession] = []

    private var startedAt: Date?
    private var isDemoSession: Bool = false
    private var activeSamples: [TripSample] = []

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
        elapsedSeconds = 0
        sampleCount = 0
        isRecording = true
    }

    func recordSnapshot(readings: [String: SensorReading]) {
        guard isRecording, let started = startedAt else { return }
        let now = Date()
        let numericMap = readings.mapValues(\.value)
        activeSamples.append(TripSample(timestamp: now, values: numericMap))
        sampleCount = activeSamples.count
        elapsedSeconds = now.timeIntervalSince(started)
    }

    @discardableResult
    func stopRecording() -> TripSession? {
        guard isRecording, let started = startedAt else { return nil }
        let ended = Date()
        isRecording = false

        guard !activeSamples.isEmpty else {
            elapsedSeconds = 0
            sampleCount = 0
            return nil
        }

        let summary = buildSummary(samples: activeSamples, duration: max(1, ended.timeIntervalSince(started)))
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

    func deleteTrip(_ trip: TripSession) {
        let url = tripsDirectory.appendingPathComponent("\(trip.id.uuidString).json")
        try? FileManager.default.removeItem(at: url)
        savedTrips.removeAll { $0.id == trip.id }
    }

    func exportCSVFile(for trip: TripSession) -> URL? {
        let safeName = "Clio4_\(Int(trip.startedAt.timeIntervalSince1970)).csv"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        do {
            try trip.toCSV().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    func exportJSONFile(for trip: TripSession) -> URL? {
        let safeName = "Clio4_\(Int(trip.startedAt.timeIntervalSince1970)).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        do {
            let data = try trip.toJSONData()
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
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

    private func buildSummary(samples: [TripSample], duration: TimeInterval) -> TripSummary {
        let speeds = samples.compactMap { $0.values["ecm_speed"] }
        let rpms = samples.compactMap { $0.values["ecm_rpm"] }
        let coolants = samples.compactMap { $0.values["ecm_coolant_temp"] }
        let oils = samples.compactMap { $0.values["ecm_oil_temp"] }
        let soots = samples.compactMap { $0.values["ecm_dpf_soot"] }
        let volts = samples.compactMap { $0.values["emm_voltage"] }

        var maxRelBoost = 0.0
        for s in samples {
            if let b = s.values["ecm_boost_abs"] {
                let atmo = s.values["ecm_atmo_press"] ?? 1013.0
                maxRelBoost = max(maxRelBoost, (b - atmo) / 1000.0)
            }
        }

        let regenHappened = samples.contains {
            ($0.values["ecm_dpf_regen_auth"] ?? 0) >= 0.5 || ($0.values["ecm_dpf_temp"] ?? 0) > 530
        }

        var fuelLiters = 0.0
        if samples.count >= 2 {
            for i in 1..<samples.count {
                let dtHours = samples[i].timestamp.timeIntervalSince(samples[i - 1].timestamp) / 3600.0
                let rate = samples[i].values["ecm_fuel_rate"] ?? 0
                fuelLiters += rate * dtHours
            }
        }

        return TripSummary(
            durationSeconds: duration,
            maxSpeedKmh: speeds.max() ?? 0,
            avgSpeedKmh: speeds.isEmpty ? 0 : speeds.reduce(0, +) / Double(speeds.count),
            maxRPM: rpms.max() ?? 0,
            maxBoostRelativeBar: maxRelBoost,
            maxCoolantC: coolants.max() ?? 0,
            maxOilC: oils.max() ?? 0,
            dpfRegenOccurred: regenHappened,
            startSootGrams: soots.first,
            endSootGrams: soots.last,
            minBatteryVoltage: volts.min(),
            estimatedFuelLiters: fuelLiters
        )
    }
}
