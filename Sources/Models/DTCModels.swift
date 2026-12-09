import Foundation

struct DTCStatusFlags: OptionSet, Hashable, Codable {
    let rawValue: UInt8

    static let testFailed = DTCStatusFlags(rawValue: 1 << 0)
    static let testFailedThisCycle = DTCStatusFlags(rawValue: 1 << 1)
    static let pending = DTCStatusFlags(rawValue: 1 << 2)
    static let confirmed = DTCStatusFlags(rawValue: 1 << 3)
    static let testNotCompletedSinceClear = DTCStatusFlags(rawValue: 1 << 4)
    static let testFailedSinceClear = DTCStatusFlags(rawValue: 1 << 5)
    static let warningIndicator = DTCStatusFlags(rawValue: 1 << 7)

    var labelsTR: [String] {
        var tags: [String] = []
        if contains(.testFailed) { tags.append("Aktif") }
        if contains(.confirmed) { tags.append("Onaylı") }
        if contains(.pending) { tags.append("Bekleyen") }
        if contains(.warningIndicator) { tags.append("Arıza Lambası") }
        if tags.isEmpty && rawValue != 0 {
            tags.append("Geçmiş Kayıt")
        }
        return tags
    }
}

enum DTCSeverity: String, Codable {
    case critical = "Kritik"
    case warning = "Uyarı"
    case info = "Bilgi"
}

struct DTCEntry: Identifiable, Hashable, Codable {
    let id: String
    let code: String
    let subtypeByte: UInt8
    let ecu: ECUModule
    let statusFlags: DTCStatusFlags
    let descriptionTR: String
    let severity: DTCSeverity

    var formattedCode: String {
        if subtypeByte > 0 {
            return String(format: "%@-%02X", code, subtypeByte)
        }
        return code
    }
}

struct ECUDTCReport: Identifiable, Hashable {
    let ecu: ECUModule
    let entries: [DTCEntry]
    let statusNote: String
    let scannedAt: Date

    var id: String { ecu.rawValue }
}

