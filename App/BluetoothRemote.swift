import Combine
import CoreBluetooth
import Foundation

/// Sony's Bluetooth remote protocol. Commands only: Bluetooth cannot carry the picture.
final class BluetoothRemote: NSObject, ObservableObject {
    enum Status: Equatable { case off, searching, connecting, ready, failed(String) }

    @Published private(set) var status: Status = .off
    @Published private(set) var isRecording = false

    private static let service = CBUUID(string: "8000FF00-FF00-FFFF-FFFF-FFFFFFFFFFFF")
    private static let command = CBUUID(string: "FF01")
    private static let notify = CBUUID(string: "FF02")
    private static let savedKey = "bluetoothCamera"

    private var central: CBCentralManager?
    private var camera: CBPeripheral?
    private var commandChar: CBCharacteristic?
    private var pairingAttempts = 0
    private var focused = false

    func start() {
        guard central == nil else { return }
        status = .searching
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func stop() {
        if let camera { central?.cancelPeripheralConnection(camera) }
        central?.stopScan()
        central = nil
        camera = nil
        commandChar = nil
        isRecording = false
        status = .off
    }

    func toggleRecording() {
        Task { @MainActor in
            send(0x0F)
            try? await Task.sleep(nanoseconds: 120_000_000)
            send(0x0E)
        }
    }

    func takePhoto() {
        Task { @MainActor in
            focused = false
            send(0x07) // half press
            for _ in 0..<20 where !focused { try? await Task.sleep(nanoseconds: 50_000_000) }
            send(0x09) // full press
            try? await Task.sleep(nanoseconds: 200_000_000)
            send(0x08)
            send(0x06)
        }
    }

    private func send(_ code: UInt8) {
        guard let camera, let commandChar else { return }
        camera.writeValue(Data([0x01, code]), for: commandChar, type: .withResponse)
    }

    private func connect(_ peripheral: CBPeripheral) {
        central?.stopScan()
        camera = peripheral
        peripheral.delegate = self
        pairingAttempts = 0
        status = .connecting
        central?.connect(peripheral)
    }
}

extension BluetoothRemote: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if let text = UserDefaults.standard.string(forKey: Self.savedKey), let id = UUID(uuidString: text),
               let known = central.retrievePeripherals(withIdentifiers: [id]).first {
                connect(known)
            } else {
                status = .searching
                central.scanForPeripherals(withServices: nil)
            }
        case .unauthorized: status = .failed("Дозволи Bluetooth во Settings")
        case .poweredOff: status = .failed("Bluetooth е исклучен")
        case .unsupported: status = .failed("Bluetooth не е поддржан")
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        // Sony company ID 0x012D (little-endian) followed by 03 00 = camera
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              data.count >= 4, [UInt8](data.prefix(4)) == [0x2D, 0x01, 0x03, 0x00] else { return }
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        // A saved pairing may have been deleted: forget it and search again.
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
        camera = nil
        status = .searching
        central.scanForPeripherals(withServices: nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.central != nil else { return }
        commandChar = nil
        isRecording = false
        status = .connecting
        central.connect(peripheral) // waits until the camera is back in range
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            status = .failed("Вклучи Bluetooth Rmt Ctrl на камерата")
            return
        }
        peripheral.discoverCharacteristics([Self.command, Self.notify], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        commandChar = service.characteristics?.first { $0.uuid == Self.command }
        // Subscribing makes iOS show the pairing question the first time.
        if let notify = service.characteristics?.first(where: { $0.uuid == Self.notify }) {
            peripheral.setNotifyValue(true, for: notify)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if error == nil, characteristic.isNotifying {
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.savedKey)
            status = .ready
        } else if pairingAttempts < 3 {
            pairingAttempts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard peripheral.state == .connected else { return }
                peripheral.setNotifyValue(true, for: characteristic)
            }
        } else {
            status = .failed("Спарувањето не успеа")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = [UInt8](characteristic.value ?? Data())
        guard value.count >= 3, value[0] == 0x02 else { return }
        switch value[1] {
        case 0x3F: focused = value[2] == 0x20
        case 0xD5: isRecording = value[2] == 0x20
        case 0xC3 where value[2] == 0: status = .failed("Вклучи Bluetooth Rmt Ctrl на камерата")
        default: break
        }
    }
}
