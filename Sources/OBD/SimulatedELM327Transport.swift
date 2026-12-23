import Foundation

enum DemoScenario: String, CaseIterable, Identifiable {
    case normalDriving = "Normal Sürüş (K9K 628)"
    case dpfRegen = "Aktif DPF Rejenerasyonu"
    case parkingAndBattery = "Geri Park & Akü/EMM"
    case warningDemo = "Uyarı & Ekspertiz Testi"

    var id: String { rawValue }

    var subtitleTR: String {
        switch self {
        case .normalDriving: return "Şehir içi / otoyol dinamik devir, turbo ve DPF"
        case .dpfRegen: return "610°C egzoz, düşen kurum, çalışan fan ve rejen uyarısı"
        case .parkingAndBattery: return "Geri vites park radarı + alternatör şarj/deşarj döngüsü"
        case .warningDemo: return "Yüksek DPF kurumu, ZFC dengesizliği, zayıf akü ve 2 örnek DTC"
        }
    }
}

/// Gerçekçi 2018 Clio IV K9K 628 ELM327/UDS simülatörü — her PID için gerçek hex ve multi-frame yanıt üretir
final class SimulatedELM327Transport: OBDTransport {
    var transportName: String { "Demo Simülatör (K9K 628)" }
    private(set) var isConnected: Bool = true

    var scenario: DemoScenario = .normalDriving
    private var currentHeader: String = "7E0"
    private let startTime = Date()
    private var scenarioStartTime = Date()
    private var sootMassInRegen: Double = 21.4

    // SC017 Statik DPF Servis Rejenerasyonu Simülasyon Durumu (yalnızca 7E0)
    private var isExtendedDiagSessionActive: Bool = false
    private var staticRegenStartedAt: Date?
    private var staticRegenStartPollCount: Int = 0
    private var staticRegenStoppedByUser: Bool = false
    private var staticRegenSootGrams: Double = 18.8

    func applyScenario(_ newScenario: DemoScenario) {
        if scenario != newScenario || newScenario == .dpfRegen {
            scenarioStartTime = Date()
            sootMassInRegen = 21.4
        }
        scenario = newScenario
    }

    func disconnect() async {
        isConnected = false
    }

    func sendCommand(_ command: String, timeout: TimeInterval) async throws -> String {
        guard isConnected else { throw TransportError.notConnected }
        let rawCmd = command.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cmd: String
        if let spaceIdx = rawCmd.firstIndex(of: " ") {
            cmd = String(rawCmd[..<spaceIdx])
        } else {
            cmd = rawCmd
        }

        // Gerçekçi kısa gecikme (demo hızlı ve akıcı olsun)
        try? await Task.sleep(nanoseconds: 8_000_000)

        if cmd == "ATZ" {
            return "ELM327 v2.3 (Vgate iCar Pro 2S Sim)\r>"
        }
        if cmd.hasPrefix("ATSH") {
            currentHeader = String(cmd.dropFirst(4))
            return "OK\r>"
        }
        if cmd.hasPrefix("AT") {
            return "OK\r>"
        }

        if cmd == "1902FF" || cmd == "1902AF" || cmd == "19023B" {
            let maskHex = String(cmd.suffix(2))
            return simulatedUDSDTCResponse(for: currentHeader, maskHex: maskHex) + "\r>"
        }
        if cmd == "03" {
            if scenario == .warningDemo && currentHeader == "7E0" {
                return "43012002\r>"
            }
            return "4300\r>"
        }
        if cmd == "07" {
            return "4700\r>"
        }

        // UDS 0x10 / 0x3E / 0x31 (CLIP SC017 Statik DPF Servis Rejenerasyonu Simülasyonu — yalnızca 7E0)
        if currentHeader == "7E0" {
            switch cmd {
            case "1003":
                isExtendedDiagSessionActive = true
                if staticRegenStartedAt == nil && !staticRegenStoppedByUser {
                    staticRegenSootGrams = 18.8
                }
                return "5003003201F4\r>"
            case "1001":
                isExtendedDiagSessionActive = false
                staticRegenStartedAt = nil
                staticRegenStartPollCount = 0
                staticRegenStoppedByUser = false
                return "5001003201F4\r>"
            case "3E00":
                return "7E00\r>"
            case "3101020D":
                guard isExtendedDiagSessionActive else {
                    return "7F317F\r>"
                }
                staticRegenStartedAt = Date()
                staticRegenStartPollCount = 0
                staticRegenStoppedByUser = false
                staticRegenSootGrams = max(8.5, staticRegenSootGrams)
                return "7103020D32\r>"
            case "3103020D":
                staticRegenStartPollCount += 1
                if staticRegenStartPollCount >= 1 {
                    return "7101020D30\r>"
                }
                return "7103020D32\r>"
            case "3102020D30", "3102020D":
                staticRegenStartedAt = nil
                staticRegenStoppedByUser = true
                return "7102020D30\r>"
            case "3103020D32":
                return "7102020D30\r>"
            default:
                break
            }
        }

        // UDS $22 Çoklu-DID birleştirilmiş istek simülasyonu (örn: 2220022003208E -> 62 2002 .. 2003 .. 208E ..)
        if cmd.hasPrefix("22"), cmd.count > 6, (cmd.count - 2) % 4 == 0 {
            let tail = cmd.dropFirst(2)
            var combinedBytes: [UInt8] = []
            var idx = tail.startIndex
            var allFound = true
            while idx < tail.endIndex {
                let nextIdx = tail.index(idx, offsetBy: 4)
                let did = String(tail[idx..<nextIdx])
                let singlePID = "22\(did)"
                guard let singleRaw = simulatedIdentityResponse(header: currentHeader, pid: singlePID)
                        ?? buildUDSResponse(header: currentHeader, pid: singlePID),
                      let singleBytes = try? ISOTPParser.extractResponseBytes(from: singleRaw),
                      singleBytes.count >= 4,
                      singleBytes[0] == 0x62 else {
                    allFound = false
                    break
                }
                combinedBytes.append(contentsOf: singleBytes.dropFirst(1)) // <DID_HI><DID_LO><DATA...>
                idx = nextIdx
            }
            if allFound && !combinedBytes.isEmpty {
                if 1 + combinedBytes.count <= 7 {
                    let hex = combinedBytes.map { String(format: "%02X", $0) }.joined()
                    return "62\(hex)\r>"
                } else {
                    return encodeMultiFrame(prefix: "62", payload: combinedBytes) + "\r>"
                }
            }
            return "7F2231\r>"
        }

        if let identityResponse = simulatedIdentityResponse(header: currentHeader, pid: cmd) {
            return identityResponse + "\r>"
        }

        guard let response = buildUDSResponse(header: currentHeader, pid: cmd) else {
            return "NO DATA\r>"
        }
        return response + "\r>"
    }

