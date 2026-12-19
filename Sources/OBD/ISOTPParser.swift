import Foundation

enum ISOTPError: Error, Equatable, LocalizedError {
    case noData
    case busBusyOrError(String)
    case negativeResponse(serviceID: UInt8, nrc: UInt8)
    case unexpectedResponsePrefix(expected: String, got: String)
    case truncatedMultiFrame(received: Int, expected: Int)
    case malformedFrame(String)

    var errorDescription: String? {
        switch self {
        case .noData: return "ECU yanıt vermedi (NO DATA)"
        case .busBusyOrError(let msg): return "OBD hatası: \(msg)"
        case .negativeResponse(let sid, let nrc):
            return String(format: "UDS ret yanıtı: 7F %02X %02X", sid, nrc)
        case .unexpectedResponsePrefix(let exp, let got):
            return "Beklenmeyen yanıt ön eki (\(exp) yerine \(got))"
        case .truncatedMultiFrame(let rec, let exp):
            return "Kesik çoklu CAN çerçevesi (\(rec)/\(exp) byte)"
        case .malformedFrame(let msg):
            return "Bozuk CAN çerçevesi: \(msg)"
        }
    }
}

enum ISOTPParser {
    private static let errorTokens = [
        "NO DATA", "UNABLE TO CONNECT", "BUS INIT", "CAN ERROR",
        "STOPPED", "DATA ERROR", "BUFFER FULL", "FB ERROR", "?"
    ]

    /// ELM327 ham metin yanıtını saf UDS/OBD byte dizisine dönüştürür (örn: [0x62, 0x24, 0x2C, 0x07, 0xD0])
    static func extractResponseBytes(from rawResponse: String) throws -> [UInt8] {
        let cleaned = rawResponse
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: ">", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty {
            throw ISOTPError.noData
        }

        let upper = cleaned.uppercased()
        for err in errorTokens where upper.contains(err) {
            if err == "NO DATA" {
                throw ISOTPError.noData
            }
            throw ISOTPError.busBusyOrError(err)
        }

        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.uppercased().hasPrefix("SEARCHING") }

        guard !lines.isEmpty else {
            throw ISOTPError.noData
        }

        // UDS NRC 0x78 (ResponsePending) çerçevelerini atla; ardından gelen pozitif yanıtı çöz.
        // Eğer yalnızca 7F xx 78 geldiyse (pozitif yanıt yoksa) negativeResponse fırlat.
        var lastPendingResponse: (serviceID: UInt8, nrc: UInt8)?
        var effectiveLines: [String] = []
        for line in lines {
            if !line.contains(":"),
               let parsed = try? parseSingleLineBytes(line),
               isResponsePendingFrame(parsed) {
                lastPendingResponse = (parsed[1], parsed[2])
                continue
            }
            effectiveLines.append(line)
        }

        guard !effectiveLines.isEmpty else {
            if let pending = lastPendingResponse {
                throw ISOTPError.negativeResponse(serviceID: pending.serviceID, nrc: pending.nrc)
            }
            throw ISOTPError.noData
        }

        // Çoklu çerçeve kontrolü (ELM327 ISO-TP: "02E\n0:6134...\n1:...\n2:...")
        let hasIndexedLines = effectiveLines.contains { line in
            line.count >= 2 && line[line.index(after: line.startIndex)] == ":"
        }

        if hasIndexedLines {
            var declaredByteCount: Int?
            var frameChunks: [String] = []

            for line in effectiveLines {
                let compact = line.replacingOccurrences(of: " ", with: "")
                if let colonIdx = compact.firstIndex(of: ":") {
                    let prefix = String(compact[..<colonIdx])
                    let hexPart = String(compact[compact.index(after: colonIdx)...])
                    if Int(prefix, radix: 16) != nil {
                        // 4-bit ISO-TP sıra numarası 16. çerçevede F->0 sarar; varış sırasını koru
                        frameChunks.append(hexPart)
                    }
                } else if compact.count <= 4, let len = Int(compact, radix: 16) {
                    declaredByteCount = len
                }
            }

            guard !frameChunks.isEmpty else {
                throw ISOTPError.malformedFrame(cleaned)
            }

            let joinedHex = frameChunks.joined()

            var bytes = try hexToBytes(joinedHex)
            if let len = declaredByteCount, len > 0 {
                if bytes.count < len {
                    throw ISOTPError.truncatedMultiFrame(received: bytes.count, expected: len)
                }
                if bytes.count > len {
                    bytes = Array(bytes.prefix(len))
                }
            }
            return try validateNotNegative(bytes)
        }

        // Tek çerçeve veya başlıklı satırlar: birden fazla satır varsa geçerli veri satırlarını birleştir
        var combinedBytes: [UInt8] = []
        for line in effectiveLines {
            combinedBytes.append(contentsOf: try parseSingleLineBytes(line))
        }

