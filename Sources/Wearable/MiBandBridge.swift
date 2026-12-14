import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit
import UserNotifications

enum MiBandDisplayPage: Int, CaseIterable, Identifiable {
    case thermal = 0
    case dpfDetail = 1
    case engineBattery = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .thermal: return "Hararet · DPF · Turbo"
        case .dpfDetail: return "DPF Detay"
        case .engineBattery: return "Motor & Akü"
        }
    }

    func next() -> MiBandDisplayPage {
        let all = Self.allCases
        let nextIndex = (rawValue + 1) % all.count
        return all[nextIndex]
    }

    func previous() -> MiBandDisplayPage {
        let all = Self.allCases
        let prevIndex = (rawValue - 1 + all.count) % all.count
        return all[prevIndex]
    }
}

struct MiBandSnapshot: Equatable {
    let coolantC: Double?
    let dpfTempC: Double?
    let turbineTempC: Double?
    let dpfSootG: Double?
    let dpfDiffMbar: Double?
    let rpm: Double?
    let batteryV: Double?
    let isRegenActive: Bool
    let isConnected: Bool

    static let disconnected = MiBandSnapshot(
        coolantC: nil,
        dpfTempC: nil,
        turbineTempC: nil,
        dpfSootG: nil,
        dpfDiffMbar: nil,
        rpm: nil,
        batteryV: nil,
        isRegenActive: false,
        isConnected: false
    )
}

struct MiBandFormattedPayload: Equatable {
    let title: String
    let artist: String
    let album: String
    let notificationBody: String
}

struct MiBandAlertEvent: Equatable {
    let identifier: String
    let title: String
    let body: String
}

/// Termal eşik aşımları için histerezis ve bekleme süresi (cooldown) yöneticisi.
struct MiBandAlertEvaluator {
    private struct GuardRule {
        let identifier: String
        let title: String
        let bodyFormat: String
        let triggerThreshold: Double
        let rearmThreshold: Double
    }

    private struct GuardState {
        var isArmed: Bool = true
        var lastTriggeredAt: Date?
    }

    private static let coolantRule = GuardRule(
        identifier: "miband_alert_coolant",
        title: "Hararet Uyarısı",
        bodyFormat: "Soğutma suyu %.0f °C! Motor sıcaklığını kontrol edin.",
        triggerThreshold: 100.0,
        rearmThreshold: 96.0
    )

    private static let dpfRule = GuardRule(
        identifier: "miband_alert_dpf_temp",
        title: "DPF Yüksek Sıcaklık",
        bodyFormat: "DPF egzoz sıcaklığı %.0f °C (Rejenerasyon / yüksek yük).",
        triggerThreshold: 600.0,
        rearmThreshold: 550.0
    )

    private static let turbineRule = GuardRule(
        identifier: "miband_alert_turbine",
        title: "Turbo Sıcaklık Uyarısı",
        bodyFormat: "Turbo giriş egzoz sıcaklığı %.0f °C! Gazı hafifletin.",
        triggerThreshold: 780.0,
        rearmThreshold: 730.0
    )

    let cooldownSeconds: TimeInterval
    private var states: [String: GuardState] = [:]

    init(cooldownSeconds: TimeInterval = 180.0) {
        self.cooldownSeconds = cooldownSeconds
    }

    mutating func evaluate(snapshot: MiBandSnapshot, now: Date = Date()) -> [MiBandAlertEvent] {
        guard snapshot.isConnected else { return [] }

        var events: [MiBandAlertEvent] = []
        let checks: [(GuardRule, Double?)] = [
            (Self.coolantRule, snapshot.coolantC),
            (Self.dpfRule, snapshot.dpfTempC),
            (Self.turbineRule, snapshot.turbineTempC)
        ]

        for (rule, value) in checks {
            guard let value else { continue }
            var state = states[rule.identifier] ?? GuardState()

            if value < rule.rearmThreshold {
                state.isArmed = true
            } else if value >= rule.triggerThreshold && state.isArmed {
                let cooldownElapsed = state.lastTriggeredAt.map { now.timeIntervalSince($0) >= cooldownSeconds } ?? true
                if cooldownElapsed {
                    events.append(
                        MiBandAlertEvent(
                            identifier: rule.identifier,
                            title: rule.title,
                            body: String(format: rule.bodyFormat, value)
                        )
                    )
                    state.isArmed = false
                    state.lastTriggeredAt = now
                }
            }

            states[rule.identifier] = state
        }

        return events
    }

    mutating func reset() {
        states.removeAll()
    }
}

