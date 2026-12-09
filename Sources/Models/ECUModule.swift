import Foundation
import SwiftUI

/// Renault Clio IV Ph2 (x98Ph2) 1.5 dCi (K9K 628) CAN-Bus kontrol üniteleri (11 ECU)
enum ECUModule: String, CaseIterable, Identifiable, Codable {
    case ecm
    case cluster
    case bcm
    case emm
    case abs
    case eps
    case park
    case caman
    case hfm
    case airbag
    case medianav

    var id: String { rawValue }

    /// TX CAN Header (ATSH)
    var txHeader: String {
        switch self {
        case .ecm: return "7E0"
        case .cluster: return "743"
        case .bcm: return "745"
        case .emm: return "74D"
        case .abs: return "740"
        case .eps: return "742"
        case .park: return "74E"
        case .caman: return "744"
        case .hfm: return "799"
        case .airbag: return "752"
        case .medianav: return "712"
        }
    }

    /// RX CAN Address (ATCRA)
    var rxHeader: String {
        switch self {
        case .ecm: return "7E8"
        case .cluster: return "763"
        case .bcm: return "765"
        case .emm: return "76D"
        case .abs: return "760"
        case .eps: return "762"
        case .park: return "76E"
        case .caman: return "764"
        case .hfm: return "7B9"
        case .airbag: return "772"
        case .medianav: return "732"
        }
    }

    var shortName: String {
        switch self {
        case .ecm: return "ECM"
        case .cluster: return "Cluster"
        case .bcm: return "BCM"
        case .emm: return "EMM"
        case .abs: return "ABS/ESC"
        case .eps: return "EPS"
        case .park: return "Park"
        case .caman: return "Klima"
        case .hfm: return "HFM"
        case .airbag: return "Airbag"
        case .medianav: return "MediaNav"
        }
    }

    var displayNameTR: String {
        switch self {
        case .ecm: return "Motor Beyni (EDC17C84)"
        case .cluster: return "Gösterge Paneli (TdB)"
        case .bcm: return "Gövde Beyni (BCM/UCH)"
        case .emm: return "Enerji Yönetimi (EMM)"
        case .abs: return "ABS / ESP / Dinamik"
        case .eps: return "Elektrikli Direksiyon"
        case .park: return "Park Sensörü (Bosch)"
        case .caman: return "Manuel Klima (CAMAN)"
        case .hfm: return "Eller Serbest / Kart (HFM)"
        case .airbag: return "Hava Yastığı (ACU)"
        case .medianav: return "MediaNav (ULC Gen3)"
        }
    }

    var symbolName: String {
        switch self {
        case .ecm: return "engine.combustion"
        case .cluster: return "gauge.with.dots.needle.67percent"
        case .bcm: return "car.side"
        case .emm: return "battery.100.bolt"
        case .abs: return "circle.dotted.and.circle"
        case .eps: return "steeringwheel"
        case .park: return "sensor.tag.radiowaves.forward"
        case .caman: return "snowflake"
        case .hfm: return "key.radiowaves.forward"
        case .airbag: return "shield.lefthalf.filled"
        case .medianav: return "antenna.radiowaves.left.and.right"
        }
    }

    var accentColor: Color {
        switch self {
        case .ecm: return Color(red: 0.96, green: 0.77, blue: 0.00)
        case .cluster: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .bcm: return Color(red: 0.56, green: 0.45, blue: 0.98)
        case .emm: return Color(red: 0.13, green: 0.77, blue: 0.37)
        case .abs: return Color(red: 0.98, green: 0.45, blue: 0.09)
        case .eps: return Color(red: 0.93, green: 0.27, blue: 0.53)
        case .park: return Color(red: 0.08, green: 0.72, blue: 0.65)
        case .caman: return Color(red: 0.38, green: 0.65, blue: 0.98)
        case .hfm: return Color(red: 0.92, green: 0.70, blue: 0.03)
        case .airbag: return Color(red: 0.94, green: 0.27, blue: 0.27)
        case .medianav: return Color(red: 0.64, green: 0.69, blue: 0.78)
        }
    }

    static func from(txHeader: String) -> ECUModule? {
        let normalized = txHeader.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return allCases.first { $0.txHeader == normalized }
    }
}
