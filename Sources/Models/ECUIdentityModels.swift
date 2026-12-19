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

/// Tek bir UDS 22F1xx veya Renault DiagOnCAN 2180/2181 kimlik alanı sonucu
struct ECUIdentityField: Identifiable, Codable, Equatable, Sendable {
    let did: IdentityDID
    let value: String
    let rawHex: String
    let sourceCommand: String

    init(did: IdentityDID, value: String, rawHex: String, sourceCommand: String? = nil) {
        self.did = did
        self.value = value
        self.rawHex = rawHex
        self.sourceCommand = sourceCommand ?? did.rawValue
    }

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

    /// Renault DiagOnCAN `2181` (VehicleIdentification, 21 byte yanıt -> 19 byte payload; ilk 17 byte ASCII VIN) çözücüsü
    static func decodeRenault2181VIN(_ payload: [UInt8]) -> ECUIdentityField? {
        guard payload.count >= 17 else { return nil }
        let vinSlice = Array(payload.prefix(17))
        guard let vin = decodePayload(vinSlice, for: .vin), vin.count == 17 else { return nil }
        return ECUIdentityField(
            did: .vin,
            value: vin,
            rawHex: rawHex(from: vinSlice),
            sourceCommand: "2181"
        )
    }

    /// Renault DiagOnCAN `2180` (`Identification.RenaultR2`, 26 byte yanıt -> 24 byte payload) çözücüsü.
    /// PyREN SG*.xml (X98 Clio IV Ph2) resmi `BasicPartList` 5 haneli OEM ön ek tablolarını kullanır.
    static func decodeRenault2180(_ payload: [UInt8], ecu: ECUModule) -> [ECUIdentityField] {
        guard payload.count >= 20 else { return [] }
        var result: [ECUIdentityField] = []

        // 1. Parça No: payload[0..<5] (5 karakter ASCII LowerPart) + payload[20] (BasicPartList)
        let partLowerBytes = Array(payload[0..<5])
        let partBasicCode: UInt8 = payload.count > 20 ? payload[20] : 0
        if let lowerASCII = cleanFixedASCII(partLowerBytes) {
            let prefix = renaultBasicPartPrefix(ecu: ecu, code: partBasicCode, isHardware: false)
            let fullPart = prefix.isEmpty ? lowerASCII : (prefix + lowerASCII)
            let rawSlice = payload.count > 20 ? (partLowerBytes + [partBasicCode]) : partLowerBytes
            result.append(ECUIdentityField(
                did: .partNumber,
                value: fullPart,
                rawHex: rawHex(from: rawSlice),
                sourceCommand: "2180"
            ))
        }

        // 2. Üretici / Tedarikçi ITG Kodu: payload[6..<9] (fb=9..11, 3 karakter ASCII + Vdiag fb=8)
        let vdiag = payload[5]
        let itgBytes = Array(payload[6..<9])
        if let itg = cleanFixedASCII(itgBytes) {
            let supplierLabel = describeITGSupplier(itg, vdiag: vdiag)
            result.append(ECUIdentityField(
                did: .supplier,
                value: supplierLabel,
                rawHex: rawHex(from: [vdiag] + itgBytes),
                sourceCommand: "2180"
            ))
        }

        // 3. Donanım No (HW): payload[9..<14] (fb=12..16 LowerPart) + payload[21] (fb=24 HW BasicPartList)
        let hwLowerBytes = Array(payload[9..<14])
        let hwBasicCode: UInt8 = payload.count > 21 ? payload[21] : 0
        if let hwLower = cleanFixedASCII(hwLowerBytes) {
            let hwPrefix = renaultBasicPartPrefix(ecu: ecu, code: hwBasicCode, isHardware: true)
            let fullHW = hwPrefix.isEmpty ? hwLower : (hwPrefix + hwLower)
            let rawSlice = payload.count > 21 ? (hwLowerBytes + [hwBasicCode]) : hwLowerBytes
            result.append(ECUIdentityField(
                did: .hardwareNumber,
                value: fullHW,
                rawHex: rawHex(from: rawSlice),
                sourceCommand: "2180"
            ))
        }

        // 4. Yazılım No (SW): payload[14..<16] (fb=17..18, 2 byte hex)
        let swBytes = Array(payload[14..<16])
        if swBytes != [0x00, 0x00] && swBytes != [0xFF, 0xFF] {
            result.append(ECUIdentityField(
                did: .softwareNumber,
                value: String(format: "%02X%02X", swBytes[0], swBytes[1]),
                rawHex: rawHex(from: swBytes),
                sourceCommand: "2180"
            ))
        }

        // 5. Yazılım Sürümü (EditionNumber): payload[16..<18] (fb=19..20, 2 byte)
        let edBytes = Array(payload[16..<18])
        if edBytes != [0x00, 0x00] && edBytes != [0xFF, 0xFF] {
            result.append(ECUIdentityField(
                did: .softwareVersion,
                value: String(format: "%02X.%02X", edBytes[0], edBytes[1]),
                rawHex: rawHex(from: edBytes),
                sourceCommand: "2180"
            ))
        }

        // 6. Kalibrasyon No: payload[18..<20] (fb=21..22, 2 byte)
        let calBytes = Array(payload[18..<20])
        if calBytes != [0x00, 0x00] && calBytes != [0xFF, 0xFF] {
            result.append(ECUIdentityField(
                did: .calibrationRef,
                value: String(format: "%02X%02X", calBytes[0], calBytes[1]),
                rawHex: rawHex(from: calBytes),
                sourceCommand: "2180"
            ))
        }

        return result
    }

