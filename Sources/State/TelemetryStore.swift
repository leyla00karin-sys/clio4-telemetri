import Combine
import Foundation
import SwiftUI
import UIKit
import UserNotifications

enum AppTab: Int, CaseIterable, Identifiable {
    case cockpit = 0
    case analysis = 1
    case vehicle = 2
    case charts = 3
    case sensors = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .cockpit: return "Kokpit"
        case .analysis: return "Analiz"
        case .vehicle: return "Araç"
        case .charts: return "Grafik"
        case .sensors: return "Sensörler"
        }
    }

    var icon: String {
        switch self {
        case .cockpit: return "speedometer"
        case .analysis: return "waveform.path.ecg"
        case .vehicle: return "car.front.waves.up"
        case .charts: return "chart.xyaxis.line"
        case .sensors: return "list.bullet.rectangle.portrait"
        }
    }
}

enum AnalysisSection: String, CaseIterable, Identifiable {
    case overview = "Özet"
    case dpf = "DPF"
    case injectors = "Enjektör"
    case battery = "Akü/EMM"

    var id: String { rawValue }
}

enum VehicleSection: String, CaseIterable, Identifiable {
    case park = "Park Radarı"
    case climateWinter = "Klima & Kışlık"
    case expertise = "Ekspertiz"
    case dtc = "Arıza Kodları"
    case identity = "ECU Kimlik"

    var id: String { rawValue }
}

enum PollingSpeed: String, CaseIterable, Identifiable {
    case high = "Yüksek (Canlı)"
    case balanced = "Dengeli"
    case eco = "Ekonomik"

    var id: String { rawValue }

    var interCyclePauseNs: UInt64 {
        switch self {
        case .high: return 10_000_000
        case .balanced: return 40_000_000
        case .eco: return 180_000_000
        }
    }
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting(String)
    case connectedBLE(String)
    case connectedDemo(DemoScenario)
    case error(String)

    var isConnected: Bool {
        switch self {
        case .connectedBLE, .connectedDemo: return true
        default: return false
        }
    }

    var isDemo: Bool {
        if case .connectedDemo = self { return true }
        return false
    }

    var badgeText: String {
        switch self {
        case .disconnected: return "Bağlı Değil"
        case .connecting(let name): return "Bağlanıyor: \(name)"
        case .connectedBLE(let name): return name
        case .connectedDemo(let s): return "DEMO: \(s.rawValue)"
        case .error(let msg): return "Hata: \(msg)"
        }
    }
}

@MainActor
final class TelemetryStore: ObservableObject {
    @Published var selectedTab: AppTab = .cockpit
    @Published var analysisSection: AnalysisSection = .overview
    @Published var vehicleSection: VehicleSection = .park

    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var readings: [String: SensorReading] = [:]
    @Published private(set) var history: [String: [TimeSeriesPoint]] = [:]
    @Published private(set) var analysis: VehicleAnalysisReport = TelemetryAnalyzer.analyze(readings: [:])
    @Published private(set) var obdLogs: [OBDLogEntry] = []
    @Published private(set) var pollCycleMs: Int = 0
    @Published private(set) var pollRateHz: Double = 0.0
    @Published private(set) var skippedECUCount: Int = 0

    @Published var pollingSpeed: PollingSpeed = .balanced
    @Published var keepScreenAwake: Bool = true {
        didSet { updateIdleTimer() }
    }
    @Published var demoScenario: DemoScenario = .normalDriving {
        didSet {
            simTransport?.scenario = demoScenario
            if case .connectedDemo = connectionState {
                connectionState = .connectedDemo(demoScenario)
            }
        }
    }