/// iPhone cepteyken kilitli ekranda OBD verilerini Apple Media Service (Müzik ekranı)
/// ve ANCS yerel bildirimleri üzerinden Xiaomi Mi Band 6'ya aktarır.
@MainActor
final class MiBandBridge: ObservableObject {
    private static let liveStreamDefaultsKey = "clio4_miband_live_stream"
    private static let pocketPollingDefaultsKey = "clio4_miband_pocket_polling"
    private static let thresholdAlertsDefaultsKey = "clio4_miband_threshold_alerts"
    private static let periodicSummaryDefaultsKey = "clio4_miband_periodic_summary_min"

    @Published var isLiveStreamEnabled: Bool = UserDefaults.standard.bool(forKey: MiBandBridge.liveStreamDefaultsKey) {
        didSet {
            UserDefaults.standard.set(isLiveStreamEnabled, forKey: MiBandBridge.liveStreamDefaultsKey)
        }
    }

    @Published var isPocketPollingOnlyInBackground: Bool = {
        if UserDefaults.standard.object(forKey: MiBandBridge.pocketPollingDefaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: MiBandBridge.pocketPollingDefaultsKey)
    }() {
        didSet {
            UserDefaults.standard.set(isPocketPollingOnlyInBackground, forKey: MiBandBridge.pocketPollingDefaultsKey)
        }
    }

    @Published var isThresholdAlertsEnabled: Bool = {
        if UserDefaults.standard.object(forKey: MiBandBridge.thresholdAlertsDefaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: MiBandBridge.thresholdAlertsDefaultsKey)
    }() {
        didSet {
            UserDefaults.standard.set(isThresholdAlertsEnabled, forKey: MiBandBridge.thresholdAlertsDefaultsKey)
        }
    }

    @Published var periodicSummaryMinutes: Int = {
        let saved = UserDefaults.standard.integer(forKey: MiBandBridge.periodicSummaryDefaultsKey)
        return [0, 1, 2, 5].contains(saved) ? saved : 0
    }() {
        didSet {
            let valid = [0, 1, 2, 5].contains(periodicSummaryMinutes) ? periodicSummaryMinutes : 0
            if valid != periodicSummaryMinutes {
                periodicSummaryMinutes = valid
                return
            }
            UserDefaults.standard.set(valid, forKey: MiBandBridge.periodicSummaryDefaultsKey)
        }
    }

    @Published var currentPage: MiBandDisplayPage = .thermal
    @Published private(set) var lastPushedTitle: String = "H:-- D:-- T:--"
    @Published private(set) var lastPushedArtist: String = "Hararet · DPF · Turbo"
    @Published private(set) var isAudioKeepAliveRunning: Bool = false
    @Published private(set) var lastErrorText: String?

    private var silentPlayer: AVAudioPlayer?
    private var interruptionObserver: NSObjectProtocol?
    private var commandTokens: [(MPRemoteCommand, Any)] = []

    private var alertEvaluator = MiBandAlertEvaluator()
    private var lastSnapshot: MiBandSnapshot = .disconnected
    private var lastPushedPayload: MiBandFormattedPayload?
    private var lastNowPlayingPushDate: Date = .distantPast
    private var lastPeriodicAlertDate: Date = .distantPast
    private var isCurrentlyOBDConnected: Bool = false
    private var trackPersistentID: UInt64 = 1000

    // MARK: - Saf Formatlama & Sessiz WAV Üretimi

