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
        case .vehicle: return "car.fill"
        case .charts: return "chart.xyaxis.line"
        case .sensors: return "list.bullet.rectangle.portrait"
        }
    }
}

enum AnalysisSection: String, CaseIterable, Identifiable {
    case overview = "Özet"
    case dpf = "DPF"
    case injectors = "Enjektör"
    case battery = "Akü & Şarj"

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
        case .high: return 5_000_000
        case .balanced: return 15_000_000
        case .eco: return 150_000_000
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
    @Published var selectedTab: AppTab = .cockpit {
        didSet {
            extraTabInterleaveCursor = 0
            if selectedTab != .sensors {
                watchedSensorID = nil
            }
        }
    }
    @Published var analysisSection: AnalysisSection = .overview {
        didSet { extraTabInterleaveCursor = 0 }
    }
    @Published var vehicleSection: VehicleSection = .park {
        didSet { extraTabInterleaveCursor = 0 }
    }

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
            simTransport?.applyScenario(demoScenario)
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

    private static let multiDIDOptDefaultsKey = "clio4_uds_multidid_opt"
    @Published var udsMultiDIDOptimizationEnabled: Bool = {
        if UserDefaults.standard.object(forKey: multiDIDOptDefaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: multiDIDOptDefaultsKey)
    }() {
        didSet {
            UserDefaults.standard.set(udsMultiDIDOptimizationEnabled, forKey: Self.multiDIDOptDefaultsKey)
        }
    }

    @Published private(set) var isELMConnected: Bool = false
    @Published private(set) var isECUConnected: Bool = false
    @Published private(set) var quickECMSummary: QuickECMSummary?
    @Published private(set) var hasGeminiAPIKey: Bool = KeychainSecretStore.loadGeminiKey() != nil

    @Published var watchedSensorID: String?
    @Published var selectedChartSensorIDs: [String] = [
        "ecm_boost_abs", "ecm_boost_target", "ecm_rail_press"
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

    // SC017 Statik DPF Servis Rejenerasyonu Sihirbazı Durumu
    @Published var isDPFServiceSheetPresented: Bool = false
    @Published private(set) var dpfWizardStage: DPFServiceWizardStage = .safetyChecklist
    @Published private(set) var isPreparingDPFSession: Bool = false
    @Published private(set) var dpfServiceECUCompatible: Bool = false
    @Published private(set) var dpfServiceSoftwareLabel: String?
    @Published private(set) var dpfServiceElapsedSeconds: Int = 0
    @Published private(set) var dpfServiceErrorBanner: String?

    // BLE ve TripRecorder alt yöneticileri
    let bleTransport = BLEELM327Transport()
    let tripRecorder = TripRecorder()

    private var simTransport: SimulatedELM327Transport?
    private var session: ELM327Session?
    private var pollingTask: Task<Void, Never>?
    private var recordingTask: Task<Void, Never>?
    private var onDemandScanTask: Task<Void, Never>?
    private var dpfWizardTask: Task<Void, Never>?
    private var dpfRegenStartedAt: Date?
    private var dpfHasObservedActivePhase: Bool = false
    private var autoConnectTask: Task<Void, Never>?
    private var wasRegenActive: Bool = false
    private var extraTabInterleaveCursor: Int = 0
    private var cancellables = Set<AnyCancellable>()

    private let maxHistoryPoints = 180

    private func clearVolatileSessionData() {
        readings.removeAll()
        history.removeAll()
        analysis = TelemetryAnalyzer.analyze(readings: [:])
        obdLogs.removeAll()
        dtcReports.removeAll()
        ecuIdentityRecords.removeAll()
        lastExpertiseScanDate = nil
        lastECUIdentityScanDate = nil
        wasRegenActive = false
        extraTabInterleaveCursor = 0
        pollCycleMs = 0
        pollRateHz = 0.0
        skippedECUCount = 0
    }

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
    }

    // MARK: - Bağlantı Yönetimi

    static let preferredBLEDeviceName = "IOS-Vlink"