        return try validateNotNegative(combinedBytes)
    }

    private static func parseSingleLineBytes(_ line: String) throws -> [UInt8] {
        let compact = line.replacingOccurrences(of: " ", with: "")
        // Eğer 3 haneli CAN header + 2 haneli PCI byte ile başlıyorsa (örn. 7E80562242C...) temizle
        if compact.count >= 5,
           (compact.hasPrefix("7") || compact.hasPrefix("6")),
           compact.count % 2 == 1 {
            let withoutHeader = String(compact.dropFirst(3))
            let raw = try hexToBytes(withoutHeader)
            if let first = raw.first, (first & 0xF0) == 0x00, Int(first) < raw.count {
                return Array(raw.dropFirst().prefix(Int(first)))
            }
            if raw.count >= 2, (raw[0] & 0xF0) == 0x10 {
                let expectedLen = ((Int(raw[0] & 0x0F)) << 8) | Int(raw[1])
                if expectedLen > 7 && raw.count - 2 < expectedLen {
                    throw ISOTPError.truncatedMultiFrame(received: max(0, raw.count - 2), expected: expectedLen)
                }
            }
        }
        let parsed = try hexToBytes(compact)
        // Tek satırda kesilmiş ham ISO-TP First Frame (örn. "100B624B35...") kontrolü
        if parsed.count >= 5, parsed.count <= 8, (parsed[0] & 0xF0) == 0x10,
           (parsed[2] == 0x62 || parsed[2] == 0x61 || parsed[2] == 0x59) {
            let expectedLen = ((Int(parsed[0] & 0x0F)) << 8) | Int(parsed[1])
            if expectedLen > 7 && parsed.count - 2 < expectedLen {
                throw ISOTPError.truncatedMultiFrame(received: parsed.count - 2, expected: expectedLen)
            }
        }
        return parsed
    }

    private static func isResponsePendingFrame(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 3 && bytes[0] == 0x7F && bytes[2] == 0x78
    }

    /// Beklenen PID'e göre (22XXXX -> 62XXXX, 21XX -> 61XX, 01XX -> 41XX) başlığı doğrular ve A.. payload byte'larını döndürür
    static func extractPayload(forPID modeAndPID: String, from rawResponse: String) throws -> [UInt8] {
        let bytes = try extractResponseBytes(from: rawResponse)
        let reqBytes = try hexToBytes(modeAndPID)
        guard !reqBytes.isEmpty else {
            throw ISOTPError.malformedFrame("Boş PID")
        }

        let expectedHeader = [reqBytes[0] &+ 0x40] + Array(reqBytes.dropFirst())
        guard bytes.count >= expectedHeader.count else {
            throw ISOTPError.malformedFrame("Yanıt çok kısa (\(bytes.count) byte)")
        }

        let actualHeader = Array(bytes.prefix(expectedHeader.count))
        guard actualHeader == expectedHeader else {
            let expHex = expectedHeader.map { String(format: "%02X", $0) }.joined()
            let gotHex = actualHeader.map { String(format: "%02X", $0) }.joined()
            throw ISOTPError.unexpectedResponsePrefix(expected: expHex, got: gotHex)
        }

        return Array(bytes.dropFirst(expectedHeader.count))
    }

    /// Toplam UDS yanıt byte uzunluğuna göre beklenen ISO-TP CAN çerçeve sayısını hesaplar
    /// (Single Frame <= 7 byte -> 1 kare; First Frame 6 byte + her Consecutive Frame 7 byte)
    static func expectedISOTPFrameCount(totalResponseBytes: Int) -> Int {
        guard totalResponseBytes > 7 else { return 1 }
        return 1 + (totalResponseBytes / 7)
    }

    /// Birleştirilmiş UDS $22 Çoklu-DID yanıtını (62 <DID1><data1> <DID2><data2> ...) her DID için ayrı payload dizisine çözer
    static func extractMultiDIDPayloads(
        didsWithLengths: [(did: String, length: Int)],
        from rawResponse: String
    ) throws -> [String: [UInt8]] {
        let bytes = try extractResponseBytes(from: rawResponse)
        guard !bytes.isEmpty else {
            throw ISOTPError.noData
        }
        guard bytes[0] == 0x62 else {
            let got = String(format: "%02X", bytes[0])
            throw ISOTPError.unexpectedResponsePrefix(expected: "62", got: got)
        }

        var result: [String: [UInt8]] = [:]
        result.reserveCapacity(didsWithLengths.count)
        var offset = 1

        for item in didsWithLengths {
            let didUpper = item.did.uppercased()
            let didBytes = try hexToBytes(didUpper)
            guard didBytes.count == 2, item.length > 0 else {
                throw ISOTPError.malformedFrame("Geçersiz DID tanımı: \(didUpper)")
            }
            guard offset + 2 + item.length <= bytes.count else {
                throw ISOTPError.malformedFrame("Çoklu-DID yanıtı kısa (\(bytes.count) byte, beklenen >= \(offset + 2 + item.length))")
            }
            guard bytes[offset] == didBytes[0], bytes[offset + 1] == didBytes[1] else {
                let got = String(format: "%02X%02X", bytes[offset], bytes[offset + 1])
                throw ISOTPError.unexpectedResponsePrefix(expected: didUpper, got: got)
            }
            let start = offset + 2
            result[didUpper] = Array(bytes[start..<(start + item.length)])
            offset = start + item.length
        }

        return result
    }

    /// UDS 19 02 FF yanıtını DTC listesine çözer (59 02 <mask> [hi, mid, sub, status]...)
    static func parseUDSDTCs(from rawResponse: String, ecu: ECUModule) throws -> [DTCEntry] {
        let bytes = try extractResponseBytes(from: rawResponse)
        guard bytes.count >= 3, bytes[0] == 0x59, bytes[1] == 0x02 else {
            throw ISOTPError.unexpectedResponsePrefix(expected: "5902", got: bytes.prefix(2).map { String(format: "%02X", $0) }.joined())
        }
        let payload = Array(bytes.dropFirst(3))
        var entries: [DTCEntry] = []
        var i = 0
        while i + 3 < payload.count {
            let hi = payload[i]
            let mid = payload[i + 1]
            let sub = payload[i + 2]
            let statusRaw = payload[i + 3]
            // Yalnızca hazırlık (testNotCompleted 0x10 / 0x40) biti olan arızasız kayıtları ele (PyREN 1902AF standardı)
            if (statusRaw & DTCStatusFlags.activeFaultMask) == 0 {
                i += 4
                continue
            }
            let code = DTCDictionary.decodeUDSCode(high: hi, mid: mid)
            let (desc, sev) = DTCDictionary.describe(code: code, subtypeByte: sub, ecu: ecu)
            let flags = DTCStatusFlags(rawValue: statusRaw)
            entries.append(
                DTCEntry(
                    id: "\(ecu.rawValue)_\(code)_\(String(format: "%02X", sub))",
                    code: code,
                    subtypeByte: sub,
                    ecu: ecu,
                    statusFlags: flags,
                    descriptionTR: desc,
                    severity: sev
                )
            )
            i += 4
        }
        return entries
    }

    /// Standart OBD Mode 03 / 07 yanıtını çözer (43 / 47 [hi, mid]...)
    static func parseOBDDTCs(from rawResponse: String, isPending: Bool, ecu: ECUModule = .ecm) throws -> [DTCEntry] {
        let bytes = try extractResponseBytes(from: rawResponse)
        let expectedSID: UInt8 = isPending ? 0x47 : 0x43
        guard let sidIdx = bytes.firstIndex(of: expectedSID) else {
            throw ISOTPError.unexpectedResponsePrefix(expected: String(format: "%02X", expectedSID), got: bytes.prefix(1).map { String(format: "%02X", $0) }.joined())
        }
        var payload = Array(bytes[(sidIdx + 1)...])
        // ISO 15765-4 CAN Mod 03/07 yanıtlarında ilk byte DTC adedidir; tek uzunlukta veya 0x00 CAN dolgulu çift uzunlukta temizle
        if payload.count % 2 == 1 {
            payload.removeFirst()
        } else if payload.count >= 4,
                  let declaredCount = payload.first.map({ Int($0) }),
                  declaredCount > 0,
                  1 + (declaredCount * 2) < payload.count,
                  payload[(1 + declaredCount * 2)...].allSatisfy({ $0 == 0x00 }) {
            payload = Array(payload[1..<(1 + declaredCount * 2)])
        }
        var entries: [DTCEntry] = []
        var i = 0
        while i + 1 < payload.count {
            let hi = payload[i]
            let mid = payload[i + 1]
            if hi == 0 && mid == 0 {
                i += 2
                continue
            }
            let code = DTCDictionary.decodeUDSCode(high: hi, mid: mid)
            let (desc, sev) = DTCDictionary.describe(code: code, ecu: ecu)
            let flags: DTCStatusFlags = isPending ? [.pending] : [.confirmed, .testFailed]
            entries.append(
                DTCEntry(
                    id: "\(ecu.rawValue)_\(code)_obd_\(isPending ? "p" : "c")",
                    code: code,
                    subtypeByte: 0,
                    ecu: ecu,
                    statusFlags: flags,
                    descriptionTR: desc,
                    severity: sev
                )
            )
            i += 2
        }
        return entries
    }

    static func hexToBytes(_ hex: String) throws -> [UInt8] {
        let clean = hex.filter { !$0.isWhitespace }
        guard clean.count % 2 == 0 else {
            throw ISOTPError.malformedFrame("Tek sayıda hex karakter: \(clean)")
        }
        var result: [UInt8] = []
        result.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            let pair = String(clean[idx..<next])
            guard let b = UInt8(pair, radix: 16) else {
                throw ISOTPError.malformedFrame("Geçersiz hex: \(pair)")
            }
            result.append(b)
            idx = next
        }
        return result
    }

    private static func validateNotNegative(_ bytes: [UInt8]) throws -> [UInt8] {
        if bytes.count >= 3, bytes[0] == 0x7F {
            throw ISOTPError.negativeResponse(serviceID: bytes[1], nrc: bytes[2])
        }
        return bytes
    }
}