enum DTCDictionary {
    /// Renault K9K 628 / EDC17C84 ve Clio IV modülleri için yaygın arıza kodları (Salt okunur analiz)
    static let knownCodesTR: [String: (String, DTCSeverity)] = [
        // Motor (ECM - EDC17C84)
        "P0087": ("Yakıt Rail Basıncı Çok Düşük — Yüksek basınç pompası veya filtre kontrolü", .critical),
        "P0088": ("Yakıt Rail Basıncı Çok Yüksek — Regülatör valfi kontrolü", .critical),
        "P0100": ("Hava Akışmetre (MAF) Devre Arızası / Sinyal Tutarsızlığı", .warning),
        "P0110": ("Emme Havası Sıcaklık Sensörü Devre Arızası", .info),
        "P0115": ("Motor Soğutma Suyu Sıcaklık Sensörü Arızası", .warning),
        "P0190": ("Yakıt Rail Basınç Sensörü Devre Arızası", .critical),
        "P0201": ("1. Silindir Enjektör Devre / Açık Devre Arızası", .critical),
        "P0202": ("2. Silindir Enjektör Devre / Açık Devre Arızası", .critical),
        "P0203": ("3. Silindir Enjektör Devre / Açık Devre Arızası", .critical),
        "P0204": ("4. Silindir Enjektör Devre / Açık Devre Arızası", .critical),
        "P0234": ("Turbo Aşırı Basınç (Overboost) — VNT / Wastegate kontrolü", .warning),
        "P0299": ("Turbo Düşük Basınç (Underboost) — Hortum kaçağı veya VNT sıkışması", .warning),
        "P0380": ("Kızdırma Bujisi / Röle Devresi Arızası", .warning),
        "P0401": ("EGR Akışı Yetersiz — EGR valfi veya soğutucu tıkanıklığı", .warning),
        "P0409": ("EGR Pozisyon Sensörü Devre Arızası", .warning),
        "P0470": ("Egzoz / DPF Fark Basınç Sensörü Arızası", .warning),
        "P0471": ("DPF Fark Basınç Sensörü Aralık/Performans Hatası", .warning),
        "P0544": ("Egzoz Gazı Sıcaklık Sensörü (DPF Önü) Devre Arızası", .warning),
        "P0670": ("Kızdırma Bujisi Kontrol Modülü Arızası", .warning),
        "P1453": ("DPF Fark Basınç Sensörü Hortumu / Sensör Arızası", .warning),
        "P1480": ("Soğutma Fanı Kontrol Devresi", .info),
        "P1525": ("Hız Sabitleyici / Sınırlayıcı Tutarsızlığı (Motor arızası nedeniyle pasif)", .info),
        "P2002": ("Partikül Filtresi (DPF) Verimliliği Eşik Altında / Tıkanma Riski", .critical),
        "P2080": ("Egzoz Gazı Sıcaklık Sensörü Bank 1 Aralık Hatası", .warning),
        "P2263": ("Turbo Şarj Basıncı Performans / Regülasyon Hatası", .warning),
        "P242F": ("DPF Kül/Kurum Birikimi Limiti Aşıldı — Rejenerasyon Gerekli", .critical),
        "P2452": ("DPF Fark Basınç Sensörü A Devre Hatası", .warning),
        "P2453": ("DPF Fark Basınç Sensörü Sinyal Sapması", .warning),
        "P2463": ("DPF Kurum Yükü Çok Yüksek (Zorunlu Servis Rejeni Riski)", .critical),

        // ABS / Şasi
        "C0031": ("Ön Sol Tekerlek Hız Sensörü Sinyal/Devre Hatası", .critical),
        "C0034": ("Ön Sağ Tekerlek Hız Sensörü Sinyal/Devre Hatası", .critical),
        "C0037": ("Arka Sol Tekerlek Hız Sensörü Sinyal/Devre Hatası", .critical),
        "C003A": ("Arka Sağ Tekerlek Hız Sensörü Sinyal/Devre Hatası", .critical),
        "C0051": ("Direksiyon Açı Sensörü (SAS) Kalibrasyon / Sinyal Hatası", .warning),

        // BCM / EMM / TPMS / Park / Airbag
        "B1004": ("BCM İç Besleme / Düşük Akü Voltajı Kaydı", .info),
        "B1214": ("Lastik Basınç (TPMS) Sensörü Sinyal Kaybı / Düşük Pil", .info),
        "B1500": ("Park Sensörü (Arka) Ultrasonik Kapsül Arızası", .info),
        "U0100": ("CAN İletişim Zaman Aşımı — ECM ile Bağlantı Kaybı", .warning),
        "U0121": ("CAN İletişim Zaman Aşımı — ABS/ESC Modülü", .warning),
        "U0140": ("CAN İletişim Zaman Aşımı — BCM Modülü", .warning)
    ]

    static func describe(code: String, ecu: ECUModule) -> (String, DTCSeverity) {
        if let hit = knownCodesTR[code] {
            return hit
        }
        let prefix = code.prefix(2)
        switch prefix {
        case "P0", "P2":
            return ("Güç Aktarma / Motor Kodu (\(ecu.shortName)) — Detaylı kontrol önerilir", .warning)
        case "P1", "P3":
            return ("Renault Üretici Motor Kodu (\(ecu.shortName))", .warning)
        case "C0", "C1":
            return ("Şasi / ABS / Direksiyon Kodu (\(ecu.shortName))", .warning)
        case "B0", "B1":
            return ("Gövde / Konfor / Güvenlik Kodu (\(ecu.shortName))", .info)
        case "U0", "U1":
            return ("CAN-Bus Ağ İletişim Kaydı (\(ecu.shortName))", .info)
        default:
            return ("Tanımsız UDS Kodu (\(ecu.shortName))", .info)
        }
    }

    /// 3-byte ISO 14229 DTC (high, mid, subtype) -> ("P0409", subtype)
    static func decodeUDSCode(high: UInt8, mid: UInt8) -> String {
        let systems = ["P", "C", "B", "U"]
        let sysIndex = Int((high & 0xC0) >> 6)
        let d1 = Int((high & 0x30) >> 4)
        let d2 = Int(high & 0x0F)
        let d3 = Int((mid & 0xF0) >> 4)
        let d4 = Int(mid & 0x0F)
        return String(format: "%@%X%X%X%X", systems[sysIndex], d1, d2, d3, d4)
    }
}
