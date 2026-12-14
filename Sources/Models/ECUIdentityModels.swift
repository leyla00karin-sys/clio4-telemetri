import Foundation

/// Standart UDS 22F1xx ECU Kimlik & Yazılım DID tanımları (salt-okunur)
enum IdentityDID: String, CaseIterable, Identifiable, Codable, Sendable {
    case partNumber = "22F187"
    case vin = "22F190"
    case hardwareNumber = "22F191"
    case softwareNumber = "22F194"
    case softwareVersion = "22F195"
    case calibrationRef = "22F188"
    case supplier = "22F18A"
    case serialNumber = "22F18C"

    var id: String { rawValue }

    /// 4 haneli UDS DID kodu (örn: "F187")
    var didCode: String {
        String(rawValue.dropFirst(2))
    }

    var labelTR: String {
        switch self {
        case .partNumber: return "Parça No (OEM)"
        case .vin: return "Şasi No (VIN)"
        case .hardwareNumber: return "Donanım No (HW)"
        case .softwareNumber: return "Yazılım No (SW)"
        case .softwareVersion: return "Yazılım Sürümü"
        case .calibrationRef: return "Kalibrasyon / Konfig. Ref"
        case .supplier: return "Üretici / Tedarikçi"
        case .serialNumber: return "ECU Seri No"
        }
    }

    var shortLabelTR: String {
        switch self {
        case .partNumber: return "Parça No"
        case .vin: return "VIN"
        case .hardwareNumber: return "HW No"
        case .softwareNumber: return "SW No"
        case .softwareVersion: return "SW Sürüm"
        case .calibrationRef: return "Kalibrasyon"
        case .supplier: return "Üretici"
        case .serialNumber: return "Seri No"
        }
    }
}

/// EDC17C84 (K9K 628) doğrulanmış salt-okunur Enjektör IMA kod DID tanımları (PyREN FG0111733 / DDT2000)
enum InjectorIMADID: Int, CaseIterable, Identifiable, Sendable {
    case cylinder1 = 1
    case cylinder2 = 2
    case cylinder3 = 3
    case cylinder4 = 4

    var id: Int { rawValue }

    var command: String {
        switch self {
        case .cylinder1: return "22FDC5"
        case .cylinder2: return "22FD0E"
        case .cylinder3: return "22FD0F"
        case .cylinder4: return "22FD10"
        }
    }

    var didCode: String {
        String(command.dropFirst(2))
    }

    var labelTR: String {
        "Silindir \(rawValue) IMA"
    }
}

/// Bir silindire ait okunan enjektör kalibrasyon (IMA) kodu
struct InjectorIMACode: Identifiable, Codable, Equatable, Sendable {
    let cylinder: Int
    let did: String
    let code: String
    let rawHex: String

    var id: Int { cylinder }
}

/// ECU kimlik tarama yanıt durumu
enum ECUIdentityReadStatus: String, Codable, Equatable, Sendable {
    case responded
    case partial
    case noResponse

    var labelTR: String {
        switch self {
        case .responded: return "Okundu"
        case .partial: return "Kısmi"
        case .noResponse: return "Yanıt Yok"
        }
    }
}

/// Tek bir UDS 22F1xx kimlik alanı sonucu
struct ECUIdentityField: Identifiable, Codable, Equatable, Sendable {
    let did: IdentityDID
    let value: String
    let rawHex: String

    var id: String { did.rawValue }
}

/// Tek bir ECU modülünün kimlik, yazılım ve (ECM için) enjektör IMA kayıtları
struct ECUIdentityRecord: Identifiable, Codable, Equatable, Sendable {
    let ecu: ECUModule
    let status: ECUIdentityReadStatus
    let fields: [ECUIdentityField]
    let injectorIMACodes: [InjectorIMACode]
    let noteTR: String
    let scannedAt: Date

    var id: String { ecu.rawValue }

    func value(for did: IdentityDID) -> String? {
        fields.first(where: { $0.did == did })?.value
    }

