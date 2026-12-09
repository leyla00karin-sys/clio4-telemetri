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
    case tpmsPark = "TPMS & Park"
    case climateWinter = "Klima & Kışlık"
    case expertise = "Ekspertiz"
    case dtc = "Arıza Kodları"

    var id: String { rawValue }
}

enum PollingSpeed: String, CaseIterable, Identifiable {
    case high = "Yüksek (Canlı)"
    case balanced = "Dengeli"
    case eco = "Ekonomik"

    var id: String { rawValue }

    var interCyclePauseNs: UInt64 {
        switch self {
        case .high: return 35_000_000
        case .balanced: return 140_000_000
        case .eco: return 350_000_000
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
    @Published var vehicleSection: VehicleSection = .tpmsPark

    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var readings: [String: SensorReading] = [:]
    @Published private(set) var history: [String: [TimeSeriesPoint]] = [:]
    @Published private(set) var analysis: VehicleAnalysisReport = TelemetryAnalyzer.analyze(readings: [:])
    @Published private(set) var obdLogs: [OBDLogEntry] = []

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

    @Published var watchedSensorID: String?
    @Published var selectedChartSensorIDs: [String] = [
        "ecm_rpm", "ecm_boost_abs", "ecm_rail_press", "ecm_dpf_temp"
    ]

    // On-demand Ekspertiz & DTC
    @Published private(set) var isScanningExpertise: Bool = false
    @Published private(set) var lastExpertiseScanDate: Date?
    @Published private(set) var isScanningDTCs: Bool = false
    @Published private(set) var dtcScanProgressText: String = ""
    @Published private(set) var dtcReports: [ECUDTCReport] = []

    // BLE & TripRecorder alt yöneticileri
    let bleTransport = BLEELM327Transport()
    let tripRecorder = TripRecorder()

    private var simTransport: SimulatedELM327Transport?
    private var session: ELM327Session?
    private var pollingTask: Task<Void, Never>?
    private var lastTripSampleDate: Date = .distantPast
    private var wasRegenActive: Bool = false
    private var cancellables = Set<AnyCancellable>()

    private let maxHistoryPoints = 180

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
                startPollingLoop()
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
                startPollingLoop()
            } catch {
                self.connectionState = .error(error.localizedDescription)
            }
        }
    }

    func disconnect() async {
        pollingTask?.cancel()
        pollingTask = nil
        if tripRecorder.isRecording {
            tripRecorder.stopRecording()
        }
        await bleTransport.disconnect()
        await simTransport?.disconnect()
        simTransport = nil
        session = nil
        connectionState = .disconnected
        wasRegenActive = false
        updateIdleTimer()
    }

    private func handleUnexpectedBLEDisconnect() {
        if case .connectedBLE = connectionState {
            pollingTask?.cancel()
            pollingTask = nil
            if tripRecorder.isRecording {
                tripRecorder.stopRecording()
            }
            session = nil
            connectionState = .error("BLE bağlantısı kesildi")
            updateIdleTimer()
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake && connectionState.isConnected
    }

    // MARK: - Kayıt Kontrolleri

    func toggleRecording() {
        if tripRecorder.isRecording {
            tripRecorder.stopRecording()
        } else {
            tripRecorder.startRecording(isDemo: connectionState.isDemo)
        }
    }

    // MARK: - On-Demand Taramalar

    func runExpertiseScan() {
        guard let session, connectionState.isConnected, !isScanningExpertise else { return }
        isScanningExpertise = true
        Task {
            let ids = SensorCatalog.allSensors
                .filter { $0.category == .expertise || $0.id.hasPrefix("ecm_dpf_int_") || $0.id == "emm_total_starts" || $0.id == "emm_normal_starts" || $0.id == "emm_ss_starts" }
                .map(\.id)
            let groups = SensorCatalog.pollGroups(for: ids)
            for group in groups {
                let batch = await session.pollGroup(group)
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

                let groups = self.groupsForCurrentCycle(cycleIndex: cycleIndex)
                for group in groups {
                    if Task.isCancelled { break }
                    let result = await session.pollGroup(group)
                    if !result.isEmpty {
                        self.applyReadings(result)
                    }
                }

                // Periyodik kayıt örneği (1 Hz) ve log güncellemesi
                if self.tripRecorder.isRecording,
                   Date().timeIntervalSince(self.lastTripSampleDate) >= 1.0 {
                    self.lastTripSampleDate = Date()
                    self.tripRecorder.recordSnapshot(readings: self.readings)
                }

                if cycleIndex % 4 == 0 {
                    self.obdLogs = await session.recentLogs()
                }

                cycleIndex += 1
                try? await Task.sleep(nanoseconds: self.pollingSpeed.interCyclePauseNs)
            }
        }
    }

    private func groupsForCurrentCycle(cycleIndex: Int) -> [SensorPollGroup] {
        var targetIDs: [String] = []

        // Eğer kullanıcı tek bir sensör müfettişi açtıysa onu yüksek öncelikte tut
        if let watched = watchedSensorID {
            targetIDs.append(watched)
        }

        switch selectedTab {
        case .cockpit:
            targetIDs.append(contentsOf: [
                "ecm_rpm", "ecm_speed", "ecm_gear", "ecm_boost_abs", "ecm_boost_target",
                "ecm_rail_press", "ecm_fuel_rate", "ecm_pedal_pos", "ecm_engine_load",
                "abs_lat_g", "abs_long_g", "abs_steer_angle", "abs_brake_bar",
                "eps_torque", "ecm_slope_pct"
            ])
            if cycleIndex % 3 == 0 {
                targetIDs.append(contentsOf: [
                    "ecm_coolant_temp", "ecm_oil_temp", "ecm_intake_temp", "ecm_atmo_press",
                    "cluster_ambient_temp", "cluster_fuel_l2",
                    "abs_wheel_fl", "abs_wheel_fr", "abs_wheel_rl", "abs_wheel_rr"
                ])
            }

        case .analysis:
            switch analysisSection {
            case .overview:
                targetIDs.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_temp", "ecm_dpf_diff_press", "ecm_dpf_regen_auth",
                    "ecm_zfc_1", "ecm_zfc_2", "ecm_zfc_3", "ecm_zfc_4",
                    "emm_soc", "emm_voltage", "emm_current", "emm_alt_load", "emm_crank_min_v",
                    "ecm_coolant_temp", "ecm_oil_temp", "ecm_oil_soot_owe"
                ])
            case .dpf:
                targetIDs.append(contentsOf: [
                    "ecm_dpf_soot", "ecm_dpf_regen_rem_soot", "ecm_dpf_temp", "ecm_dpf_diff_press",
                    "ecm_dpf_regen_auth", "ecm_nox_purge_active", "ecm_sox_purge_active",
                    "ecm_oil_soot_owe", "ecm_egr_cmd", "ecm_nox_mass", "ecm_nox_since_dpf"
                ])
                if cycleIndex % 6 == 0 {
                    targetIDs.append(contentsOf: [
                        "ecm_dpf_int_1", "ecm_dpf_int_2", "ecm_dpf_int_10", "ecm_nox_purge_total"
                    ])
                }
            case .injectors:
                targetIDs.append(contentsOf: [
                    "ecm_zfc_1", "ecm_zfc_2", "ecm_zfc_3", "ecm_zfc_4",
                    "ecm_rail_press", "ecm_rail_target", "ecm_rpm", "ecm_fuel_rate"
                ])
            case .battery:
                targetIDs.append(contentsOf: [
                    "emm_soc", "emm_voltage", "emm_current", "emm_alt_load",
                    "emm_crank_min_v", "emm_sleep_v", "emm_alt_power_w",
                    "emm_battery_temp", "bcm_voltage", "cluster_voltage", "emm_ss_status"
                ])
                if cycleIndex % 8 == 0 {
                    targetIDs.append(contentsOf: ["emm_total_starts", "emm_normal_starts", "emm_ss_starts"])
                }
            }

        case .vehicle:
            switch vehicleSection {
            case .tpmsPark:
                targetIDs.append(contentsOf: [
                    "park_closest", "park_sd", "park_si", "park_sgi", "park_sgd",
                    "emm_reverse_sw", "cluster_handbrake"
                ])
                if cycleIndex % 3 == 0 {
                    targetIDs.append(contentsOf: [
                        "bcm_tpms_p1", "bcm_tpms_p2", "bcm_tpms_p3", "bcm_tpms_p4",
                        "bcm_tpms_t1", "bcm_tpms_t2", "bcm_tpms_t3", "bcm_tpms_t4",
                        "bcm_tpms_batt_low1"
                    ])
                }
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
                targetIDs.append(contentsOf: ["ecm_rpm", "emm_voltage"])
            }

        case .charts:
            targetIDs.append(contentsOf: selectedChartSensorIDs)
            if !targetIDs.contains("ecm_atmo_press") {
                targetIDs.append("ecm_atmo_press")
            }

        case .sensors:
            if watchedSensorID == nil {
                targetIDs.append(contentsOf: ["ecm_rpm", "ecm_speed", "ecm_coolant_temp", "emm_voltage"])
            }
        }

        // Arka plan kritik gözcüler (her 4 döngüde bir DPF rejen, hararet, akü)
        if cycleIndex % 4 == 1 {
            targetIDs.append(contentsOf: [
                "ecm_dpf_regen_auth", "ecm_dpf_temp", "ecm_dpf_soot",
                "ecm_coolant_temp", "emm_voltage"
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

        analysis = TelemetryAnalyzer.analyze(readings: readings)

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
