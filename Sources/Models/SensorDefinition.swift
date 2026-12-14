import Foundation

enum SensorCategory: String, CaseIterable, Identifiable, Codable {
    case driving = "Sürüş"
    case engine = "Motor"
    case dpf = "DPF & Emisyon"
    case battery = "Akü & Şarj"
    case park = "Park"
    case climate = "Klima & Kışlık"
    case chassis = "Şasi & ABS"
    case expertise = "Ekspertiz"
    case media = "MediaNav"

    var id: String { rawValue }
}

enum PollTier: Int, Comparable, Codable {
    case fast = 0
    case medium = 1
    case slow = 2
    case onDemand = 3

    static func < (lhs: PollTier, rhs: PollTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum SensorSourceTag: String, Codable {
    case csvMain = "TouchPlus Ana Paket"
    case csvPack2 = "Ek Paket 2"
    case csvPack3 = "Ek Paket 3 Ekspertiz"
    case coreEDC17 = "EDC17C84 Temel Motor"
    case pyrenCLIP = "PyREN CLIP (X98)"
}

struct SensorDefinition: Identifiable, Hashable {
    let id: String
    let name: String
    let shortName: String
    let ecu: ECUModule
    let modeAndPID: String
    let equation: String
    let minValue: Double
    let maxValue: Double
    let unit: String
    let category: SensorCategory
    let pollTier: PollTier
    let decimals: Int
    let requiresFlowControl: Bool
    let sourceTag: SensorSourceTag

    var header: String { ecu.txHeader }

    /// Multi-sensor aynı (ECU + PID + FlowControl) grubunu tek CAN isteğiyle okumak için anahtar
    var requestGroupKey: String {
        "\(ecu.rawValue)|\(modeAndPID)|\(requiresFlowControl ? "FC1" : "FC0")"
    }

    func formatValue(_ value: Double) -> String {
        if unit.isEmpty && decimals == 0 {
            return String(format: "%.0f", value.rounded())
        }
        return String(format: "%.\(decimals)f", value)
    }
}

struct SensorReading: Equatable {
    let sensorID: String
    let value: Double
    let rawBytes: [UInt8]
    let timestamp: Date
}

struct TimeSeriesPoint: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let value: Double
}

struct SensorPollGroup: Hashable {
    let ecu: ECUModule
    let modeAndPID: String
    let requiresFlowControl: Bool
    let sensors: [SensorDefinition]

    var key: String {
        "\(ecu.rawValue)|\(modeAndPID)|\(requiresFlowControl ? "FC1" : "FC0")"
    }
}
