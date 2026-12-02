// The Even R1 ring's own Bluetooth link, for its battery and health readings.
//
// The phone only passes messages: the PC builds the requests and reads the
// replies (g2/ring.py). Every request must pass Ring.isAllowed before it goes out.
// The glasses keep their own link to the ring for gestures; this one is the
// ring's separate "phone" slot (the ring has three).
//
// Finding the ring: its advertisement names no service, so iOS can't look for it
// in the background. The first time, a foreground scan looks for a name starting
// "EVEN R1"; after that the saved identifier is used, and a pending connect
// waits for the ring to come in range.

import CoreBluetooth
import Foundation

final class RingLink: NSObject {
    var onState: ((String, String) -> Void)?  // (state, detail)
    var onData: (([UInt8]) -> Void)?  // every notification from the ring, as it comes
    var log: (String) -> Void = { print($0) }

    private(set) var state = "off"
    private var central: CBCentralManager!
    private var ring: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var wanted = false
    private var scanTimer: Timer?
    private let defaults = UserDefaults.standard
    private let serviceUUID = CBUUID(string: Ring.service)
    private let writeUUID = CBUUID(string: Ring.write)
    private let notifyUUID = CBUUID(string: Ring.notify)

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    /// Connect (and keep reconnecting) until stop().
    func start() {
        wanted = true
        if ring?.state == .connected || state == "searching" { return }
        connectIfPossible()
    }

    func stop() {
        wanted = false
        stopScan()
        if let ring { central.cancelPeripheralConnection(ring) }
        writeChar = nil
        report("off", "")
    }

    /// Write one request. Returns nil when sent, or why it wasn't.
    func send(_ bytes: [UInt8]) -> String? {
        guard Ring.isAllowed(bytes) else { return "refused: not an allowed read-only request" }
        guard let ring, ring.state == .connected, let writeChar else {
            return "the ring isn't connected"
        }
        let limit = ring.maximumWriteValueLength(for: .withoutResponse)
        guard bytes.count <= limit else { return "too long for one write (\(bytes.count) > \(limit))" }
        ring.writeValue(Data(bytes), for: writeChar, type: .withoutResponse)
        return nil
    }

    private func report(_ newState: String, _ detail: String) {
        state = newState
        log("Ring: \(newState)\(detail.isEmpty ? "" : " (\(detail))")")
        onState?(newState, detail)
    }

    private func connectIfPossible() {
        guard wanted, central.state == .poweredOn else { return }
        if let saved = defaults.string(forKey: "ringID").flatMap(UUID.init(uuidString:)),
            let known = central.retrievePeripherals(withIdentifiers: [saved]).first
        {
            use(known)
            return
        }
        if let connected = central.retrieveConnectedPeripherals(withServices: [serviceUUID]).first {
            use(connected)
            return
        }
        report("searching", "keep this app open and the ring nearby")
        central.scanForPeripherals(withServices: nil, options: nil)
        scanTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            guard let self, self.state == "searching" else { return }
            self.stopScan()
            self.report("not_found", "no ring named EVEN R1 seen in 30 s")
        }
    }

    private func stopScan() {
        scanTimer?.invalidate()
        scanTimer = nil
        if central.isScanning { central.stopScan() }
    }

    private func use(_ peripheral: CBPeripheral) {
        stopScan()
        ring = peripheral
        peripheral.delegate = self
        defaults.set(peripheral.identifier.uuidString, forKey: "ringID")
        report("connecting", peripheral.name ?? "ring")
        central.connect(peripheral, options: nil)
    }
}

extension RingLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { connectIfPossible() }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let name =
            peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        guard name.uppercased().hasPrefix("EVEN R1") else { return }
        log("Found the ring: \(name) (\(RSSI) dBm)")
        use(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        report("connected", "looking for the health channel")
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        report("failed", error?.localizedDescription ?? "couldn't connect")
        if wanted { central.connect(peripheral, options: nil) }  // waits for the ring
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        writeChar = nil
        report("disconnected", error?.localizedDescription ?? "")
        if wanted { central.connect(peripheral, options: nil) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            report("failed", "no health service \(error?.localizedDescription ?? "")")
            return
        }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == writeUUID { writeChar = characteristic }
            if characteristic.uuid == notifyUUID {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            report("failed", "notifications: \(error.localizedDescription)")
            return
        }
        if characteristic.uuid == notifyUUID, characteristic.isNotifying, writeChar != nil {
            let limit = peripheral.maximumWriteValueLength(for: .withoutResponse)
            report("ready", "writes up to \(limit) bytes")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic.uuid == notifyUUID, let value = characteristic.value else { return }
        onData?([UInt8](value))
    }
}