    nonisolated static func format(snapshot: MiBandSnapshot, page: MiBandDisplayPage) -> MiBandFormattedPayload {
        guard snapshot.isConnected else {
            return MiBandFormattedPayload(
                title: "OBD Bagli Degil",
                artist: "Vgate iCar Pro 2S bekleniyor",
                album: "Clio4 Telemetri",
                notificationBody: "OBD-II adaptörü bağlı değil."
            )
        }

        func fmtTemp(_ v: Double?) -> String {
            v.map { "\(Int($0.rounded()))" } ?? "--"
        }

        let regenPrefix = snapshot.isRegenActive ? "[R] " : ""
        let title: String
        let artist: String

        switch page {
        case .thermal:
            title = "\(regenPrefix)H:\(fmtTemp(snapshot.coolantC)) D:\(fmtTemp(snapshot.dpfTempC)) T:\(fmtTemp(snapshot.turbineTempC))"
            artist = snapshot.isRegenActive ? "REJEN AKTIF - Stop Etmeyin" : "Hararet - DPF - Turbo"
        case .dpfDetail:
            let soot = snapshot.dpfSootG.map { String(format: "%.1fg", $0) } ?? "--"
            let diff = snapshot.dpfDiffMbar.map { "\(Int($0.rounded()))" } ?? "--"
            title = "\(regenPrefix)D:\(fmtTemp(snapshot.dpfTempC)) K:\(soot) F:\(diff)"
            artist = snapshot.isRegenActive ? "DPF REJENERASYON AKTIF" : "DPF Sicaklik - Kurum"
        case .engineBattery:
            let rpmText = snapshot.rpm.map { "\(Int($0.rounded()))R" } ?? "--"
            let voltText = snapshot.batteryV.map { String(format: "%.1fV", $0) } ?? "--"
            title = "\(regenPrefix)H:\(fmtTemp(snapshot.coolantC)) \(rpmText) \(voltText)"
            artist = "Hararet - Devir - Aku"
        }

        let coolantSummary = snapshot.coolantC.map { "\(Int($0.rounded()))°C" } ?? "--"
        let dpfSummary = snapshot.dpfTempC.map { "\(Int($0.rounded()))°C" } ?? "--"
        let turbineSummary = snapshot.turbineTempC.map { "\(Int($0.rounded()))°C" } ?? "--"
        var body = "Hararet: \(coolantSummary) | DPF: \(dpfSummary) | Turbo: \(turbineSummary)"
        if let soot = snapshot.dpfSootG {
            body += String(format: " | Kurum: %.1fg", soot)
        }
        if snapshot.isRegenActive {
            body += " | DPF REJEN AKTİF!"
        }

        return MiBandFormattedPayload(
            title: title,
            artist: artist,
            album: "Clio4 Telemetri",
            notificationBody: body
        )
    }