    /// Sabit adaptöre (`IOS-Vlink`) tek dokunuşla tarayıp otomatik bağlanır
    func connectToPreferredBLEDevice(timeout: TimeInterval = 10.0) {
        autoConnectTask?.cancel()
        autoConnectTask = Task { [weak self] in
            guard let self else { return }
            await self.disconnect(cancelAutoConnect: false)
            guard !Task.isCancelled else { return }

            let targetName = Self.preferredBLEDeviceName
            var failedStaleID: UUID?
            if let existing = self.bleTransport.discoveredDevices.first(where: {
                $0.name.localizedCaseInsensitiveContains(targetName)
            }) {
                // Önbellekteki cihazla tek hızlı deneme yap; bayatsa anında taze BLE taramasına düş
                if await self.performBLEConnect(to: existing, maxAttempts: 1) {
                    return
                }
                failedStaleID = existing.id
                guard !Task.isCancelled else { return }
            }

            self.connectionState = .connecting("\(targetName) aranıyor...")
            self.bleTransport.startScan()

            let deadline = Date().addingTimeInterval(timeout)
            while !Task.isCancelled && Date() < deadline {
                if let match = self.bleTransport.discoveredDevices.first(where: {
                    $0.name.localizedCaseInsensitiveContains(targetName) && $0.id != failedStaleID
                }) ?? (Date().addingTimeInterval(timeout * 0.5) < deadline ? nil : self.bleTransport.discoveredDevices.first(where: {
                    $0.name.localizedCaseInsensitiveContains(targetName)
                })) {
                    self.bleTransport.stopScan()
                    _ = await self.performBLEConnect(to: match, maxAttempts: 2)
                    return
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }

            guard !Task.isCancelled else { return }
            self.bleTransport.stopScan()
            self.connectionState = .error("\(targetName) bulunamadı (Kontak açık mı?)")
            self.updateIdleTimer()
        }
    }

    func connectToBLEDevice(_ device: DiscoveredBLEDevice) {
        autoConnectTask?.cancel()
        autoConnectTask = nil
        Task {
            await disconnect()
            await performBLEConnect(to: device)
        }
    }

    @discardableResult
    private func performBLEConnect(to device: DiscoveredBLEDevice, maxAttempts: Int = 3) async -> Bool {
        var lastError: Error?
        let attempts = max(1, maxAttempts)

        for attempt in 1...attempts {
            guard !Task.isCancelled else { return false }
            let statusLabel = attempt > 1 ? "\(device.name) (\(attempt)/\(attempts))" : device.name
            connectionState = .connecting(statusLabel)

            do {
                try await bleTransport.connect(to: device.id)
                let newSession = ELM327Session(transport: bleTransport)
                try await newSession.initializeAdapter()
                clearVolatileSessionData()
                self.session = newSession
                self.isELMConnected = true

                let summary = await newSession.readQuickECMSummary()
                self.quickECMSummary = summary
                self.isECUConnected = summary.isECUConnected

                self.connectionState = .connectedBLE(device.name)
                updateIdleTimer()
                startPollingLoop()
                if autoRecordOnBLEConnect && !tripRecorder.isRecording {
                    tripRecorder.startRecording(isDemo: false)
                    startRecordingTimer()
                }
                return true
            } catch {
                lastError = error
                self.isELMConnected = false
                self.isECUConnected = false
                await bleTransport.disconnect()
                if attempt < attempts && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            }
        }

        self.connectionState = .error(lastError?.localizedDescription ?? "Adaptör bağlantısı kurulamadı")
        updateIdleTimer()
        return false
    }

    func startDemoMode(scenario: DemoScenario? = nil) {
        Task {
            await disconnect()
            clearVolatileSessionData()
            if let scenario {
                self.demoScenario = scenario
            }
            let sim = SimulatedELM327Transport()
            sim.applyScenario(self.demoScenario)
            self.simTransport = sim
            let newSession = ELM327Session(transport: sim)
            do {
                try await newSession.initializeAdapter()
                self.session = newSession
                self.isELMConnected = true
                let summary = await newSession.readQuickECMSummary()
                self.quickECMSummary = summary
                self.isECUConnected = summary.isECUConnected
                self.connectionState = .connectedDemo(self.demoScenario)
                updateIdleTimer()
                startPollingLoop()
            } catch {
                self.connectionState = .error(error.localizedDescription)
            }
        }
    }

    func disconnect(cancelAutoConnect: Bool = true) async {
        if cancelAutoConnect {
            autoConnectTask?.cancel()
            autoConnectTask = nil
        }
        bleTransport.stopScan()
        let prevDPFWizard = dpfWizardTask
        prevDPFWizard?.cancel()
        dpfWizardTask = nil
        await prevDPFWizard?.value
        isPreparingDPFSession = false
        dpfServiceECUCompatible = false
        dpfServiceSoftwareLabel = nil
        if isDPFServiceSheetPresented {
            isDPFServiceSheetPresented = false
        }
        dpfWizardStage = .safetyChecklist
        let prevOnDemand = onDemandScanTask
        prevOnDemand?.cancel()
        onDemandScanTask = nil
        await prevOnDemand?.value
        isScanningExpertise = false
        isScanningDTCs = false
        dtcScanProgressText = ""
        isScanningECUIdentities = false
        ecuIdentityProgressText = ""
        let prevPolling = pollingTask
        prevPolling?.cancel()
        pollingTask = nil
        await prevPolling?.value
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
        isELMConnected = false
        isECUConnected = false
        quickECMSummary = nil
        connectionState = .disconnected
        pollCycleMs = 0
        pollRateHz = 0.0
        skippedECUCount = 0
        wasRegenActive = false
        updateIdleTimer()
    }

    private func handleUnexpectedBLEDisconnect() {
        if case .connectedBLE = connectionState {
            dpfWizardTask?.cancel()
            dpfWizardTask = nil
            isPreparingDPFSession = false
            if isDPFServiceSheetPresented && dpfWizardStage.isLockedAgainstDismiss {
                dpfWizardStage = .completedFailure(
                    "Adaptör BLE bağlantısı kesildi! Motor yüksek devirde çalışmaya devam ediyorsa acil durdurmak için aracın START/STOP marş butonuna 2 kez kısa basın (< 3 sn), kontağı kapatın ve tekrar açmadan önce 9 dakika bekleyin."
                )
            }
            onDemandScanTask?.cancel()
            onDemandScanTask = nil
            isScanningExpertise = false
            isScanningDTCs = false
            dtcScanProgressText = ""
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
            isELMConnected = false
            isECUConnected = false
            quickECMSummary = nil
            pollCycleMs = 0
            pollRateHz = 0.0
            skippedECUCount = 0
            connectionState = .error("BLE bağlantısı kesildi")
            updateIdleTimer()
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (keepScreenAwake && connectionState.isConnected) || isDPFServiceSheetPresented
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
        if isConnectionSheetPresented || isDPFServiceSheetPresented {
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

    // MARK: - On-Demand Taramalar (Ortak İptal Edilebilir Görev & Oturum Kimlik Korumalı)

    private var isAnyOnDemandScanActive: Bool {
        isScanningExpertise || isScanningDTCs || isScanningECUIdentities || isDPFServiceSheetPresented
    }

    func runExpertiseScan() {
        guard let activeSession = session,
              connectionState.isConnected,
              !isAnyOnDemandScanActive else { return }

        isScanningExpertise = true
        onDemandScanTask?.cancel()
        let taskID = UUID()
        onDemandScanTask = Task { [weak self] in
            guard let self else { return }

            let previousPolling = self.pollingTask
            previousPolling?.cancel()
            self.pollingTask = nil
            await previousPolling?.value

            defer {
                if self.session === activeSession {
                    self.isScanningExpertise = false
                    if self.connectionState.isConnected && self.pollingTask == nil {
                        self.startPollingLoop()
                    }
                }
                _ = taskID
            }

            guard !Task.isCancelled, self.session === activeSession, self.connectionState.isConnected else { return }

            let ids = SensorCatalog.allSensors
                .filter {
                    $0.category == .expertise
                        || $0.id.hasPrefix("ecm_dpf_int_")
                        || $0.id == "ecm_total_starts"
                        || $0.id == "ecm_dpf_regen_ok_cnt"
                        || $0.id == "ecm_dpf_regen_fail_cnt"
                        || $0.id == "ecm_water_in_diesel"
                        || $0.id == "cluster_brake_fluid_min"
                        || $0.id == "emm_total_starts"
                        || $0.id == "emm_normal_starts"
                        || $0.id == "emm_ss_starts"
                }
                .map(\.id)
            let groups = SensorCatalog.pollGroups(for: ids)
            for group in groups {
                guard !Task.isCancelled, self.session === activeSession else { return }
                let batch = await activeSession.pollGroup(group, bypassCooldown: true)
                guard !Task.isCancelled, self.session === activeSession else { return }
                if !batch.isEmpty {
                    self.applyReadings(batch)
                }
            }
            guard !Task.isCancelled, self.session === activeSession else { return }
            self.lastExpertiseScanDate = Date()
            self.obdLogs = await activeSession.recentLogs()
        }
    }

    func runDTCScan() {
        guard let activeSession = session,
              connectionState.isConnected,
              !isAnyOnDemandScanActive else { return }

        isScanningDTCs = true
        dtcScanProgressText = "Tarama başlatılıyor..."
        onDemandScanTask?.cancel()
        onDemandScanTask = Task { [weak self] in
            guard let self else { return }

            let previousPolling = self.pollingTask
            previousPolling?.cancel()
            self.pollingTask = nil
            await previousPolling?.value

            defer {
                if self.session === activeSession {
                    self.isScanningDTCs = false
                    self.dtcScanProgressText = ""
                    if self.connectionState.isConnected && self.pollingTask == nil {
                        self.startPollingLoop()
                    }
                }
            }

            guard !Task.isCancelled, self.session === activeSession, self.connectionState.isConnected else { return }

            let reports = await activeSession.scanAllDTCs { ecu, idx, total in
                Task { @MainActor [weak self] in
                    guard let self, self.session === activeSession, self.isScanningDTCs else { return }
                    self.dtcScanProgressText = "\(ecu.shortName) okunuyor (\(idx)/\(total))..."
                }
            }

            guard !Task.isCancelled, self.session === activeSession else { return }
            self.dtcReports = reports
            self.obdLogs = await activeSession.recentLogs()
        }
    }

    func scanECUIdentities() {
        guard let activeSession = session,
              connectionState.isConnected,
              !isAnyOnDemandScanActive else { return }

        isScanningECUIdentities = true
        ecuIdentityProgressText = "Kimlik taraması başlatılıyor..."
        onDemandScanTask?.cancel()
        onDemandScanTask = Task { [weak self] in
            guard let self else { return }

            let previousPolling = self.pollingTask
            previousPolling?.cancel()
            self.pollingTask = nil
            await previousPolling?.value

            defer {
                if self.session === activeSession {
                    self.isScanningECUIdentities = false
                    self.ecuIdentityProgressText = ""
                    if self.connectionState.isConnected && self.pollingTask == nil {
                        self.startPollingLoop()
                    }
                }
            }

            guard !Task.isCancelled, self.session === activeSession, self.connectionState.isConnected else { return }

            let records = await activeSession.scanAllECUIdentities { ecu, idx, total in
                Task { @MainActor [weak self] in
                    guard let self, self.session === activeSession, self.isScanningECUIdentities else { return }
                    self.ecuIdentityProgressText = "\(ecu.shortName) kimliği okunuyor (\(idx)/\(total))..."
                }
            }

            guard !Task.isCancelled, self.session === activeSession else { return }
            self.ecuIdentityRecords = records
            self.lastECUIdentityScanDate = Date()
            self.obdLogs = await activeSession.recentLogs()
        }
    }

    func refreshLogs() {
        guard let session else { return }
        Task {
            self.obdLogs = await session.recentLogs()
        }
    }

    // MARK: - SC017 Statik DPF Servis Rejenerasyonu Sihirbazı

    var dpfPreFlightReport: DPFPreFlightReport {
        DPFPreFlightReport.evaluate(
            isECUCompatible: dpfServiceECUCompatible,
            ecuSoftwareLabel: dpfServiceSoftwareLabel,
            readings: readings
        )
    }

    var dpfStaticPhase: DPFStaticRegenPhase {
        DPFStaticRegenPhase(rawMaskedValue: readings["ecm_dpf_static_phase"]?.value)
    }

    var dpfStaticResultCode: DPFStaticRegenResultCode {
        DPFStaticRegenResultCode(rawByteValue: readings["ecm_dpf_regen_cmd"]?.value)
    }

    var dpfStaticProgressPercent: Double? {
        readings["ecm_dpf_static_progress"]?.value
    }

    /// Analiz -> DPF kartından SC017 Servis Rejenerasyonu sihirbazını açar, arka plan sekme polling'ini duraklatıp
    /// yalnızca `7E0` (ECM) üzerinde `10 03` oturumu + `3E 00` KeepAlive + 15 SC017 DID okuma döngüsünü başlatır.
    func openDPFServiceWizard() {
        guard let activeSession = session,
              connectionState.isConnected,
              !isAnyOnDemandScanActive else { return }

        dpfWizardStage = .safetyChecklist
        dpfServiceErrorBanner = nil
        dpfServiceECUCompatible = false
        dpfServiceSoftwareLabel = nil
        dpfServiceElapsedSeconds = 0
        dpfRegenStartedAt = nil
        dpfHasObservedActivePhase = false
        isPreparingDPFSession = true
        isDPFServiceSheetPresented = true
        updateIdleTimer()

        dpfWizardTask?.cancel()
        dpfWizardTask = Task { [weak self] in
            guard let self else { return }

            let previousPolling = self.pollingTask
            previousPolling?.cancel()
            self.pollingTask = nil
            await previousPolling?.value

            guard !Task.isCancelled, self.session === activeSession, self.isDPFServiceSheetPresented else { return }

            do {
                let info = try await activeSession.prepareDPFServiceSession()
                guard !Task.isCancelled, self.session === activeSession, self.isDPFServiceSheetPresented else { return }
                self.dpfServiceECUCompatible = info.isCompatibleEDC17C84
                self.dpfServiceSoftwareLabel = info.softwareLabel
                if !info.isCompatibleEDC17C84 {
                    self.dpfServiceErrorBanner = "Bağlı beyin EDC17C84 SC017 DPF servis DID'lerine tam yanıt vermedi."
                }
            } catch {
                guard !Task.isCancelled, self.session === activeSession, self.isDPFServiceSheetPresented else { return }
                self.dpfServiceECUCompatible = false
                self.dpfServiceErrorBanner = error.localizedDescription
            }

            self.isPreparingDPFSession = false

            let wizardGroups = SensorCatalog.pollGroups(for: ELM327Session.dpfServiceWizardSensorIDs)
            var lastKeepAliveDate = Date()
            var loopCount = 0

            while !Task.isCancelled && self.isDPFServiceSheetPresented && self.session === activeSession && self.connectionState.isConnected {
                // Her 2.4 saniyede bir 3E 00 KeepAlive göndererek 10 03 teşhis oturumunu düşürme
                if Date().timeIntervalSince(lastKeepAliveDate) >= 2.4 {
                    await activeSession.sendDPFServiceKeepAlive()
                    lastKeepAliveDate = Date()
                }

                let batch = await activeSession.pollGroups(
                    wizardGroups,
                    multiDIDEnabled: self.udsMultiDIDOptimizationEnabled,
                    watchedSensorID: nil
                )
                guard !Task.isCancelled, self.isDPFServiceSheetPresented, self.session === activeSession else { break }

                if !batch.isEmpty {
                    self.applyReadings(batch)
                }

                // Bağlantı kopup yeniden bağlanıldıysa ve ECU'da halihazırda aktif bir statik rejen varsa otomatik yakala
                let currentPhase = self.dpfStaticPhase
                if (self.dpfWizardStage == .safetyChecklist || self.dpfWizardStage == .preFlightCheck) && currentPhase.isActiveInECU {
                    self.dpfRegenStartedAt = self.dpfRegenStartedAt ?? Date()
                    self.dpfHasObservedActivePhase = true
                    self.dpfWizardStage = .running
                }

                if self.dpfWizardStage == .running {
                    if let started = self.dpfRegenStartedAt {
                        self.dpfServiceElapsedSeconds = max(0, Int(Date().timeIntervalSince(started).rounded(.down)))
                    }
                    if currentPhase.isActiveInECU {
                        self.dpfHasObservedActivePhase = true
                    }

                    // İlk 4 saniye başlangıç geçiş koruması: önceki bir denemeden kalan bayat 4/5 durumuna erken çıkma
                    let sinceStart = self.dpfRegenStartedAt.map { Date().timeIntervalSince($0) } ?? 0
                    let canEvaluateTerminal = self.dpfHasObservedActivePhase || sinceStart >= 4.0

                    if canEvaluateTerminal {
                        if currentPhase == .successful {
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.success)
                            self.dpfWizardStage = .completedSuccess(DPFStaticRegenResultCode.success.messageTR)
                        } else if currentPhase == .failed {
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.error)
                            let code = self.dpfStaticResultCode
                            let detail: String
                            switch code {
                            case .success, .unknown:
                                detail = DPFStaticRegenPhase.failed.detailTR
                            default:
                                detail = code.messageTR
                            }
                            self.dpfWizardStage = .completedFailure(detail)
                        }
                    }
                }

                if loopCount % 3 == 0 {
                    self.obdLogs = await activeSession.recentLogs()
                }
                loopCount += 1

                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    func proceedToDPFPreFlight() {
        guard dpfWizardStage == .safetyChecklist else { return }
        dpfServiceErrorBanner = nil
        dpfWizardStage = .preFlightCheck
    }

    func triggerStaticDPFRegeneration() {
        guard dpfWizardStage == .preFlightCheck,
              dpfPreFlightReport.allPassed,
              let activeSession = session,
              connectionState.isConnected else { return }

        dpfServiceErrorBanner = nil
        dpfWizardStage = .starting

        Task { [weak self] in
            guard let self, self.session === activeSession else { return }
            do {
                try await activeSession.startStaticDPFRegeneration()
                guard self.session === activeSession, self.isDPFServiceSheetPresented else { return }
                self.dpfRegenStartedAt = Date()
                self.dpfServiceElapsedSeconds = 0
                self.dpfHasObservedActivePhase = false
                self.dpfWizardStage = .running
                self.obdLogs = await activeSession.recentLogs()
            } catch {
                guard self.session === activeSession, self.isDPFServiceSheetPresented else { return }
                self.dpfServiceErrorBanner = error.localizedDescription
                self.dpfWizardStage = .preFlightCheck
                self.obdLogs = await activeSession.recentLogs()
            }
        }
    }

    func emergencyStopStaticDPFRegeneration() {
        guard let activeSession = session else {
            dpfWizardStage = .stoppedByUser(
                "Adaptör oturumu bulunamadı. Motor yüksek devirde çalışıyorsa aracın START/STOP butonuna 2 kez kısa basın (< 3 sn)."
            )
            return
        }

        dpfServiceErrorBanner = nil
        dpfWizardStage = .stopping

        Task { [weak self] in
            guard let self else { return }
            do {
                try await activeSession.stopStaticDPFRegeneration()
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.warning)
                self.dpfWizardStage = .stoppedByUser(
                    "Durdurma komutu (VP267) ECU tarafından onaylandı. Kontağı kapatmadan önce motor devrinin rölantiye düşmesini bekleyin."
                )
                self.obdLogs = await activeSession.recentLogs()
            } catch {
                self.dpfServiceErrorBanner = error.localizedDescription
                self.dpfWizardStage = .stoppedByUser(
                    "Durdurma komutu gönderildi ancak onay doğrulanamadı (\(error.localizedDescription)). Motor yüksek devirde kalmaya devam ederse aracın START/STOP butonuna 2 kez kısa basın (< 3 sn) ve 9 dakika bekleyin."
                )
                self.obdLogs = await activeSession.recentLogs()
            }
        }
    }

    func closeDPFServiceWizard() {
        guard !dpfWizardStage.isLockedAgainstDismiss else { return }
        guard dpfWizardTask != nil || isDPFServiceSheetPresented else { return }

        let activeSession = session
        let prevTask = dpfWizardTask
        prevTask?.cancel()
        dpfWizardTask = nil

        if isDPFServiceSheetPresented {
            isDPFServiceSheetPresented = false
        }
        isPreparingDPFSession = false
        dpfServiceErrorBanner = nil
        dpfWizardStage = .safetyChecklist
        updateIdleTimer()

        Task { [weak self] in
            await prevTask?.value
            if let activeSession {
                await activeSession.endDPFServiceSession()
            }
            guard let self else { return }
            if self.connectionState.isConnected && self.pollingTask == nil && !self.isAnyOnDemandScanActive {
                self.startPollingLoop()
            }
            self.presentPendingTripSummaryIfNeeded()
        }
    }

    func handleDPFServiceSheetDismissed() {
        if dpfWizardTask != nil {
            closeDPFServiceWizard()
        } else {
            updateIdleTimer()
            presentPendingTripSummaryIfNeeded()
        }
    }

    // MARK: - Akıllı Öncelikli Polling Zamanlayıcısı

    /// Kayıt aktifken sekmeden bağımsız kesintisiz sorgulanan hızlı çekirdek sürüş grubu (~1 sn)
    /// Not: `ecm_boost_abs`, `ecm_boost_target` ve `ecm_pedal_pos` tek 3'lü UDS paketinde (0 ms zaman kayması) okunacak şekilde ardışık sıralıdır.
    /// `ecm_fuel_rate`, `ecm_fuel_qty` + `ecm_rpm` değerlerinden `applyReadings` içinde anlık türetilir.
    static let coreFastDrivingIDs: [String] = [
        "ecm_rpm", "ecm_speed", "ecm_gear",
        "ecm_boost_abs", "ecm_boost_target", "ecm_pedal_pos",
        "ecm_rail_press", "ecm_fuel_qty", "ecm_engine_load"
    ]

    /// Kayıt aktifken sekmeden bağımsız kesintisiz sorgulanan orta çekirdek sürüş grubu (3'lü dilimler halinde her 3 turda tam tur döner)
    static let coreMediumDrivingIDs: [String] = [
        "ecm_coolant_temp", "ecm_oil_temp", "ecm_turbine_temp",
        "ecm_dpf_temp", "ecm_dpf_diff_press", "ecm_dpf_state",
        "ecm_comb_mode", "ecm_dpf_soot", "ecm_oil_dilution"
    ]

    /// Orta grubu çift turlara yığmak yerine her tura 3 sensör (1 adet 3'lü UDS paketi) olarak dengeli dağıtır
    static func coreMediumSlice(for cycleIndex: Int) -> [String] {
        let sliceCount = 3
        let sliceIdx = ((cycleIndex % sliceCount) + sliceCount) % sliceCount
        switch sliceIdx {
        case 0:
            return ["ecm_coolant_temp", "ecm_oil_temp", "ecm_turbine_temp"]
        case 1:
            return ["ecm_dpf_temp", "ecm_dpf_diff_press", "ecm_dpf_state"]
        default:
            return ["ecm_comb_mode", "ecm_dpf_soot", "ecm_oil_dilution"]
        }
    }

    private func startPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            guard let self else { return }
            var cycleIndex = 0
            while !Task.isCancelled {
                guard let session = self.session, self.connectionState.isConnected else { break }

                let cycleStart = Date()
                let watched = self.watchedSensorID
                let multiDID = self.udsMultiDIDOptimizationEnabled
                let groups = self.groupsForCurrentCycle(cycleIndex: cycleIndex)

                let batch = await session.pollGroups(
                    groups,
                    multiDIDEnabled: multiDID,
                    watchedSensorID: watched
                )
                if !batch.isEmpty {
                    self.applyReadings(batch)
                }

                let txCount = await session.lastCycleTransmittedCount()
                if txCount > 0 {
                    let elapsedSec = max(0.001, Date().timeIntervalSince(cycleStart))
                    self.pollCycleMs = Int((elapsedSec * 1000.0).rounded())
                    self.pollRateHz = 1.0 / elapsedSec
                } else {
                    self.pollCycleMs = 0
                    self.pollRateHz = 0.0
                }
                self.skippedECUCount = await session.activeCooldownECUCount()
                let commOK = await session.ecuCommunicationEstablished()
                if self.isECUConnected != commOK {
                    self.isECUConnected = commOK
                }

                if cycleIndex % 4 == 0 {
                    self.obdLogs = await session.recentLogs()
                }

                cycleIndex += 1
                try? await Task.sleep(nanoseconds: self.pollingSpeed.interCyclePauseNs)
            }
        }
    }

    func groupsForCurrentCycle(cycleIndex: Int) -> [SensorPollGroup] {
        var targetIDs: [String] = []

        // Kullanıcı tek bir sensör müfettişi açtıysa onu en yüksek öncelikte tut
        if let watched = watchedSensorID {
            targetIDs.append(watched)
        }

        if tripRecorder.isRecording {
            // Kayıt aktifken sekme ne olursa olsun çekirdek hızlı grup her tur, orta grup ise 3'lü dengeli dilimlerle kesintisiz okunur
            targetIDs.append(contentsOf: Self.coreFastDrivingIDs)
            targetIDs.append(contentsOf: Self.coreMediumSlice(for: cycleIndex))

            if selectedTab == .cockpit {
                appendCockpitAuxIDs(&targetIDs, cycleIndex: cycleIndex)
            } else {
                // Aktif sekmeye özel ek sensörleri tekil ID yerine PID grubu (`SensorPollGroup`) bazında dilimle!
                // Böylece tek CAN mesajından çözülen çoklu sensörler (222037 Park Radarı 4 sensör, 22255A 10 DPF aralığı) parçalanmaz.
                let alreadyQueued = Set(targetIDs)
                let extraIDs = tabSpecificSensorIDs(cycleIndex: cycleIndex).filter { !alreadyQueued.contains($0) }
                let extraGroups = SensorCatalog.pollGroups(for: extraIDs)
                if !extraGroups.isEmpty {
                    let groupSliceLimit = min(3, extraGroups.count)
                    let start = extraTabInterleaveCursor % extraGroups.count
                    for offset in 0..<groupSliceLimit {
                        let grp = extraGroups[(start + offset) % extraGroups.count]
                        targetIDs.append(contentsOf: grp.sensors.map(\.id))
                    }
                    extraTabInterleaveCursor = (start + groupSliceLimit) % extraGroups.count
                }
            }
        } else {
            targetIDs.append(contentsOf: tabSpecificSensorIDs(cycleIndex: cycleIndex))

            // Arka plan kritik gözcüler (yalnızca ECM 7E0 — başka ECU'ya geçip hattı yavaşlatmaz)
            if selectedTab != .cockpit && cycleIndex % 6 == 1 {
                targetIDs.append(contentsOf: [
                    "ecm_comb_mode", "ecm_dpf_state", "ecm_dpf_temp", "ecm_dpf_soot",
                    "ecm_coolant_temp", "ecm_oil_temp", "ecm_turbine_temp"
                ])
            }
        }

        return SensorCatalog.pollGroups(for: targetIDs)
    }

    private func appendCockpitAuxIDs(_ ids: inout [String], cycleIndex: Int) {
        // Emme sıcaklığı + eğim + atmosfer basıncı her 8 döngüde bir tek 3'lü UDS paketi olarak birlikte okunur
        if cycleIndex % 8 == 4 {
            ids.append(contentsOf: ["ecm_intake_temp", "ecm_slope_pct", "ecm_atmo_press"])
        }
        // Cluster (743) depo yakıtı & dış sıcaklık her 60 döngüde bir (~20-25 sn): ECU geçiş kaynaklı ping sıçramasını en aza indirir
        if cycleIndex % 60 == 0 {
            ids.append(contentsOf: ["cluster_fuel_l2", "cluster_ambient_temp"])
        }
    }

    private func tabSpecificSensorIDs(cycleIndex: Int) -> [String] {
        var ids: [String] = []

        switch selectedTab {
        case .cockpit:
            // Kokpit dengeli hızlı döngü: Her tur 9 hızlı + 3 orta PID (= 4 adet 3'lü UDS paketi, sabit ms!)
            ids.append(contentsOf: Self.coreFastDrivingIDs)
            ids.append(contentsOf: Self.coreMediumSlice(for: cycleIndex))
            appendCockpitAuxIDs(&ids, cycleIndex: cycleIndex)

        case .analysis:
            switch analysisSection {
            case .overview:
                ids.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_temp", "ecm_dpf_diff_press", "ecm_comb_mode", "ecm_dpf_state",
                    "ecm_oil_dilution", "ecm_zfc_1", "ecm_zfc_2", "ecm_zfc_3", "ecm_zfc_4",
                    "ecm_inj_bal_1", "ecm_inj_bal_2", "ecm_inj_bal_3", "ecm_inj_bal_4",
                    "ecm_coolant_temp", "ecm_oil_temp", "ecm_turbine_temp", "ecm_batt_voltage", "ecm_batt_soc"
                ])
                if cycleIndex % 2 == 0 {
                    ids.append(contentsOf: [
                        "bcm_voltage", "bcm_soc", "bcm_batt_current", "bcm_alt_load", "bcm_crank_min_v", "bcm_sof_status"
                    ])
                }
                if cycleIndex % 8 == 0 {
                    ids.append(contentsOf: ["ecm_water_in_diesel", "cluster_brake_fluid_min"])
                }
            case .dpf:
                ids.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_regen_rem_soot", "ecm_dpf_temp", "ecm_dpf_temp_target",
                    "ecm_dpf_diff_press", "ecm_dpf_gas_flow", "ecm_comb_mode", "ecm_dpf_state",
                    "ecm_oil_dilution", "ecm_egr_cmd", "ecm_egr_pos", "ecm_nox_mass", "ecm_nox_since_dpf"
                ])
                if cycleIndex % 15 == 0 {
                    ids.append(contentsOf: [
                        "ecm_dpf_dist_since_regen", "ecm_dpf_time_since_regen",
                        "ecm_dpf_last_regen_dur", "ecm_dpf_soot_after_regen",
                        "ecm_dpf_int_1", "ecm_dpf_int_2", "ecm_dpf_int_3", "ecm_dpf_int_4", "ecm_dpf_int_5",
                        "ecm_dpf_int_6", "ecm_dpf_int_7", "ecm_dpf_int_8", "ecm_dpf_int_9", "ecm_dpf_int_10",
                        "ecm_nox_purge_total", "ecm_dpf_regen_ok_cnt", "ecm_dpf_regen_fail_cnt"
                    ])
                }
            case .injectors:
                ids.append(contentsOf: [
                    "ecm_inj_bal_1", "ecm_inj_bal_2", "ecm_inj_bal_3", "ecm_inj_bal_4",
                    "ecm_zfc_1", "ecm_zfc_2", "ecm_zfc_3", "ecm_zfc_4",
                    "ecm_rail_press", "ecm_rail_target", "ecm_rpm", "ecm_fuel_qty",
                    "ecm_main_inj_flow", "ecm_post_inj_flow", "ecm_fuel_temp", "ecm_engine_torque"
                ])
            case .battery:
                ids.append(contentsOf: [
                    "ecm_batt_voltage", "ecm_batt_soc", "ecm_alt_power_w",
                    "bcm_voltage", "bcm_soc", "bcm_batt_current", "bcm_alt_load",
                    "bcm_sleep_v", "bcm_crank_min_v", "bcm_battery_temp"
                ])
                if cycleIndex % 4 == 0 {
                    ids.append(contentsOf: ["ecm_total_starts", "cluster_voltage", "bcm_sof_status"])
                }
            }