    // MARK: - Live Physics State

    private func elapsed() -> Double {
        Date().timeIntervalSince(startTime)
    }

    private func buildUDSResponse(header: String, pid: String) -> String? {
        let t = elapsed()

        // Dinamik sürüş fiziği
        var speed: Double
        var gear: Int
        var rpm: Double
        var pedal: Double
        let boostAbs: Double
        let boostTarget: Double
        let rail: Double
        let railTarget: Double
        var coolant: Double
        let oil: Double
        var dpfTemp: Double
        var dpfSoot: Double
        var dpfDiff: Double
        var regenAuth: UInt8
        let noxMode: UInt8
        let soxMode: UInt8
        var fanPct: Double
        var fan1: UInt8
        var fan2: UInt8
        let reverseSw: UInt8

        switch scenario {
        case .normalDriving:
            let wave = sin(t * 0.25)
            speed = max(0, 58 + wave * 38 + sin(t * 0.7) * 6)
            gear = speed < 5 ? 0 : (speed < 25 ? 1 : (speed < 45 ? 2 : (speed < 68 ? 3 : (speed < 92 ? 4 : 5))))
            let gearRatio = [0.0, 95.0, 56.0, 38.0, 29.0, 23.0][gear]
            rpm = gear == 0 ? 780 + sin(t * 2.0) * 15 : min(4100, max(1150, speed * gearRatio))
            pedal = max(0, min(92, 24 + cos(t * 0.25) * 28 + sin(t * 0.9) * 10))
            boostTarget = 1015 + pedal * 13.5
            boostAbs = boostTarget + sin(t * 1.4) * 32
            railTarget = 320 + (rpm / 4000.0) * 950 + pedal * 4.5
            rail = railTarget + sin(t * 2.5) * 14
            coolant = 87.4 + sin(t * 0.08) * 1.6
            oil = 94.2 + sin(t * 0.06) * 2.1
            dpfTemp = 285 + pedal * 1.9 + sin(t * 0.3) * 12
            dpfSoot = 12.6 + t * 0.002
            dpfDiff = 18 + (rpm / 4000.0) * 55
            regenAuth = 0
            noxMode = (Int(t) % 45 < 5) ? 1 : 0
            soxMode = 0
            fanPct = 18
            fan1 = 0
            fan2 = 0
            reverseSw = 0

        case .dpfRegen:
            let regenT = Date().timeIntervalSince(scenarioStartTime)
            speed = 86 + sin(t * 0.2) * 8
            gear = 5
            rpm = speed * 23.2
            pedal = 32 + sin(t * 0.4) * 8
            boostTarget = 1540 + sin(t * 0.4) * 90
            boostAbs = boostTarget - 18
            railTarget = 980
            rail = 975 + sin(t * 2) * 12
            coolant = 91.5 + sin(t * 0.15) * 1.2
            oil = 101.8 + sin(t * 0.1) * 1.4
            dpfTemp = 612 + sin(t * 0.6) * 22
            sootMassInRegen = max(2.1, 21.4 - regenT * 0.08)
            dpfSoot = sootMassInRegen
            dpfDiff = 42 + sin(t * 0.5) * 8
            regenAuth = 1
            noxMode = 0
            soxMode = 1
            fanPct = 82
            fan1 = 1
            fan2 = 1
            reverseSw = 0

        case .parkingAndBattery:
            speed = 4.2 + abs(sin(t * 0.5)) * 2.5
            gear = -1
            rpm = 920 + abs(sin(t * 0.6)) * 220
            pedal = 8
            boostTarget = 1030
            boostAbs = 1028
            railTarget = 350
            rail = 352
            coolant = 76.0
            oil = 79.5
            dpfTemp = 195
            dpfSoot = 8.4
            dpfDiff = 11
            regenAuth = 0
            noxMode = 0
            soxMode = 0
            fanPct = 0
            fan1 = 0
            fan2 = 0
            reverseSw = 1

        case .warningDemo:
            speed = 42 + sin(t * 0.3) * 15
            gear = 3
            rpm = 1780 + sin(t * 0.3) * 260
            pedal = 28
            boostTarget = 1390
            boostAbs = 1210 // hafif turbo eksik basınç uyarısı için
            railTarget = 720
            rail = 710
            coolant = 98.5
            oil = 108.0
            dpfTemp = 340
            dpfSoot = 27.8
            dpfDiff = 94
            regenAuth = 0
            noxMode = 0
            soxMode = 0
            fanPct = 74
            fan1 = 1
            fan2 = 0
            reverseSw = 0
        }

        // SC017 Statik DPF Servis Oturumu aktifken aracı güvenli park / atölye rejenerasyon fiziğine geçir
        var staticPhaseCode: UInt8 = 0
        var staticResultCode: UInt8 = 0
        var staticProgressPct: Double = 0.0
        var staticAltWatts: Double? = nil

        if isExtendedDiagSessionActive {
            speed = 0.0
            gear = 0
            pedal = 0.0
            coolant = max(84.0, coolant)

            if let started = staticRegenStartedAt {
                let elapsedRegen = Date().timeIntervalSince(started)
                if elapsedRegen < 5.0 {
                    // 1. Isınma Fazı (0..5 sn)
                    let frac = elapsedRegen / 5.0
                    staticPhaseCode = 1
                    staticResultCode = 0
                    staticProgressPct = 5.0 + frac * 20.0
                    rpm = 2480 + sin(t * 3.0) * 25
                    dpfTemp = 320.0 + frac * 240.0
                    dpfSoot = staticRegenSootGrams
                    staticAltWatts = 1420.0
                } else if elapsedRegen < 17.0 {
                    // 2. Temizleme Fazı (5..17 sn)
                    let frac = (elapsedRegen - 5.0) / 12.0
                    staticPhaseCode = 2
                    staticResultCode = 0
                    staticProgressPct = 25.0 + frac * 63.0
                    rpm = 2520 + sin(t * 3.2) * 20
                    dpfTemp = 608.0 + sin(t * 1.1) * 14.0
                    staticRegenSootGrams = max(1.8, 18.8 - frac * 17.0)
                    dpfSoot = staticRegenSootGrams
                    dpfDiff = 34.0 - frac * 18.0
                    regenAuth = 1
                    fanPct = 85
                    fan1 = 1
                    fan2 = 1
                    staticAltWatts = 1650.0
                } else if elapsedRegen < 23.0 {
                    // 3. Soğutma Fazı (17..23 sn)
                    let frac = (elapsedRegen - 17.0) / 6.0
                    staticPhaseCode = 3
                    staticResultCode = 0
                    staticProgressPct = 88.0 + frac * 12.0
                    rpm = 1350 - frac * 450.0
                    dpfTemp = 580.0 - frac * 240.0
                    dpfSoot = 1.8
                    dpfDiff = 9.0
                    fanPct = 70
                    fan1 = 1
                    staticAltWatts = 1280.0
                } else {
                    // 4. Başarıyla Tamamlandı (23+ sn)
                    staticPhaseCode = 4
                    staticResultCode = 1 // Bosch Vxx_pft_asd_rgn: 1 = success of regeneration
                    staticProgressPct = 100.0
                    rpm = 820
                    dpfTemp = 265.0
                    staticRegenSootGrams = 1.8
                    dpfSoot = 1.8
                    dpfDiff = 7.0
                    staticAltWatts = 920.0
                }
            } else if staticRegenStoppedByUser {
                staticPhaseCode = 5
                staticResultCode = 0
                staticProgressPct = 0.0
                rpm = 820
                dpfTemp = 285.0
                dpfSoot = staticRegenSootGrams
                staticAltWatts = 860.0
            } else {
                // Ön-koşul bekleme durumu (araç sabit, motor çalışıyor, kurum ~18.8 g)
                staticPhaseCode = 0
                staticResultCode = 0
                staticProgressPct = 0.0
                rpm = 820 + sin(t * 2.0) * 12
                dpfSoot = staticRegenSootGrams
                staticAltWatts = 960.0
            }
        }

        // MARK: - Header + PID Encoding

        switch (header, pid) {
        // ECM 7E0 Core + Bonus + Pack2 + Pack3
        case ("7E0", "222002"): return encode22(pid, u16(rpm * 4.0))
        case ("7E0", "222003"): return encode22(pid, u16(speed / 0.01))
        case ("7E0", "222001"): return encode22(pid, u16((coolant + 273.0) / 0.1))
        case ("7E0", "222007"): return encode22(pid, u16((oil * 10.0) + 2730.0))
        case ("7E0", "222439"):
            let turbineTemp = dpfTemp + 65.0 + pedal * 2.2
            return encode22(pid, u16((turbineTemp * 10.0) + 2730.0))
        case ("7E0", "222401"): return encode22(pid, u16(boostAbs))
        case ("7E0", "222402"): return encode22(pid, u16(boostTarget))
        case ("7E0", "222009"): return encode22(pid, u16(1013))
        case ("7E0", "22240D"): return encode22(pid, u16((32.5 + sin(t * 0.2) * 3.0 + 273.0) / 0.1))
        case ("7E0", "222801"): return encode22(pid, u16(rail))
        case ("7E0", "222802"): return encode22(pid, u16(railTarget))
        case ("7E0", "22242C"): return encode22(pid, u16(dpfSoot * 100.0))
        case ("7E0", "22242E"): return encode22(pid, u16(max(1.5, dpfSoot * 0.85) * 100.0))
        case ("7E0", "222442"): return encode22(pid, u16((dpfTemp * 10.0) + 2730.0))
        case ("7E0", "222542"): return encode22(pid, u16(dpfDiff + 32768.0))
        case ("7E0", "22F404"): return encode22(pid, [u8((pedal * 0.75 + 15.0) / 0.392157)])
        case ("7E0", "22202E"): return encode22(pid, u16(pedal * 8.0))
        case ("7E0", "22F410"): return encode22(pid, u16((12.0 + (rpm / 4000.0) * 58.0) * 100.0))
        case ("7E0", "22F42C"): return encode22(pid, [u8((pedal > 55 ? 0 : 28) / 0.392157)])
        case ("7E0", "22F431"): return encode22(pid, u16(scenario == .warningDemo ? 340 : 12450))
        case ("7E0", "22208E"): return encode22(pid, [UInt8(clamping: gear + 5)])
        case ("7E0", "222806"):
            let lph = (regenAuth == 1 ? 7.8 : 0.65) + (pedal / 100.0) * 9.5 + (speed / 120.0) * 2.4
            let mgStrk = (lph * 835_000.0) / max(1.0, rpm * 120.0)
            return encode22(pid, u16(mgStrk / 0.01))
        case ("7E0", "22F49D"):
            let lph = (regenAuth == 1 ? 7.8 : 0.65) + (pedal / 100.0) * 9.5 + (speed / 120.0) * 2.4
            return encode22(pid, u16(lph / 0.0862275))
        case ("7E0", "22340B"):
            let owe = scenario == .warningDemo ? 5.8 : 0.0
            return encode22(pid, [0x00, u8(owe / 0.1)])
        case ("7E0", "222489"):
            let dil = scenario == .warningDemo ? 6.20 : 2.06
            return encode22(pid, u16(dil * 655.0))
        case ("7E0", "222035"): return encode22(pid, [speed > 70 ? 90 : 0])
        case ("7E0", "2225C6"): return encode22(pid, u16((35.0 + pedal * 0.55) / 0.0488))
        case ("7E0", "2221E4"): return encode22(pid, u16(2.45 / 0.001))
        case ("7E0", "2221F3"): return encode22(pid, u16(384))
        case ("7E0", "222132"): return encode22(pid, u16(18))
        case ("7E0", "222056"):
            let mode: UInt8 = regenAuth == 1 ? 3 : (soxMode == 1 ? 6 : (noxMode == 1 ? 5 : 1))
            return encode22(pid, [mode])
        case ("7E0", "22254F"):
            return encode22(pid, [regenAuth == 1 ? 32 : 0])
        case ("7E0", "222481"): return encode22(pid, [42])
        case ("7E0", "222485"): return encode22(pid, [1])
        case ("7E0", "222124"): return encode22(pid, [1])
        case ("7E0", "222121"): return encode22(pid, [1])
        case ("7E0", "222128"): return encode22(pid, [1])
        case ("7E0", "222052"): return encode22(pid, [coolant < 45 ? 180 : 0])
        case ("7E0", "2228E8"): return encode22(pid, u16((26.0 + 273.0) / 0.1))
        case ("7E0", "222005"):
            let v = scenario == .warningDemo ? 13.45 : (scenario == .parkingAndBattery ? 13.8 + sin(t * 0.5) * 0.6 : 14.36)
            return encode22(pid, u16(v * 100.0))
        case ("7E0", "222958"):
            let socVal = scenario == .warningDemo ? 74.0 : 88.5
            return encode22(pid, [u8(socVal / 0.5)])
        case ("7E0", "2229FD"):
            let amps = scenario == .parkingAndBattery ? sin(t * 0.5) * 28.0 : 14.6
            return encode22(pid, u16((amps + 327.675) / 0.01))
        case ("7E0", "222A08"):
            let altLoad = scenario == .parkingAndBattery ? (52 + sin(t * 0.6) * 28) : 44.0
            return encode22(pid, [u8(altLoad / 0.3921568627)])
        case ("7E0", "222057"):
            let altW = staticAltWatts ?? (scenario == .parkingAndBattery ? (950 + sin(t * 0.6) * 550) : 780.0)
            return encode22(pid, u16(altW / 10.0))
        case ("7E0", "2222AA"): return encode22(pid, u24(18420))
        // Pilot-1 ZFC (1-3-4-2 ateşleme sırası: FD06=Sil1, FD09=Sil2, FD07=Sil3, FD08=Sil4)
        case ("7E0", "22FD06"): return encode22(pid, signed16((scenario == .warningDemo ? -24.0 : -4.4) * 2.5))
        case ("7E0", "22FD09"): return encode22(pid, signed16((scenario == .warningDemo ? -18.0 : 3.2) * 2.5))
        case ("7E0", "22FD07"): return encode22(pid, signed16((scenario == .warningDemo ? 68.4 : -1.6) * 2.5))
        case ("7E0", "22FD08"): return encode22(pid, signed16((scenario == .warningDemo ? -26.4 : 2.8) * 2.5))
        // FBC Canlı Yakıt Dengeleme (geometrik sıra Sil.1..4, mg/hub)
        case ("7E0", "22FD38"): return encode22(pid, signed16((scenario == .warningDemo ? -1.45 : -0.22) * 100.0))
        case ("7E0", "22FD39"): return encode22(pid, signed16((scenario == .warningDemo ? -0.95 : 0.18) * 100.0))
        case ("7E0", "22FD3A"): return encode22(pid, signed16((scenario == .warningDemo ? 2.85 : -0.11) * 100.0))
        case ("7E0", "22FD3B"): return encode22(pid, signed16((scenario == .warningDemo ? -0.45 : 0.15) * 100.0))
        case ("7E0", "222191"): return encode22(pid, u16(coolant < 60 ? 60 : 0))
        case ("7E0", "22218D"): return encode22(pid, [coolant < 60 ? 2 : 0])
        case ("7E0", "2225BD"): return encode22(pid, [UInt8(clamping: Int(round((50.0 + sin(t * 0.18) * 5.0) * 2.0)))])
        case ("7E0", "222927"): return encode22(pid, [u8(fanPct / 0.392157)])
        case ("7E0", "222018"): return encode22(pid, [fan1])
        case ("7E0", "222019"): return encode22(pid, [fan2])
        case ("7E0", "222935"): return encode22(pid, [u8(65.0 / 0.392157)])
        case ("7E0", "22209F"): return encode22(pid, u16(82400 / 16))
        case ("7E0", "22F44E"): return encode22(pid, u16(scenario == .warningDemo ? 480 : 18500))
        case ("7E0", "22255A"):
            // 10 DPF aralığı (A..T = 20 byte -> multi-frame)
            let intervals = [480, 515, 442, 498, 530, 465, 410, 505, 472, 490]
            var bytes: [UInt8] = []
            for km in intervals {
                bytes.append(contentsOf: u16(Double(km)))
            }
            return encodeMultiFrame(prefix: "62255A", payload: bytes)

        // ECM 7E0 PyREN CLIP (25 sensör)
        case ("7E0", "2224A9"): return encode22(pid, u24(regenAuth == 1 ? 12 : 384))
        case ("7E0", "222488"): return encode22(pid, u16(regenAuth == 1 ? 1 : 412))
        case ("7E0", "222487"): return encode22(pid, u16(11.4 * 10.0))
        case ("7E0", "2224A5"): return encode22(pid, u16(2.15 * 100.0))
        case ("7E0", "222432"): return encode22(pid, u16(((regenAuth == 1 ? 625.0 : 280.0) * 10.0) + 2730.0))
        case ("7E0", "222447"): return encode22(pid, u16((95.0 + (rpm / 4000.0) * 240.0) * 10.0))
        case ("7E0", "22246D"): return encode22(pid, [isExtendedDiagSessionActive ? staticResultCode : regenAuth])
        case ("7E0", "222010"): return encode22(pid, [0x30]) // 0x30 = RUNNING (TOURNANT)
        case ("7E0", "222166"):
            // Bit 0 = güvenlik izni (üst bit 0x80 dolu gönderilerek bit maskesi sürekli doğrulanır)
            let authBit: UInt8 = (speed < 0.5 && (scenario != .warningDemo || isExtendedDiagSessionActive)) ? 0x01 : 0x00
            return encode22(pid, [0x80 | authBit])
        case ("7E0", "222434"):
            // Alt 3 bit = statik rejenerasyon fazı (üst bit 0xA0 dolu gönderilerek 3-bit maske doğrulanır)
            return encode22(pid, [0xA0 | (staticPhaseCode & 0x07)])
        case ("7E0", "222486"):
            let rawPct = UInt8(clamping: Int((min(100.0, max(0.0, staticProgressPct)) / 0.392156863).rounded()))
            return encode22(pid, [rawPct])
        case ("7E0", "222407"): return encode22(pid, u16((pedal > 55 || regenAuth == 1 ? 0.0 : 26.5) / 0.0488))
        case ("7E0", "222564"): return encode22(pid, u16((pedal > 55 || regenAuth == 1 ? 0.0 : 34.0) / 0.0488))
        case ("7E0", "2228C9"): return encode22(pid, u16((68.0 + 273.0) / 0.1))
        case ("7E0", "222403"): return encode22(pid, u16((68.0 - pedal * 0.35) / 0.01))
        case ("7E0", "222404"): return encode22(pid, u16(88.0 / 0.0488))
        case ("7E0", "22256B"): return encode22(pid, u16(76.0 * 20.492))
        case ("7E0", "222004"): return encode22(pid, u16(((18.0 + pedal * 2.15) * 32.0) + 12800.0))
        case ("7E0", "222008"): return encode22(pid, u16(((38.5 + sin(t * 0.05) * 2.0) * 10.0) + 2730.0))
        case ("7E0", "222809"): return encode22(pid, u16((4.2 + pedal * 0.34) * 100.0))
        case ("7E0", "22280D"): return encode22(pid, u16((regenAuth == 1 ? 6.40 : 0.0) * 100.0))
        case ("7E0", "222171"): return encode22(pid, [0])
        case ("7E0", "22201A"): return encode22(pid, [coolant < 45 ? 1 : 0])
        case ("7E0", "222025"): return encode22(pid, [pedal < 5 && speed > 10 ? 1 : 0])
        case ("7E0", "222045"): return encode22(pid, [gear == 0 ? 1 : 0])
        case ("7E0", "22222A"): return encode22(pid, u16(11.8 * 10.0))
        case ("7E0", "222229"): return encode22(pid, [1])
        case ("7E0", "222006"): return encode22(pid, u24(124851))
        case ("7E0", "2222AB"): return encode22(pid, u24(18422))

        // Cluster 743
        case ("743", "222203"): return encode22(pid, u16(31.4 * 100))
        case ("743", "222202"): return encode22(pid, u16(31.6 * 100))
        case ("743", "222201"): return encode22(pid, u16((31.5 + sin(t * 0.9) * 0.6) * 100))
        case ("743", "222005"): return encode22(pid, u16(142))
        case ("743", "222102"): return encode22(pid, u16(18.4 / 0.05))
        case ("743", "222101"): return encode22(pid, u16(342))
        case ("743", "222104"): return encode22(pid, u24(415 * 60))
        case ("743", "22200C"): return encode22(pid, [0x00, 0x00, 0x00, UInt8(clamping: 19 + 40)])
        case ("743", "222006"): return encode22(pid, u16(14.28 * 1000))
        case ("743", "222001"): return encode22(pid, [speed < 1 ? 1 : 0])
        case ("743", "220207"): return encode22(pid, u24(124850))
        case ("743", "222604"):
            let km = scenario == .warningDemo ? 131240.0 : 124848.5
            return encode22(pid, u32(km * 100))
        // Cluster 743 PyREN CLIP (5 sensör)
        case ("743", "220203"): return encode22(pid, u16(9450))
        case ("743", "220204"): return encode22(pid, u16(245))
        case ("743", "22020D"): return encode22(pid, u16(9450))
        case ("743", "222008"): return encode22(pid, [0])
        case ("743", "222002"): return encode22(pid, [0])

        // BCM 745 (T4_VS Ph2)
        case ("745", "228000"): return encode22(pid, u16(14.32 * 100))
        case ("745", "224031"): return encode22(pid, u16((scenario == .warningDemo ? 74.0 : 88.5) * 100.0))
        case ("745", "226002"):
            let amps = scenario == .parkingAndBattery ? sin(t * 0.5) * 28.0 : 14.6
            return encode22(pid, signed16(amps / 0.1))
        case ("745", "226006"):
            let altLoad = scenario == .parkingAndBattery ? (52 + sin(t * 0.6) * 28) : 44.0
            return encode22(pid, u16(altLoad / 0.01))
        case ("745", "224039"): return encode22(pid, [u8(24 + 40)])
        case ("745", "22402E"): return encode22(pid, u16((scenario == .warningDemo ? 11.95 : 12.64) * 1000.0))
        case ("745", "226009"): return encode22(pid, u16(14.40 / 0.001))
        case ("745", "226038"): return encode22(pid, u16((scenario == .warningDemo ? 7.35 : 8.95) / 0.001))
        case ("745", "228081"): return encode22(pid, [UInt8(scenario == .warningDemo ? 2 : 1)])
        case ("745", "2134"):
            return encodeMultiFrame(prefix: "6134", payload: u16(4820) + u16(615) + [0, 0, 0, 0])
        // BCM 745 PyREN CLIP (4 sensör)
        case ("745", "228005"): return encode22(pid, u32(412000))
        case ("745", "2200C5"): return encode22(pid, u16(68.5 / 0.01))
        case ("745", "224015"): return encode22(pid, u16(1842))
        case ("745", "228003"): return encode22(pid, [4])

        // EMM 74D
        case ("74D", "228050"): return encode22(pid, [u8(((scenario == .warningDemo ? 74.0 : 88.5) - 69.0) / 0.5)])
        case ("74D", "228049"):
            let v = scenario == .warningDemo ? 13.45 : (scenario == .parkingAndBattery ? 13.8 + sin(t * 0.5) * 0.6 : 14.36)
            return encode22(pid, u16(v / 0.0625))
        case ("74D", "228057"): return encode22(pid, u16((scenario == .parkingAndBattery ? (52 + sin(t * 0.6) * 28) : 44.0) / 0.39063))
        case ("74D", "228042"): return encode22(pid, u16(25 + 32768))
        case ("74D", "228002"): return encode22(pid, u32(18420))
        case ("74D", "228069"): return encode22(pid, u32(7210))
        case ("74D", "228063"): return encode22(pid, u32(11210))
        case ("74D", "228001"): return encode22(pid, [1])
        case ("74D", "228012"): return encode22(pid, [0])
        case ("74D", "228013"): return encode22(pid, [0])
        case ("74D", "228014"): return encode22(pid, [gear == 0 ? 1 : 0])
        case ("74D", "228015"): return encode22(pid, [reverseSw])
        case ("74D", "228061"): return encode22(pid, u24(124847.2 * 100))
        case ("74D", "2134"):
            // 44 byte EMM 2134 payload (index 0..43 -> A..AR)
            var p = [UInt8](repeating: 0, count: 44)
            let amps = scenario == .parkingAndBattery ? sin(t * 0.5) * 28.0 : 14.6
            let ampEnc = u16((amps + 200.0) / 0.01)
            p[23] = ampEnc[0]; p[24] = ampEnc[1] // X, Y

            let sleepV = scenario == .warningDemo ? 11.95 : 12.64
            let sleepEnc = u16((sleepV - 11.5) / 0.001)
            p[28] = sleepEnc[0]; p[29] = sleepEnc[1] // AC, AD

            let crankV = scenario == .warningDemo ? 7.35 : 9.10
            let crankEnc = u16(crankV / 0.001)
            p[30] = crankEnc[0]; p[31] = crankEnc[1] // AE, AF

            let altW = scenario == .parkingAndBattery ? (950 + sin(t * 0.6) * 550) : 780.0
            let altEnc = u16(altW)
            p[37] = altEnc[0]; p[38] = altEnc[1] // AL, AM
            return encodeMultiFrame(prefix: "6134", payload: p)
        // EMM 74D PyREN CLIP (2 sensör)
        case ("74D", "228022"): return encode22(pid, [1])
        case ("74D", "2110"): return encodeMultiFrame(prefix: "6110", payload: [0x80, 0x00, 0x00, 0x00, 0x00, 0x00])

        // ABS 740
        case ("740", "224B0E"): return encode22(pid, [pedal < 8 ? 24 : 0])
        case ("740", "220100"):
            let steer = sin(t * 0.45) * 38.0
            return encode22(pid, u16((steer + 3276.7) / 0.1))
        case ("740", "224B0B"):
            let latG = sin(t * 0.45) * 0.34
            return encode22(pid, [u8((latG + 2.54) / 0.02)])
        case ("740", "224B07"):
            let longG = cos(t * 0.25) * 2.1
            return encode22(pid, [u8((longG + 12.7) / 0.1)])
        case ("740", "224B0C"):
            let yaw = sin(t * 0.45) * 14.0
            return encode22(pid, u16((yaw + 6553.4) / 0.2))
        case ("740", "224B00"): return encode22(pid, u16((speed + 0.1) / 0.01))
        case ("740", "224B01"): return encode22(pid, u16((speed - 0.1) / 0.01))
        case ("740", "224B02"): return encode22(pid, u16(speed / 0.01))
        case ("740", "224B03"): return encode22(pid, u16((speed + 0.2) / 0.01))
        case ("740", "224B06"):
            let absKm = scenario == .warningDemo ? 131246.0 : 124852.4
            let raw = UInt32(absKm / 0.01) & 0x0FFFFFFF
            return encode22(pid, [
                UInt8((raw >> 24) & 0x0F) | 0x20,
                UInt8((raw >> 16) & 0xFF),
                UInt8((raw >> 8) & 0xFF),
                UInt8(raw & 0xFF)
            ])
        // ABS 740 PyREN CLIP (4 sensör)
        case ("740", "224B42"): return encode22(pid, u16((cos(t * 0.45) * 22.0 + 3276.7) / 0.1))
        case ("740", "224B4E"): return encode22(pid, [u8(750.0 / 50.0)])
        case ("740", "22012F"): return encode22(pid, [u8(14.3 / 0.1)])
        case ("740", "224B35"):
            return encodeMultiFrame(prefix: "624B35", payload: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

        // EPS 742
        case ("742", "220112"): return encode22(pid, signed16(sin(t * 0.45) * 3.8 * 10.0))
        case ("742", "22012E"): return encode22(pid, [UInt8(bitPattern: Int8(38 / 2))])
        case ("742", "22012F"): return encode22(pid, u16(14.22 * 256.0))
        // EPS 742 PyREN CLIP (4 sensör)
        case ("742", "22012C"): return encode22(pid, [UInt8(bitPattern: Int8(clamping: Int((sin(t * 0.45) * 8.0).rounded())))])
        case ("742", "220115"): return encode22(pid, [speed < 30 ? 95 : 62])
        case ("742", "220160"): return encode22(pid, [100])
        case ("742", "220207"): return encode22(pid, u24(124849.4 * 100))

        // Park 74E
        case ("74E", "222037"):
            let baseDist = scenario == .parkingAndBattery ? max(24, Int(170 - (t.truncatingRemainder(dividingBy: 12.0)) * 12)) : 255
            let sd = UInt8(clamping: min(255, baseDist + 18))
            let si = UInt8(clamping: min(255, baseDist))
            let sgi = UInt8(clamping: min(255, baseDist + 6))
            let sgd = UInt8(clamping: min(255, baseDist + 24))
            var p = [UInt8](repeating: 0xFF, count: 12)
            p[0] = sd; p[3] = si; p[6] = sgi; p[9] = sgd
            return encodeMultiFrame(prefix: "622037", payload: p)
        case ("74E", "222035"):
            let baseDist = scenario == .parkingAndBattery ? max(24, Int(170 - (t.truncatingRemainder(dividingBy: 12.0)) * 12)) : 255
            return encode22(pid, [UInt8(clamping: baseDist)])

        // Klima 744
        case ("744", "2121"): return encode21(pid, [u8((5.4 + sin(t * 0.2) * 0.8 + 40.0) / 0.4)])
        case ("744", "2143"): return encode21(pid, [u8((1150.0 + sin(t * 0.3) * 200.0) / 50.0)])

        // HFM 799
        case ("799", "2174"):
            return encodeMultiFrame(prefix: "6174", payload: [0x00, 0x00, 0x12, 0x00, 0x00, 0x00]) // C & 7 == 2 kart

        // Airbag 752
        case ("752", "22A002"):
            return encode22(pid, [scenario == .warningDemo ? 0x20 : 0x00, 0x00])

        // MediaNav 712
        case ("712", "226501"): return encode22(pid, [u8((14.1 - 5.0) / 0.5)])
        case ("712", "227701"): return encode22(pid, [0x49]) // 9 GPS uydusu (0x40 | 0x09)
        case ("712", "222901"): return encodeMultiFrame(prefix: "622901", payload: [0x00, 0x00, 0x00, 68, 0x00, 0x00])

        default:
            return nil
        }
    }

    private func simulatedUDSDTCResponse(for header: String, maskHex: String = "AF") -> String {
        let prefix = "5902\(maskHex)"
        if scenario == .warningDemo {
            switch header {
            case "7E0":
                // P0299-00 (02 99 00, status 0x09 -> TestFailed+Confirmed) + P2002-00 (20 02 00, status 0x04 -> Pending)
                return encodeMultiFrame(prefix: prefix, payload: [0x02, 0x99, 0x00, 0x09, 0x20, 0x02, 0x00, 0x04])
            case "745":
                // B1214-00 (92 14 00, status 0x08 -> Confirmed)
                return "\(prefix)92140008"
            default:
                return prefix
            }
        }
        return prefix
    }

    // MARK: - Hex Encoding Helpers

    private func encode22(_ pid: String, _ payload: [UInt8]) -> String {
        let suffix = String(pid.dropFirst(2))
        let hex = payload.map { String(format: "%02X", $0) }.joined()
        return "62\(suffix)\(hex)"
    }

    private func encode21(_ pid: String, _ payload: [UInt8]) -> String {
        let suffix = String(pid.dropFirst(2))
        let hex = payload.map { String(format: "%02X", $0) }.joined()
        return "61\(suffix)\(hex)"
    }

    private func encodeMultiFrame(prefix: String, payload: [UInt8]) -> String {
        let fullHex = prefix + payload.map { String(format: "%02X", $0) }.joined()
        let byteLen = fullHex.count / 2
        let lenLine = String(format: "%03X", byteLen)
        var lines: [String] = [lenLine]
        let chars = Array(fullHex)
        let chunkHexSize = 14 // 7 byte per ISO-TP chunk
        var seq = 0
        var offset = 0
        while offset < chars.count {
            let end = min(offset + chunkHexSize, chars.count)
            let chunk = String(chars[offset..<end])
            lines.append(String(format: "%X:%@", seq, chunk))
            seq = (seq + 1) & 0xF
            offset = end
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Simulated UDS 22F1xx Identity & EDC17C84 IMA Responses

    private func simulatedIdentityResponse(header: String, pid: String) -> String? {
        // EDC17C84 (7E0) Doğrulanmış Enjektör IMA Kodları (PyREN FG0111733 / DDT2000)
        if header == "7E0" {
            switch pid {
            case "22FDC5": return encode22ASCII(pid, "8I7A2K5")
            case "22FD0E": return encode22ASCII(pid, "6B4E9M2")
            case "22FD0F": return encode22ASCII(pid, "A3H8N1C")
            case "22FD10": return encode22ASCII(pid, "7K2D5P8")
            default: break
            }
        }

        guard pid.hasPrefix("22F1") || pid == "2180" || pid == "2181" else { return nil }

        let demoVIN = "VF15R0G0H59123456"

        // Renault DiagOnCAN 2180 & 2181 yanıtları (gerçek Clio IV Ph2 mimarisinde BCM 745 ve ABS 740 dahil 8 beyin destekler)
        if pid == "2181" {
            if header == "74E" || header == "752" { return "7F2112" }
            let vinPayload = Array(demoVIN.utf8) + [0xA5, 0x5A] // 17 byte VIN + 2 byte CRC
            return encodeMultiFrame(prefix: "6181", payload: vinPayload)
        }

        if pid == "2180" {
            let r2Configs: [String: (partLower: String, vdiag: UInt8, itg: String, hwLower: String, sw: [UInt8], ed: [UInt8], cal: [UInt8], partBPL: UInt8, hwBPL: UInt8)] = [
                "745": ("17689", 0x45, "4BE", "10412", [0x11, 0x04], [0x11, 0x04], [0x19, 0x82], 0x02, 0x01),
                "740": ("08914", 0x09, "037", "01205", [0x09, 0x10], [0x05, 0x41], [0x91, 0x02], 0x01, 0x01),
                "743": ("06812", 0x08, "214", "01140", [0x14, 0x08], [0x08, 0x02], [0x99, 0x21], 0x01, 0x01),
                "742": ("03412", 0x04, "345", "00981", [0x04, 0x20], [0x04, 0x20], [0x01, 0x05], 0x01, 0x01),
                "744": ("05832", 0x04, "269", "01040", [0x02, 0x09], [0x02, 0x09], [0x00, 0x12], 0x02, 0x01),
                "74D": ("64521", 0x07, "A73", "60118", [0x07, 0x12], [0x07, 0x12], [0x88, 0x10], 0x01, 0x01),
                "799": ("03198", 0x06, "009", "00811", [0x06, 0x03], [0x06, 0x03], [0x77, 0x41], 0x01, 0x01),
                "712": ("57892", 0x11, "837", "50912", [0x09, 0x13], [0x09, 0x13], [0x90, 0x01], 0x01, 0x01)
            ]
            guard let cfg = r2Configs[header] else { return "7F2112" }
            var p: [UInt8] = []
            p.append(contentsOf: Array(cfg.partLower.prefix(5).utf8))
            p.append(cfg.vdiag)
            p.append(contentsOf: Array(cfg.itg.prefix(3).utf8))
            p.append(contentsOf: Array(cfg.hwLower.prefix(5).utf8))
            p.append(contentsOf: cfg.sw)
            p.append(contentsOf: cfg.ed)
            p.append(contentsOf: cfg.cal)
            p.append(cfg.partBPL)
            p.append(cfg.hwBPL)
            p.append(contentsOf: [0x00, 0x00])
            return encodeMultiFrame(prefix: "6180", payload: p)
        }

        // Gerçek Clio IV Ph2 uyumu: BCM (745) ve ABS (740) 22F1xx desteklemez -> 7F 22 31 döndürüp 2180/2181 fallback yolunu doğrular
        if header == "745" || header == "740" {
            return "7F2231"
        }

        struct MockECUIdentity {
            let partNumber: String       // 22F187
            let vin: String?             // 22F190 (nil -> 7F 22 31)
            let hardwareNumber: String   // 22F191
            let softwareNumber: String   // 22F194
            let softwareVersion: String  // 22F195
            let calibrationRef: String?  // 22F188
            let supplier: String         // 22F18A
            let serialNumber: String?    // 22F18C
        }

        let catalog: [String: MockECUIdentity] = [
            "7E0": MockECUIdentity(
                partNumber: "237107231R",
                vin: demoVIN,
                hardwareNumber: "237106154R",
                softwareNumber: "10SW024680",
                softwareVersion: "G10_240_620",
                calibrationRef: "237618492R",
                supplier: "BOSCH EDC17C84",
                serialNumber: "0281034218001948"
            ),
            "743": MockECUIdentity(
                partNumber: "248106812R",
                vin: demoVIN,
                hardwareNumber: "248101140R",
                softwareNumber: "SW14.08.02",
                softwareVersion: "08.02",
                calibrationRef: "248109921R",
                supplier: "JCI / VISTEON",
                serialNumber: "TDB98PH20048192"
            ),
            "745": MockECUIdentity(
                partNumber: "284B17689R",
                vin: demoVIN,
                hardwareNumber: "284B10412R",
                softwareNumber: "T4VS_PH2_11",
                softwareVersion: "11.04",
                calibrationRef: "284B19820R",
                supplier: "CONTINENTAL",
                serialNumber: "BCM492018003421"
            ),
            "74D": MockECUIdentity(
                partNumber: "284B64521R",
                vin: demoVIN,
                hardwareNumber: "284B60118R",
                softwareNumber: "EMM_T4_07",
                softwareVersion: "07.12",
                calibrationRef: "284B68810R",
                supplier: "LEAR CORP",
                serialNumber: "EMM18054291003"
            ),
            "740": MockECUIdentity(
                partNumber: "476608914R",
                vin: demoVIN,
                hardwareNumber: "476601205R",
                softwareNumber: "ESP90_X98",
                softwareVersion: "05.41",
                calibrationRef: "476609102R",
                supplier: "BOSCH ESP9.0",
                serialNumber: "026595631200841"
            ),
            "742": MockECUIdentity(
                partNumber: "488103412R",
                vin: demoVIN,
                hardwareNumber: "488100981R",
                softwareNumber: "EPS_X98_04",
                softwareVersion: "04.20",
                calibrationRef: nil,
                supplier: "JTEKT",
                serialNumber: "EPS180329104"
            ),
            "74E": MockECUIdentity(
                partNumber: "259904721R",
                vin: nil, // Opsiyonel VIN desteklemeyen alt modül -> 7F 22 31 test senaryosu
                hardwareNumber: "259901102R",
                softwareNumber: "UPA_B5_03",
                softwareVersion: "03.14",
                calibrationRef: nil,
                supplier: "BOSCH PARK",
                serialNumber: "026303319402"
            ),
            "744": MockECUIdentity(
                partNumber: "275105832R",
                vin: nil,
                hardwareNumber: "275101040R",
                softwareNumber: "CAMAN_02",
                softwareVersion: "02.09",
                calibrationRef: nil,
                supplier: "VALEO CLIMATE",
                serialNumber: nil
            ),
            "799": MockECUIdentity(
                partNumber: "285903198R",
                vin: demoVIN,
                hardwareNumber: "285900811R",
                softwareNumber: "HFM_X98_06",
                softwareVersion: "06.03",
                calibrationRef: "285907741R",
                supplier: "CONTINENTAL",
                serialNumber: "HFM982104829"
            ),
            "752": MockECUIdentity(
                partNumber: "985104219R",
                vin: demoVIN,
                hardwareNumber: "985101015R",
                softwareNumber: "ACU_AB10",
                softwareVersion: "10.02",
                calibrationRef: "985108412R",
                supplier: "AUTOLIV",
                serialNumber: "ALV1804921840"
            ),
            "712": MockECUIdentity(
                partNumber: "281157892R",
                vin: demoVIN,
                hardwareNumber: "281150912R",
                softwareNumber: "ULC3_9.1.3",
                softwareVersion: "9.1.3",
                calibrationRef: "281159001R",
                supplier: "LG ELECTRONICS",
                serialNumber: "LAN5200WR481920"
            )
        ]

        guard let info = catalog[header] else { return nil }

        switch pid {
        case "22F187": return encode22ASCII(pid, info.partNumber)
        case "22F190":
            guard let vin = info.vin else { return "7F2231" }
            return encode22ASCII(pid, vin)
        case "22F191": return encode22ASCII(pid, info.hardwareNumber)
        case "22F194": return encode22ASCII(pid, info.softwareNumber)
        case "22F195": return encode22ASCII(pid, info.softwareVersion)
        case "22F188":
            guard let cal = info.calibrationRef else { return "7F2231" }
            return encode22ASCII(pid, cal)
        case "22F18A": return encode22ASCII(pid, info.supplier)
        case "22F18C":
            guard let sn = info.serialNumber else { return "7F2231" }
            return encode22ASCII(pid, sn)
        default:
            return "7F2231"
        }
    }

    private func encode22ASCII(_ pid: String, _ text: String) -> String {
        let bytes = Array(text.utf8)
        let suffix = String(pid.dropFirst(2))
        if bytes.count <= 4 {
            return encode22(pid, bytes)
        }
        return encodeMultiFrame(prefix: "62\(suffix)", payload: bytes)
    }

    private func u8(_ value: Double) -> UInt8 {
        UInt8(clamping: Int(value.rounded()))
    }

    private func u16(_ value: Double) -> [UInt8] {
        let clamped = UInt16(clamping: Int(value.rounded()))
        return [UInt8((clamped >> 8) & 0xFF), UInt8(clamped & 0xFF)]
    }

    private func u24(_ value: Double) -> [UInt8] {
        let clamped = UInt32(clamping: Int64(value.rounded()))
        return [
            UInt8((clamped >> 16) & 0xFF),
            UInt8((clamped >> 8) & 0xFF),
            UInt8(clamped & 0xFF)
        ]
    }

    private func u32(_ value: Double) -> [UInt8] {
        let clamped = UInt32(clamping: Int64(value.rounded()))
        return [
            UInt8((clamped >> 24) & 0xFF),
            UInt8((clamped >> 16) & 0xFF),
            UInt8((clamped >> 8) & 0xFF),
            UInt8(clamped & 0xFF)
        ]
    }

    private func signed16(_ value: Double) -> [UInt8] {
        let clamped = Int16(clamping: Int(value.rounded()))
        let u = UInt16(bitPattern: clamped)
        return [UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)]
    }
}