    private static let fuelPriceDefaultsKey = "clio4_fuel_price_try"
    @Published var fuelPricePerLiterTRY: Double = {
        let saved = UserDefaults.standard.double(forKey: fuelPriceDefaultsKey)
        return saved >= 1.0 && saved <= 500.0 ? saved : 46.50
    }() {
        didSet {
            let clamped = min(500.0, max(1.0, fuelPricePerLiterTRY))
            if clamped != fuelPricePerLiterTRY {
                fuelPricePerLiterTRY = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.fuelPriceDefaultsKey)
        }
    }
    @Published var completedTripForSummary: TripSession?
    @Published var isConnectionSheetPresented: Bool = false
    private var pendingTripSummary: TripSession?

    private static let autoRecordDefaultsKey = "clio4_auto_record_ble"
    @Published var autoRecordOnBLEConnect: Bool = {
        if UserDefaults.standard.object(forKey: autoRecordDefaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: autoRecordDefaultsKey)
    }() {
        didSet {
            UserDefaults.standard.set(autoRecordOnBLEConnect, forKey: Self.autoRecordDefaultsKey)
        }
    }
    @Published private(set) var hasGeminiAPIKey: Bool = KeychainSecretStore.loadGeminiKey() != nil

    @Published var watchedSensorID: String?
    @Published var selectedChartSensorIDs: [String] = [
        "ecm_rpm", "ecm_boost_abs", "ecm_rail_press", "ecm_dpf_temp"
    ]

    // On-demand Ekspertiz, DTC & ECU Kimlik
    @Published private(set) var isScanningExpertise: Bool = false
    @Published private(set) var lastExpertiseScanDate: Date?
    @Published private(set) var isScanningDTCs: Bool = false
    @Published private(set) var dtcScanProgressText: String = ""
    @Published private(set) var dtcReports: [ECUDTCReport] = []
    @Published private(set) var isScanningECUIdentities: Bool = false
    @Published private(set) var ecuIdentityProgressText: String = ""
    @Published private(set) var ecuIdentityRecords: [ECUIdentityRecord] = []
    @Published private(set) var lastECUIdentityScanDate: Date?

    // BLE, TripRecorder & Mi Band 6 alt yöneticileri
    let bleTransport = BLEELM327Transport()
    let tripRecorder = TripRecorder()
    let miBandBridge = MiBandBridge()

    @Published private(set) var isAppInBackground: Bool = false

    var isMiBandAnyFeatureEnabled: Bool {
        miBandBridge.isLiveStreamEnabled || miBandBridge.periodicSummaryMinutes > 0 || miBandBridge.isThresholdAlertsEnabled
    }

    private var simTransport: SimulatedELM327Transport?
    private var session: ELM327Session?
    private var pollingTask: Task<Void, Never>?
    private var recordingTask: Task<Void, Never>?
    private var identityScanTask: Task<Void, Never>?
    private var wasRegenActive: Bool = false
    private var cancellables = Set<AnyCancellable>()

    private let maxHistoryPoints = 180

    func isReadingStale(_ sensorID: String, maxAge: TimeInterval = 8.0) -> Bool {
        guard let reading = readings[sensorID] else { return false }
        return Date().timeIntervalSince(reading.timestamp) > maxAge
    }

