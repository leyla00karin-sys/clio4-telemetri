import CoreBluetooth
import Foundation

/// Vgate iCar Pro 2S (IOS-Vlink) ve uyumlu BLE ELM327 adaptörleri için CoreBluetooth taşıyıcısı
final class BLEELM327Transport: NSObject, ObservableObject, OBDTransport {
    @Published private(set) var discoveredDevices: [DiscoveredBLEDevice] = []
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var bluetoothStateText: String = "Hazırlanıyor..."
    @Published private(set) var isConnectedState: Bool = false
    @Published private(set) var connectedDeviceName: String?

    var transportName: String {
        connectedDeviceName ?? "Vgate BLE"
    }

    var isConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connectedPeripheral != nil && writeCharacteristic != nil
    }

    // Bilinen Vgate / ELM327 BLE GATT UUID'leri
    private static let knownServiceUUIDs: [CBUUID] = [
        CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"), // Vgate / iCar Pro BLE
        CBUUID(string: "18F0"),                                  // Vgate 2AF0/2AF1 profili
        CBUUID(string: "FFF0"),                                  // Genel ELM327 BLE
        CBUUID(string: "FFE0")                                   // HM-10 / ELM klonları
    ]

    private static let preferredNotifyUUIDs: Set<CBUUID> = [
        CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
        CBUUID(string: "2AF0"),
        CBUUID(string: "FFF1"),
        CBUUID(string: "FFE1")
    ]

    private static let preferredWriteUUIDs: Set<CBUUID> = [
        CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
        CBUUID(string: "2AF1"),
        CBUUID(string: "FFF2"),
        CBUUID(string: "FFE1")
    ]

    private let bleQueue = DispatchQueue(label: "com.tolga.clio4telemetry.ble", qos: .userInitiated)
    private let stateLock = NSLock()

    private var centralManager: CBCentralManager!
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var rssiByID: [UUID: Int] = [:]

    private var connectedPeripheral: CBPeripheral?
    private var notifyCharacteristic: CBCharacteristic?
    private var writeCharacteristic: CBCharacteristic?

    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var commandContinuation: CheckedContinuation<String, Error>?
    private var commandTimeoutWorkItem: DispatchWorkItem?
    private var responseBuffer: String = ""

    private var onDisconnectHandler: (() -> Void)?

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: bleQueue)
    }

    func setDisconnectHandler(_ handler: @escaping () -> Void) {
        stateLock.lock()
        onDisconnectHandler = handler
        stateLock.unlock()
    }

    func startScan() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard self.centralManager.state == .poweredOn else {
                self.updateStateText(self.describeState(self.centralManager.state))
                return
            }
            self.peripheralsByID.removeAll()
            self.rssiByID.removeAll()
            DispatchQueue.main.async {
                self.discoveredDevices = []
                self.isScanning = true
            }
            // Servis filtresi olmadan tara çünkü bazı Vgate revizyonları servis UUID'sini reklam paketinde gizler
            self.centralManager.scanForPeripherals(withServices: nil, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: false
            ])
        }
    }

    func stopScan() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            if self.centralManager.isScanning {
                self.centralManager.stopScan()
            }
            DispatchQueue.main.async {
                self.isScanning = false
            }
        }
    }

    func connect(to deviceID: UUID, timeout: TimeInterval = 12.0) async throws {
        stopScan()

        return try await withCheckedThrowingContinuation { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: TransportError.connectionFailed("Servis kapandı"))
                    return
                }
                guard self.centralManager.state == .poweredOn else {
                    continuation.resume(throwing: TransportError.bluetoothUnavailable(self.describeState(self.centralManager.state)))
                    return
                }
                guard let peripheral = self.peripheralsByID[deviceID] else {
                    continuation.resume(throwing: TransportError.connectionFailed("Cihaz listede bulunamadı, yeniden tarayın"))
                    return
                }

                self.failPendingConnect(TransportError.connectionFailed("Yeni bağlantı başlatıldı"))
                self.connectContinuation = continuation
                self.connectedPeripheral = peripheral
                self.notifyCharacteristic = nil
                self.writeCharacteristic = nil
                peripheral.delegate = self

                self.centralManager.connect(peripheral, options: nil)

                let timeoutItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.connectContinuation != nil {
                        self.centralManager.cancelPeripheralConnection(peripheral)
                        self.failPendingConnect(TransportError.timeout("BLE bağlantı zaman aşımı"))
                    }
                }
                self.bleQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
            }
        }
    }

    func disconnect() async {
        await withCheckedContinuation { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.failPendingCommand(TransportError.notConnected)
                self.failPendingConnect(TransportError.notConnected)
                if let p = self.connectedPeripheral {
                    self.centralManager.cancelPeripheralConnection(p)
                }
                self.cleanupConnectionState()
                continuation.resume()
            }
        }
    }

    func sendCommand(_ command: String, timeout: TimeInterval = 3.0) async throws -> String {
        let payloadString = command.trimmingCharacters(in: .whitespacesAndNewlines) + "\r"
        guard let payloadData = payloadString.data(using: .ascii) else {
            throw TransportError.connectionFailed("ASCII kodlama hatası")
        }

        return try await withCheckedThrowingContinuation { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: TransportError.notConnected)
                    return
                }
                guard let peripheral = self.connectedPeripheral,
                      let txChar = self.writeCharacteristic,
                      peripheral.state == .connected else {
                    continuation.resume(throwing: TransportError.notConnected)
                    return
                }

                self.failPendingCommand(TransportError.timeout("Önceki komut iptal edildi"))
                self.responseBuffer = ""
                self.commandContinuation = continuation

                let timeoutItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.failPendingCommand(TransportError.timeout(command))
                }
                self.commandTimeoutWorkItem = timeoutItem
                self.bleQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

                let writeType: CBCharacteristicWriteType = txChar.properties.contains(.writeWithoutResponse)
                    ? .withoutResponse
                    : .withResponse

                let maxLen = max(20, peripheral.maximumWriteValueLength(for: writeType))
                var offset = 0
                while offset < payloadData.count {
                    let end = min(offset + maxLen, payloadData.count)
                    let chunk = payloadData.subdata(in: offset..<end)
                    peripheral.writeValue(chunk, for: txChar, type: writeType)
                    offset = end
                }
            }
        }
    }

    // MARK: - Helpers (bleQueue üzerinde çalışır)

    private func cleanupConnectionState() {
        stateLock.lock()
        connectedPeripheral = nil
        notifyCharacteristic = nil
        writeCharacteristic = nil
        stateLock.unlock()
        responseBuffer = ""
        DispatchQueue.main.async {
            self.isConnectedState = false
            self.connectedDeviceName = nil
        }
    }

    private func failPendingConnect(_ error: Error) {
        guard let cont = connectContinuation else { return }
        connectContinuation = nil
        cont.resume(throwing: error)
    }

    private func succeedPendingConnect() {
        guard let cont = connectContinuation else { return }
        connectContinuation = nil
        cont.resume()
    }

    private func failPendingCommand(_ error: Error) {
        commandTimeoutWorkItem?.cancel()
        commandTimeoutWorkItem = nil
        guard let cont = commandContinuation else { return }
        commandContinuation = nil
        responseBuffer = ""
        cont.resume(throwing: error)
    }

    private func completePendingCommand(with raw: String) {
        commandTimeoutWorkItem?.cancel()
        commandTimeoutWorkItem = nil
        guard let cont = commandContinuation else { return }
        commandContinuation = nil
        responseBuffer = ""
        cont.resume(returning: raw)
    }

    private func publishDevices() {
        let items: [DiscoveredBLEDevice] = peripheralsByID.map { id, peripheral in
            let name = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Bilinmeyen BLE Cihazı"
            let upper = name.uppercased()
            let likely = upper.contains("VGATE") || upper.contains("VLINK") || upper.contains("V-LINK")
                || upper.contains("ICAR") || upper.contains("OBD") || upper.contains("ELM")
            let rssi = rssiByID[id] ?? -99
            return DiscoveredBLEDevice(id: id, name: name, rssi: rssi, isLikelyOBD: likely)
        }.sorted { lhs, rhs in
            if lhs.isLikelyOBD != rhs.isLikelyOBD {
                return lhs.isLikelyOBD
            }
            return lhs.rssi > rhs.rssi
        }

        DispatchQueue.main.async {
            self.discoveredDevices = items
        }
    }

    private func updateStateText(_ text: String) {
        DispatchQueue.main.async {
            self.bluetoothStateText = text
        }
    }

    private func describeState(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "Bluetooth Açık"
        case .poweredOff: return "Bluetooth Kapalı — Ayarlardan açın"
        case .unauthorized: return "Bluetooth İzni Yok — Ayarlardan izin verin"
        case .unsupported: return "Cihaz BLE desteklemiyor"
        case .resetting: return "Bluetooth sıfırlanıyor..."
        case .unknown: return "Bluetooth durumu kontrol ediliyor..."
        @unknown default: return "Bilinmeyen Bluetooth durumu"
        }
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension BLEELM327Transport: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        updateStateText(describeState(central.state))
        if central.state != .poweredOn {
            DispatchQueue.main.async {
                self.isScanning = false
            }
            failPendingConnect(TransportError.bluetoothUnavailable(describeState(central.state)))
            failPendingCommand(TransportError.notConnected)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let displayName = peripheral.name ?? advName
        guard let validName = displayName, !validName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        peripheralsByID[peripheral.identifier] = peripheral
        rssiByID[peripheral.identifier] = RSSI.intValue
        publishDevices()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        cleanupConnectionState()
        failPendingConnect(TransportError.connectionFailed(error?.localizedDescription ?? "Bağlanılamadı"))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let handler = onDisconnectHandler
        cleanupConnectionState()
        failPendingConnect(TransportError.notConnected)
        failPendingCommand(TransportError.notConnected)
        if let handler {
            DispatchQueue.main.async {
                handler()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            failPendingConnect(TransportError.connectionFailed(error.localizedDescription))
            return
        }
        guard let services = peripheral.services, !services.isEmpty else {
            failPendingConnect(TransportError.connectionFailed("GATT servisi bulunamadı"))
            return
        }
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }

        // Öncelikli UUID eşleştirmesi + dinamik notify/write fallback
        for c in chars {
            let props = c.properties
            let canNotify = props.contains(.notify) || props.contains(.indicate)
            let canWrite = props.contains(.write) || props.contains(.writeWithoutResponse)

            if canNotify {
                if notifyCharacteristic == nil || Self.preferredNotifyUUIDs.contains(c.uuid) {
                    notifyCharacteristic = c
                }
            }
            if canWrite {
                if writeCharacteristic == nil || Self.preferredWriteUUIDs.contains(c.uuid) {
                    writeCharacteristic = c
                }
            }
        }

        if let rx = notifyCharacteristic, writeCharacteristic != nil {
            if !rx.isNotifying {
                peripheral.setNotifyValue(true, for: rx)
            } else {
                finalizeBLEConnected(peripheral: peripheral)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            failPendingConnect(TransportError.connectionFailed("Bildirim aboneliği hatası: \(error.localizedDescription)"))
            return
        }
        if characteristic == notifyCharacteristic && characteristic.isNotifying && writeCharacteristic != nil {
            finalizeBLEConnected(peripheral: peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        let chunk = String(decoding: data, as: UTF8.self)
        responseBuffer.append(chunk)

        if responseBuffer.contains(">") {
            let finished = responseBuffer
            completePendingCommand(with: finished)
        }
    }

    private func finalizeBLEConnected(peripheral: CBPeripheral) {
        let name = peripheral.name ?? "Vgate iCar Pro 2S"
        DispatchQueue.main.async {
            self.isConnectedState = true
            self.connectedDeviceName = name
        }
        succeedPendingConnect()
    }
}