    nonisolated static func makeSilentWAVData(durationSeconds: Int = 1, sampleRate: Int = 8000) -> Data {
        let safeDuration = max(1, durationSeconds)
        let safeRate = max(8000, sampleRate)
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(safeRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(safeDuration * safeRate * Int(blockAlign))
        let chunkSize = 36 + dataSize

        var data = Data(capacity: 44 + Int(dataSize))

        func appendUInt32LE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        func appendUInt16LE(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(16) // PCM subchunk size
        appendUInt16LE(1)  // AudioFormat = 1 (PCM)
        appendUInt16LE(numChannels)
        appendUInt32LE(UInt32(safeRate))
        appendUInt32LE(byteRate)
        appendUInt16LE(blockAlign)
        appendUInt16LE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(dataSize)
        data.append(Data(count: Int(dataSize)))

        return data
    }

    // MARK: - Aktivasyon & Yaşam Döngüsü

    func syncActivation(isOBDConnected: Bool) {
        isCurrentlyOBDConnected = isOBDConnected
        if isLiveStreamEnabled && isOBDConnected {
            startAudioKeepAliveIfNeeded()
            update(snapshot: lastSnapshot, forceNowPlaying: true)
        } else {
            stopAudioKeepAlive()
            let payload = Self.format(snapshot: lastSnapshot, page: currentPage)
            lastPushedTitle = payload.title
            lastPushedArtist = payload.artist
        }
    }

    func update(snapshot: MiBandSnapshot, forceNowPlaying: Bool = false) {
        lastSnapshot = snapshot
        isCurrentlyOBDConnected = snapshot.isConnected

        let payload = Self.format(snapshot: snapshot, page: currentPage)
        lastPushedTitle = payload.title
        lastPushedArtist = payload.artist

        if isLiveStreamEnabled && snapshot.isConnected {
            startAudioKeepAliveIfNeeded()
            let now = Date()
            let elapsed = now.timeIntervalSince(lastNowPlayingPushDate)
            if forceNowPlaying || (payload != lastPushedPayload && elapsed >= 2.0) {
                pushNowPlaying(payload)
                lastPushedPayload = payload
                lastNowPlayingPushDate = now
            }
        }

        if isThresholdAlertsEnabled && snapshot.isConnected {
            let events = alertEvaluator.evaluate(snapshot: snapshot)
            for event in events {
                deliverNotification(identifier: event.identifier, title: event.title, body: event.body)
            }
        }

        if periodicSummaryMinutes > 0 && snapshot.isConnected {
            let hasThermalData = snapshot.coolantC != nil || snapshot.dpfTempC != nil || snapshot.turbineTempC != nil
            let now = Date()
            if hasThermalData && now.timeIntervalSince(lastPeriodicAlertDate) >= TimeInterval(periodicSummaryMinutes * 60) {
                deliverNotification(
                    identifier: "miband_periodic_summary",
                    title: "Clio4 Bileklik Özeti",
                    body: payload.notificationBody
                )
                lastPeriodicAlertDate = now
            }
        }
    }

    func cyclePage(forward: Bool) {
        currentPage = forward ? currentPage.next() : currentPage.previous()
        update(snapshot: lastSnapshot, forceNowPlaying: true)
    }

    func selectPage(_ page: MiBandDisplayPage) {
        currentPage = page
        update(snapshot: lastSnapshot, forceNowPlaying: true)
    }

    func sendOnDemandSummaryNotification() {
        let payload = Self.format(snapshot: lastSnapshot, page: currentPage)
        deliverNotification(
            identifier: "miband_manual_summary",
            title: "Clio4 Bileklik Özeti",
            body: payload.notificationBody
        )
    }

    func resetSessionState() {
        alertEvaluator.reset()
        lastPeriodicAlertDate = .distantPast
        lastPushedPayload = nil
        lastSnapshot = .disconnected
        syncActivation(isOBDConnected: false)
    }

    // MARK: - Ses Oturumu, Now Playing & Uzaktan Kumanda

    private func startAudioKeepAliveIfNeeded() {
        guard !isAudioKeepAliveRunning else { return }

        do {
            UIApplication.shared.beginReceivingRemoteControlEvents()
            registerRemoteCommands()

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)

            let player = try AVAudioPlayer(
                data: Self.makeSilentWAVData(),
                fileTypeHint: AVFileType.wav.rawValue
            )
            player.numberOfLoops = -1
            player.volume = 1.0
            player.prepareToPlay()
            let started = player.play()

            silentPlayer = player
            registerInterruptionObserver()
            MPNowPlayingInfoCenter.default().playbackState = .playing
            isAudioKeepAliveRunning = started
            lastErrorText = started ? nil : "Sessiz ses oynatıcı başlatılamadı"
        } catch {
            lastErrorText = "Ses oturumu başlatılamadı: \(error.localizedDescription)"
            isAudioKeepAliveRunning = false
        }
    }

    private func stopAudioKeepAlive() {
        silentPlayer?.stop()
        silentPlayer = nil
        removeRemoteCommands()
        removeInterruptionObserver()
        UIApplication.shared.endReceivingRemoteControlEvents()
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        lastPushedPayload = nil
        lastNowPlayingPushDate = .distantPast
        if isAudioKeepAliveRunning {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        isAudioKeepAliveRunning = false
    }

    private func pushNowPlaying(_ payload: MiBandFormattedPayload) {
        trackPersistentID &+= 1
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: payload.title,
            MPMediaItemPropertyArtist: payload.artist,
            MPMediaItemPropertyAlbumTitle: payload.album,
            MPMediaItemPropertyPersistentID: NSNumber(value: trackPersistentID),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPMediaItemPropertyPlaybackDuration: 120.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(trackPersistentID % 100),
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        center.playbackState = .playing
    }

    private func registerRemoteCommands() {
        removeRemoteCommands()
        let center = MPRemoteCommandCenter.shared()

        center.nextTrackCommand.isEnabled = true
        let nextToken = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.cyclePage(forward: true)
            }
            return .success
        }
        commandTokens.append((center.nextTrackCommand, nextToken))

        center.previousTrackCommand.isEnabled = true
        let prevToken = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.cyclePage(forward: false)
            }
            return .success
        }
        commandTokens.append((center.previousTrackCommand, prevToken))

        for command in [center.togglePlayPauseCommand, center.playCommand, center.pauseCommand] {
            command.isEnabled = true
            let token = command.addTarget { [weak self] _ in
                Task { @MainActor in
                    self?.sendOnDemandSummaryNotification()
                }
                return .success
            }
            commandTokens.append((command, token))
        }
    }

    private func removeRemoteCommands() {
        for (command, token) in commandTokens {
            command.removeTarget(token)
            command.isEnabled = false
        }
        commandTokens.removeAll()
    }

    private func registerInterruptionObserver() {
        removeInterruptionObserver()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let userInfo = notification.userInfo
            let rawType = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in
                self?.handleAudioInterruption(rawType: rawType, rawOptions: rawOptions)
            }
        }
    }

    private func removeInterruptionObserver() {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
    }

    private func handleAudioInterruption(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            silentPlayer?.pause()
        case .ended:
            let options = rawOptions.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            if options.contains(.shouldResume), isLiveStreamEnabled, isCurrentlyOBDConnected {
                try? AVAudioSession.sharedInstance().setActive(true)
                silentPlayer?.play()
                update(snapshot: lastSnapshot, forceNowPlaying: true)
            }
        @unknown default:
            break
        }
    }

    private func deliverNotification(identifier: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
