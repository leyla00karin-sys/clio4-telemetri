import Foundation

struct DiscoveredBLEDevice: Identifiable, Hashable {
    let id: UUID
    let name: String
    let rssi: Int
    let isLikelyOBD: Bool
}

struct OBDLogEntry: Identifiable, Hashable {
    let id: UUID
    let timestamp: Date
    let direction: String // "TX" veya "RX"
    let message: String

    init(id: UUID = UUID(), timestamp: Date = Date(), direction: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.direction = direction
        self.message = message
    }
}

enum TransportError: Error, LocalizedError {
    case bluetoothUnavailable(String)
    case notConnected
    case connectionFailed(String)
    case timeout(String)
    case commandBlocked(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(let s): return "Bluetooth kullanılamıyor: \(s)"
        case .notConnected: return "OBD adaptörüne bağlı değil"
        case .connectionFailed(let s): return "Bağlantı başarısız: \(s)"
        case .timeout(let cmd): return "Zaman aşımı: \(cmd)"
        case .commandBlocked(let cmd): return "Güvenlik kilidi: yazma/silme komutu engellendi (\(cmd))"
        }
    }
}

protocol OBDTransport: AnyObject {
    var transportName: String { get }
    var isConnected: Bool { get }
    func sendCommand(_ command: String, timeout: TimeInterval) async throws -> String
    func disconnect() async
}