    init() {
        bleTransport.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                self?.handleUnexpectedBLEDisconnect()
            }
        }

        // Alt yayıncıların değişikliklerini Root View'a aktar
        bleTransport.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        tripRecorder.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        miBandBridge.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func setAppInBackground(_ inBackground: Bool) {
        isAppInBackground = inBackground
    }

    func setMiBandLiveStreamEnabled(_ enabled: Bool) {
        miBandBridge.isLiveStreamEnabled = enabled
        miBandBridge.syncActivation(isOBDConnected: connectionState.isConnected)
        pushCurrentMiBandSnapshot(force: true)
    }

    func toggleMiBandLiveStream() {
        setMiBandLiveStreamEnabled(!miBandBridge.isLiveStreamEnabled)
    }

    func pushCurrentMiBandSnapshot(force: Bool = false) {
        let snapshot = MiBandSnapshot(
            coolantC: readings["ecm_coolant_temp"]?.value,
            dpfTempC: readings["ecm_dpf_temp"]?.value,
            turbineTempC: readings["ecm_turbine_temp"]?.value,
            dpfSootG: readings["ecm_dpf_soot"]?.value,
            dpfDiffMbar: readings["ecm_dpf_diff_press"]?.value,
            rpm: readings["ecm_rpm"]?.value,
            batteryV: analysis.battery.voltageV ?? analysis.battery.fallbackVoltageV,
            isRegenActive: analysis.dpf.isRegenActive,
            isConnected: connectionState.isConnected
        )
        miBandBridge.update(snapshot: snapshot, forceNowPlaying: force)
    }

    // MARK: - Bağlantı Yönetimi

    func connectToBLEDevice(_ device: DiscoveredBLEDevice) {
        Task {
            await disconnect()
            connectionState = .connecting(device.name)
            do {
                try await bleTransport.connect(to: device.id)
                let newSession = ELM327Session(transport: bleTransport)
                try await newSession.initializeAdapter()
                self.session = newSession
                self.connectionState = .connectedBLE(device.name)
                updateIdleTimer()
                miBandBridge.syncActivation(isOBDConnected: true)
                pushCurrentMiBandSnapshot(force: true)
                startPollingLoop()
                if autoRecordOnBLEConnect && !tripRecorder.isRecording {
                    tripRecorder.startRecording(isDemo: false)
                    startRecordingTimer()
                }
            } catch {
                await bleTransport.disconnect()
                self.connectionState = .error(error.localizedDescription)
                updateIdleTimer()
            }
        }
    }

    func startDemoMode(scenario: DemoScenario? = nil) {
        Task {
            await disconnect()
            if let scenario {
                self.demoScenario = scenario
            }
            let sim = SimulatedELM327Transport()
            sim.scenario = self.demoScenario
            self.simTransport = sim
            let newSession = ELM327Session(transport: sim)
            do {
                try await newSession.initializeAdapter()
                self.session = newSession
                self.connectionState = .connectedDemo(self.demoScenario)
                updateIdleTimer()
                miBandBridge.syncActivation(isOBDConnected: true)
                pushCurrentMiBandSnapshot(force: true)
                startPollingLoop()
            } catch {
                self.connectionState = .error(error.localizedDescription)
            }
        }
    }

    func disconnect() async {
        identityScanTask?.cancel()
        identityScanTask = nil
        isScanningECUIdentities = false
        ecuIdentityProgressText = ""
        pollingTask?.cancel()
        pollingTask = nil
        stopRecordingTimer()
        if tripRecorder.isRecording {
            if let finished = tripRecorder.stopRecording(fuelPriceTRY: fuelPricePerLiterTRY) {
                queueOrPresentTripSummary(finished)
            }
        }
        await bleTransport.disconnect()
        await simTransport?.disconnect()
        simTransport = nil
        session = nil
        connectionState = .disconnected
        pollCycleMs = 0
        pollRateHz = 0.0
        skippedECUCount = 0
        wasRegenActive = false
        miBandBridge.resetSessionState()
        updateIdleTimer()
    }

    private func handleUnexpectedBLEDisconnect() {
        if case .connectedBLE = connectionState {
            identityScanTask?.cancel()
            identityScanTask = nil
            isScanningECUIdentities = false
            ecuIdentityProgressText = ""
            pollingTask?.cancel()
            pollingTask = nil
            stopRecordingTimer()
            if tripRecorder.isRecording {
                if let finished = tripRecorder.stopRecording(fuelPriceTRY: fuelPricePerLiterTRY) {
                    queueOrPresentTripSummary(finished)
                }
            }
            session = nil
            pollCycleMs = 0
            pollRateHz = 0.0
            skippedECUCount = 0
            connectionState = .error("BLE bağlantısı kesildi")
            miBandBridge.resetSessionState()
            updateIdleTimer()
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake && connectionState.isConnected
    }

    // MARK: - Kayıt Kontrolleri

    func toggleRecording() {
        if tripRecorder.isRecording {
            stopRecordingTimer()
            if let finished = tripRecorder.stopRecording(fuelPriceTRY: fuelPricePerLiterTRY) {
                queueOrPresentTripSummary(finished)
            }
        } else {
            tripRecorder.startRecording(isDemo: connectionState.isDemo)
            startRecordingTimer()
        }
    }

    private func queueOrPresentTripSummary(_ trip: TripSession) {
        if isConnectionSheetPresented {
            pendingTripSummary = trip
        } else {
            completedTripForSummary = trip
        }
    }

    func presentPendingTripSummaryIfNeeded() {
        if let pending = pendingTripSummary {
            pendingTripSummary = nil
            completedTripForSummary = pending
        }
    }

    func saveGeminiAPIKey(_ key: String) -> Bool {
        let saved = KeychainSecretStore.saveGeminiKey(key)
        hasGeminiAPIKey = KeychainSecretStore.loadGeminiKey() != nil
        return saved
    }

    func clearGeminiAPIKey() {
        KeychainSecretStore.deleteGeminiKey()
        hasGeminiAPIKey = false
    }

    func currentGeminiAPIKey() -> String? {
        KeychainSecretStore.loadGeminiKey()
    }

    private func startRecordingTimer() {
        recordingTask?.cancel()
        recordingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.tripRecorder.isRecording else { break }
                self.tripRecorder.recordSnapshot(readings: self.readings)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTask?.cancel()
        recordingTask = nil
    }

    // MARK: - On-Demand Taramalar

    func runExpertiseScan() {
        guard let session, connectionState.isConnected, !isScanningExpertise else { return }
        isScanningExpertise = true
        Task {
            let ids = SensorCatalog.allSensors
                .filter { $0.category == .expertise || $0.id.hasPrefix("ecm_dpf_int_") || $0.id == "ecm_total_starts" || $0.id == "ecm_dpf_regen_ok_cnt" || $0.id == "ecm_dpf_regen_fail_cnt" || $0.id == "emm_total_starts" || $0.id == "emm_normal_starts" || $0.id == "emm_ss_starts" }
                .map(\.id)
            let groups = SensorCatalog.pollGroups(for: ids)
            for group in groups {
                let batch = await session.pollGroup(group, bypassCooldown: true)
                applyReadings(batch)
            }
            self.lastExpertiseScanDate = Date()
            self.isScanningExpertise = false
        }
    }

    func runDTCScan() {
        guard let session, connectionState.isConnected, !isScanningDTCs else { return }
        isScanningDTCs = true
        dtcScanProgressText = "Tarama başlatılıyor..."
        Task {
            let reports = await session.scanAllDTCs { ecu, idx, total in
                Task { @MainActor [weak self] in
                    self?.dtcScanProgressText = "\(ecu.shortName) okunuyor (\(idx)/\(total))..."
                }
            }
            self.dtcReports = reports
            self.isScanningDTCs = false
            self.dtcScanProgressText = ""
            self.obdLogs = await session.recentLogs()
        }
    }

    func scanECUIdentities() {
        guard let session,
              connectionState.isConnected,
              !isScanningECUIdentities,
              !isScanningDTCs,
              !isScanningExpertise else { return }

        isScanningECUIdentities = true
        ecuIdentityProgressText = "Kimlik taraması başlatılıyor..."

        identityScanTask?.cancel()
        identityScanTask = Task { [weak self] in
            guard let self else { return }

            // Canlı polling döngüsünü temizce duraklat (ELM327 actor reentrancy / CAN başlık çakışmasını önler)
            let previousPolling = self.pollingTask
            previousPolling?.cancel()
            self.pollingTask = nil
            await previousPolling?.value

            defer {
                self.isScanningECUIdentities = false
                self.ecuIdentityProgressText = ""
                self.identityScanTask = nil
                if self.connectionState.isConnected && self.pollingTask == nil {
                    self.startPollingLoop()
                }
            }

            guard !Task.isCancelled, self.connectionState.isConnected else { return }

            let records = await session.scanAllECUIdentities { ecu, idx, total in
                Task { @MainActor [weak self] in
                    self?.ecuIdentityProgressText = "\(ecu.shortName) kimliği okunuyor (\(idx)/\(total))..."
                }
            }

            guard !Task.isCancelled else { return }
            self.ecuIdentityRecords = records
            self.lastECUIdentityScanDate = Date()
            self.obdLogs = await session.recentLogs()
        }
    }

    func refreshLogs() {
        guard let session else { return }
        Task {
            self.obdLogs = await session.recentLogs()
        }
    }

    // MARK: - Akıllı Öncelikli Polling Zamanlayıcısı

    private func startPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            guard let self else { return }
            var cycleIndex = 0
            while !Task.isCancelled {
                guard let session = self.session, self.connectionState.isConnected else { break }

                let cycleStart = Date()
                let groups = self.groupsForCurrentCycle(cycleIndex: cycleIndex)
                for group in groups {
                    if Task.isCancelled { break }
                    let result = await session.pollGroup(group)
                    if !result.isEmpty {
                        self.applyReadings(result)
                    }
                }

                let elapsedSec = max(0.001, Date().timeIntervalSince(cycleStart))
                self.pollCycleMs = Int((elapsedSec * 1000.0).rounded())
                self.pollRateHz = 1.0 / elapsedSec
                self.skippedECUCount = await session.activeCooldownECUCount()

                if cycleIndex % 4 == 0 {
                    self.obdLogs = await session.recentLogs()
                }

                cycleIndex += 1
                let pauseNs = isPocketBackgroundPollingActive
                    ? 900_000_000
                    : self.pollingSpeed.interCyclePauseNs
                try? await Task.sleep(nanoseconds: pauseNs)
            }
        }
    }

    private var isPocketBackgroundPollingActive: Bool {
        isAppInBackground && miBandBridge.isPocketPollingOnlyInBackground && isMiBandAnyFeatureEnabled
    }

    private func groupsForCurrentCycle(cycleIndex: Int) -> [SensorPollGroup] {
        if isPocketBackgroundPollingActive {
            var pocketIDs = ["ecm_coolant_temp", "ecm_dpf_temp", "ecm_turbine_temp"]
            if cycleIndex % 3 == 0 {
                pocketIDs.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_diff_press", "ecm_comb_mode",
                    "ecm_dpf_state", "ecm_rpm", "ecm_batt_voltage"
                ])
            }
            return SensorCatalog.pollGroups(for: pocketIDs)
        }

        var targetIDs: [String] = []

        // Eğer kullanıcı tek bir sensör müfettişi açtıysa onu yüksek öncelikte tut
        if let watched = watchedSensorID {
            targetIDs.append(watched)
        }

        switch selectedTab {
        case .cockpit:
            // Kokpit hızlı döngü: SADECE ECM (7E0) — normal sürüşte SIFIR CAN header değişimi!
            targetIDs.append(contentsOf: [
                "ecm_rpm", "ecm_speed", "ecm_gear", "ecm_boost_abs", "ecm_boost_target",
                "ecm_rail_press", "ecm_fuel_qty", "ecm_pedal_pos", "ecm_engine_load"
            ])
            if cycleIndex % 3 == 0 {
                targetIDs.append(contentsOf: [
                    "ecm_coolant_temp", "ecm_turbine_temp", "ecm_intake_temp",
                    "ecm_dpf_soot", "ecm_dpf_temp", "ecm_dpf_diff_press",
                    "ecm_comb_mode", "ecm_dpf_state", "ecm_oil_dilution", "ecm_slope_pct"
                ])
            }
            // Atmosfer basıncı (ilk saniyede kilitlenir) + Cluster (743) depo yakıtı & dış sıcaklık her 25 döngüde bir
            if cycleIndex % 25 == 0 {
                targetIDs.append(contentsOf: ["ecm_atmo_press", "cluster_fuel_l2", "cluster_ambient_temp"])
            }

        case .analysis:
            switch analysisSection {
            case .overview:
                targetIDs.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_temp", "ecm_dpf_diff_press", "ecm_comb_mode", "ecm_dpf_state",
                    "ecm_oil_dilution", "ecm_zfc_1", "ecm_zfc_2", "ecm_zfc_3", "ecm_zfc_4",
                    "ecm_inj_bal_1", "ecm_inj_bal_2", "ecm_inj_bal_3", "ecm_inj_bal_4",
                    "ecm_coolant_temp", "ecm_turbine_temp", "ecm_batt_voltage", "ecm_batt_soc"
                ])
                if cycleIndex % 2 == 0 {
                    targetIDs.append(contentsOf: [
                        "bcm_voltage", "bcm_soc", "bcm_batt_current", "bcm_alt_load", "bcm_crank_min_v", "bcm_sof_status"
                    ])
                }
            case .dpf:
                targetIDs.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_regen_rem_soot", "ecm_dpf_temp", "ecm_dpf_diff_press",
                    "ecm_comb_mode", "ecm_dpf_state",
                    "ecm_oil_dilution", "ecm_egr_cmd", "ecm_nox_mass", "ecm_nox_since_dpf"
                ])
                if cycleIndex % 15 == 0 {
                    targetIDs.append(contentsOf: [
                        "ecm_dpf_int_1", "ecm_dpf_int_2", "ecm_dpf_int_3", "ecm_dpf_int_4", "ecm_dpf_int_5",
                        "ecm_dpf_int_6", "ecm_dpf_int_7", "ecm_dpf_int_8", "ecm_dpf_int_9", "ecm_dpf_int_10",
                        "ecm_nox_purge_total", "ecm_dpf_regen_ok_cnt", "ecm_dpf_regen_fail_cnt"
                    ])
                }
            case .injectors:
                targetIDs.append(contentsOf: [
                    "ecm_inj_bal_1", "ecm_inj_bal_2", "ecm_inj_bal_3", "ecm_inj_bal_4",
                    "ecm_zfc_1", "ecm_zfc_2", "ecm_zfc_3", "ecm_zfc_4",
                    "ecm_rail_press", "ecm_rail_target", "ecm_rpm", "ecm_fuel_qty"
                ])
            case .battery:
                targetIDs.append(contentsOf: [
                    "ecm_batt_voltage", "ecm_batt_soc", "ecm_alt_power_w",
                    "bcm_voltage", "bcm_soc", "bcm_batt_current", "bcm_alt_load",
                    "bcm_sleep_v", "bcm_crank_min_v", "bcm_battery_temp"
                ])
                if cycleIndex % 4 == 0 {
                    targetIDs.append(contentsOf: ["ecm_total_starts", "cluster_voltage", "bcm_sof_status"])
                }
            }

        case .vehicle:
            switch vehicleSection {
            case .park:
                targetIDs.append(contentsOf: [
                    "park_closest", "park_sd", "park_si", "park_sgi", "park_sgd",
                    "emm_reverse_sw", "cluster_handbrake"
                ])
            case .climateWinter:
                targetIDs.append(contentsOf: [
                    "caman_evap_temp", "caman_comp_watts",
                    "ecm_ptc_watts", "ecm_ptc_stage", "ecm_glow_pwm",
                    "ecm_fan_pwm", "ecm_fan_stage1", "ecm_fan_stage2",
                    "ecm_egr_pump_pwm", "ecm_coolant_temp", "cluster_ambient_temp"
                ])
            case .expertise:
                targetIDs.append(contentsOf: [
                    "medianav_voltage", "medianav_gps_sats", "medianav_fm_signal"
                ])
            case .dtc:
                targetIDs.append(contentsOf: ["ecm_rpm", "ecm_batt_voltage"])
            case .identity:
                targetIDs.append(contentsOf: ["ecm_rpm", "ecm_batt_voltage"])
            }

        case .charts:
            targetIDs.append(contentsOf: selectedChartSensorIDs)
            if !targetIDs.contains("ecm_atmo_press") {
                targetIDs.append("ecm_atmo_press")
            }

        case .sensors:
            if watchedSensorID == nil {
                targetIDs.append(contentsOf: ["ecm_rpm", "ecm_speed", "ecm_coolant_temp", "ecm_batt_voltage"])
            }
        }

        // Bileklik akışı veya periyodik özet aktifken ön planda hangi sekme açık olursa olsun 3 hedef sıcaklığı taze tut
        if (miBandBridge.isLiveStreamEnabled || miBandBridge.periodicSummaryMinutes > 0) && cycleIndex % 2 == 0 {
            targetIDs.append(contentsOf: ["ecm_coolant_temp", "ecm_dpf_temp", "ecm_turbine_temp"])
        }

        // Arka plan kritik gözcüler (yalnızca ECM 7E0 — başka ECU'ya geçip hattı yavaşlatmaz)
        if selectedTab != .cockpit && cycleIndex % 6 == 1 {
            targetIDs.append(contentsOf: [
                "ecm_comb_mode", "ecm_dpf_state", "ecm_dpf_temp", "ecm_dpf_soot", "ecm_coolant_temp", "ecm_turbine_temp"
            ])
        }

        return SensorCatalog.pollGroups(for: targetIDs)
    }

    private func applyReadings(_ batch: [SensorReading]) {
        for item in batch {
            readings[item.sensorID] = item
            var pts = history[item.sensorID] ?? []
            pts.append(TimeSeriesPoint(timestamp: item.timestamp, value: item.value))
            if pts.count > maxHistoryPoints {
                pts.removeFirst(pts.count - maxHistoryPoints)
            }
            history[item.sensorID] = pts
        }

        // 222806 (mg/strk) + RPM -> anlık saatlik yakıt tüketimi (L/h) türet (4 silindir 4 zamanlı dizel, 835 g/L)
        if batch.contains(where: { $0.sensorID == "ecm_fuel_qty" || $0.sensorID == "ecm_rpm" }),
           let qty = readings["ecm_fuel_qty"],
           let rpm = readings["ecm_rpm"],
           abs(qty.timestamp.timeIntervalSince(rpm.timestamp)) < 5.0 {
            let lph = max(0.0, (qty.value * rpm.value * 120.0) / 835_000.0)
            let synthTS = max(qty.timestamp, rpm.timestamp)
            let synth = SensorReading(sensorID: "ecm_fuel_rate", value: lph, rawBytes: qty.rawBytes, timestamp: synthTS)
            readings["ecm_fuel_rate"] = synth
            var pts = history["ecm_fuel_rate"] ?? []
            pts.append(TimeSeriesPoint(timestamp: synthTS, value: lph))
            if pts.count > maxHistoryPoints {
                pts.removeFirst(pts.count - maxHistoryPoints)
            }
            history["ecm_fuel_rate"] = pts
        }

        analysis = TelemetryAnalyzer.analyze(readings: readings)

        // DPF Rejenerasyonu yeni başladıysa dokunsal geri bildirim + bildirim
        let regenNow = analysis.dpf.isRegenActive
        if regenNow && !wasRegenActive {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.warning)
            sendLocalDPFNotification()
        }
        wasRegenActive = regenNow

        pushCurrentMiBandSnapshot(force: false)
    }

    private func sendLocalDPFNotification() {
        let content = UNMutableNotificationContent()
        content.title = "Clio4 DPF Rejenerasyonu Başladı"
        content.body = String(
            format: "Egzoz sıcaklığı %.0f °C. Rejen tamamlanana kadar motoru stop etmeyin.",
            analysis.dpf.exhaustTempC ?? 600
        )
        content.sound = .default
        let req = UNNotificationRequest(identifier: "dpf_regen_alert", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