        case .vehicle:
            switch vehicleSection {
            case .park:
                // Ph2'de 74D (emm_reverse_sw) zaman aşımı yaratmaması için geri vites durumu 7E0 ecm_gear üzerinden okunur
                ids.append(contentsOf: [
                    "park_closest", "park_sd", "park_si", "park_sgi", "park_sgd",
                    "ecm_gear", "cluster_handbrake"
                ])
            case .climateWinter:
                ids.append(contentsOf: [
                    "caman_evap_temp", "caman_comp_watts",
                    "ecm_ptc_watts", "ecm_ptc_stage", "ecm_glow_pwm",
                    "ecm_fan_pwm", "ecm_fan_stage1", "ecm_fan_stage2",
                    "ecm_egr_pump_pwm", "ecm_coolant_temp", "ecm_ac_pressure", "ecm_ac_request", "cluster_ambient_temp"
                ])
            case .expertise:
                ids.append(contentsOf: [
                    "medianav_voltage", "medianav_gps_sats", "medianav_fm_signal"
                ])
            case .dtc:
                ids.append(contentsOf: ["ecm_rpm", "ecm_batt_voltage"])
            case .identity:
                ids.append(contentsOf: ["ecm_rpm", "ecm_batt_voltage"])
            }

        case .charts:
            ids.append(contentsOf: selectedChartSensorIDs)
            if !ids.contains("ecm_atmo_press") {
                ids.append("ecm_atmo_press")
            }

        case .sensors:
            if watchedSensorID == nil {
                ids.append(contentsOf: ["ecm_rpm", "ecm_speed", "ecm_coolant_temp", "ecm_oil_temp", "ecm_batt_voltage"])
            }
        }

        return ids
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

        analysis = TelemetryAnalyzer.analyze(readings: readings, history: history)

        // DPF Rejenerasyonu yeni başladıysa dokunsal geri bildirim + bildirim
        let regenNow = analysis.dpf.isRegenActive
        if regenNow && !wasRegenActive {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.warning)
            sendLocalDPFNotification()
        }
        wasRegenActive = regenNow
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