    private static func cleanFixedASCII(_ bytes: [UInt8]) -> String? {
        let valid = bytes.filter { $0 >= 0x21 && $0 <= 0x7E }
        guard !valid.isEmpty, let str = String(bytes: valid, encoding: .ascii) else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "00000" else { return nil }
        return trimmed.uppercased()
    }

    private static func describeITGSupplier(_ itg: String, vdiag: UInt8) -> String {
        let knownITG: [String: String] = [
            "001": "BOSCH",
            "037": "BOSCH",
            "4BE": "CONTINENTAL",
            "009": "CONTINENTAL",
            "214": "JCI / VISTEON",
            "345": "JTEKT",
            "A73": "LEAR CORP",
            "269": "VALEO",
            "837": "LG ELECTRONICS"
        ]
        let vdiagHex = String(format: "%02X", vdiag)
        if let vendor = knownITG[itg] {
            return "\(vendor) (ITG:\(itg) · Vdiag:\(vdiagHex))"
        }
        return "ITG:\(itg) · Vdiag:\(vdiagHex)"
    }

    private static func renaultBasicPartPrefix(ecu: ECUModule, code: UInt8, isHardware: Bool) -> String {
        guard code != 0x00 && code != 0xFF else { return "" }
        if isHardware {
            switch (ecu, code) {
            case (.abs, 0x01): return "47851"
            case (.cluster, 0x01): return "25046"
            case (.bcm, 0x01): return "284B1"
            case (.bcm, 0x02): return "285J8"
            case (.emm, 0x01): return "285J9"
            case (.emm, 0x03): return "231A0"
            case (.eps, 0x01): return "28500"
            case (.caman, 0x01): return "28526"
            case (.hfm, 0x01): return "285E2"
            case (.medianav, 0x01): return "285J1"
            default: return ""
            }
        } else {
            switch (ecu, code) {
            case (.abs, 0x01): return "47660"
            case (.abs, 0x02): return "47855"
            case (.cluster, 0x01): return "24810"
            case (.cluster, 0x02): return "285J2"
            case (.bcm, 0x01): return "284B3"
            case (.bcm, 0x02): return "284B1"
            case (.emm, 0x01): return "284B6"
            case (.emm, 0x02): return "231A0"
            case (.eps, 0x01): return "48810"
            case (.eps, 0x02): return "28504"
            case (.caman, 0x02): return "27531"
            case (.hfm, 0x01): return "28590"
            case (.hfm, 0x02): return "285J9"
            case (.medianav, 0x01): return "28115"
            case (.medianav, 0x02): return "285J1"
            default: return ""
            }
        }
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