    var partNumber: String? { value(for: .partNumber) }
    var vin: String? { value(for: .vin) }
    var hardwareNumber: String? { value(for: .hardwareNumber) }
    var softwareNumber: String? { value(for: .softwareNumber) }
    var softwareVersion: String? { value(for: .softwareVersion) }
    var calibrationRef: String? { value(for: .calibrationRef) }
    var supplier: String? { value(for: .supplier) }
    var serialNumber: String? { value(for: .serialNumber) }
}

/// UDS 22F1xx ve Enjektör IMA ham byte dizilerini güvenli ASCII veya Hex metne çeviren çözücü
enum ECUIdentityDecoder {

    /// Ham byte dizisini boşluklu büyük harf HEX metnine çevirir
    static func rawHex(from bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// UDS kimlik payload'ını (ASCII veya ikili hex) temiz okunabilir metne çözer.
    /// Null (0x00), 0xFF dolgu ve yazdırılamaz karakterleri temizler; tamamen boş/dolgu ise `nil` döner.
    static func decodePayload(_ bytes: [UInt8], for did: IdentityDID) -> String? {
        let trimmedPadding = stripPadding(bytes)
        guard !trimmedPadding.isEmpty else { return nil }

        // VIN için 17 karakterlik alfasayısal ASCII ayıklama
        if did == .vin {
            let vinChars = trimmedPadding.compactMap { byte -> Character? in
                guard isASCIIAlphanumeric(byte) else { return nil }
                return Character(UnicodeScalar(byte))
            }
            if vinChars.count >= 11 {
                return String(vinChars.prefix(17)).uppercased()
            }
        }

        // Yazdırılabilir ASCII oranı kontrolü (0x20...0x7E)
        let printableBytes = trimmedPadding.filter { $0 >= 0x20 && $0 <= 0x7E }
        let nonZeroBytes = trimmedPadding.filter { $0 != 0x00 && $0 != 0xFF }
        guard !nonZeroBytes.isEmpty else { return nil }

        let printableRatio = Double(printableBytes.count) / Double(nonZeroBytes.count)
        if printableRatio >= 0.70, let decoded = String(bytes: printableBytes, encoding: .ascii) {
            let cleaned = normalizeWhitespace(decoded)
            if !cleaned.isEmpty {
                return cleaned
            }
        }

        // İkili (binary) yazılım sürümü veya özel hex alanı -> kompakt HEX
        return nonZeroBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// EDC17C84 Enjektör IMA kodunu (tipik 7 karakterlik Bosch alfasayısal ASCII) çözer
    static func decodeIMACode(_ bytes: [UInt8]) -> String? {
        let trimmed = stripPadding(bytes)
        guard !trimmed.isEmpty else { return nil }

        let alnum = trimmed.compactMap { byte -> Character? in
            guard isASCIIAlphanumeric(byte) else { return nil }
            return Character(UnicodeScalar(byte))
        }
        if alnum.count >= 5 {
            return String(alnum).uppercased()
        }

        let nonZero = trimmed.filter { $0 != 0x00 && $0 != 0xFF }
        guard !nonZero.isEmpty else { return nil }
        return nonZero.map { String(format: "%02X", $0) }.joined()
    }

    // MARK: - Helpers

    private static func stripPadding(_ bytes: [UInt8]) -> [UInt8] {
        var start = 0
        var end = bytes.count
        while start < end && (bytes[start] == 0x00 || bytes[start] == 0xFF || bytes[start] == 0x20) {
            start += 1
        }
        while end > start && (bytes[end - 1] == 0x00 || bytes[end - 1] == 0xFF || bytes[end - 1] == 0x20) {
            end -= 1
        }
        return Array(bytes[start..<end])
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || // 0-9
        (byte >= 0x41 && byte <= 0x5A) || // A-Z
        (byte >= 0x61 && byte <= 0x7A)    // a-z
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
