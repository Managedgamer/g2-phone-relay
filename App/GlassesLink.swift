// The Bluetooth side: find both G2 arms, keep them connected, write fragments
// with flow control, and hand complete messages to the session.
//
// Everything runs on the main queue (CoreBluetooth delivers its callbacks there).
// Reconnecting uses a pending connect, which never times out, so the arms come
// back by themselves even with the phone locked.

import CoreBluetooth
import Foundation

final class GlassesLink: NSObject, ObservableObject {
    static let writeUUID = CBUUID(string: "00002760-08C2-11E1-9073-0E8AC72E5401")
    static let notifyUUID = CBUUID(string: "00002760-08C2-11E1-9073-0E8AC72E5402")
    static let renderUUID = CBUUID(string: "00002760-08C2-11E1-9073-0E8AC72E6402")

    @Published private(set) var armState: [Arm: String] = [.left: "looking", .right: "looking"]

    var onFrame: ((Frame) -> Void)?
    // The mic stream while Even AI listens: raw 205-byte LC3 packets on ...6402.
    var onAudio: ((Arm, [UInt8]) -> Void)?
    var onArmReady: ((Arm) -> Void)?
    var onArmLost: ((Arm) -> Void)?
    var log: (String) -> Void = { print($0) }

    private var central: CBCentralManager!
    private var peripherals: [Arm: CBPeripheral] = [:]
    private var writeChars: [Arm: CBCharacteristic] = [:]
    private var queues: [Arm: [[UInt8]]] = [.left: [], .right: []]
    private var reassemblers: [Arm: Reassembler] = [
        .left: Reassembler(arm: .left), .right: Reassembler(arm: .right),
    ]
    private var sync: UInt8 = 0
    private var searchTimer: Timer?
    private var searchRounds = 0
    private let defaults = UserDefaults.standard

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self, queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "g2-relay-central"])
    }

    func isReady(_ arm: Arm) -> Bool {
        peripherals[arm]?.state == .connected && writeChars[arm] != nil
    }

    /// Frame a message and queue its fragments for one arm (never interleaved).
    func send(_ arm: Arm, service: UInt8, payload: [UInt8], flag: UInt8) {
        guard let peripheral = peripherals[arm], isReady(arm) else { return }
        sync &+= 1
        let limit = peripheral.maximumWriteValueLength(for: .withoutResponse)
        let chunk = Swift.max(20, Swift.min(Framing.defaultChunk, limit - 10))
        let packets = Framing.packets(
            sync: sync, service: service, payload: payload, flag: flag, chunk: chunk)
        queues[arm, default: []] += packets
        pump(arm)
    }

    /// Forget the saved arms and look for them again.
    func forgetAndRescan() {
        for arm in Arm.allCases {
            defaults.removeObject(forKey: "arm.\(arm.rawValue)")
            if let p = peripherals[arm] { central.cancelPeripheralConnection(p) }
        }
        peripherals.removeAll()
        writeChars.removeAll()
        start()
    }

    // MARK: - Finding and connecting

    private func start() {
        guard central.state == .poweredOn else { return }
        // 0. Arms iOS handed back after relaunching us: finish setting them up.
        for (arm, p) in peripherals {
            if p.state == .connected {
                if writeChars[arm] == nil { p.discoverServices(nil) }
            } else {
                central.connect(p, options: nil)
            }
        }
        // 1. Arms we have met before: connect straight away (works without advertising).
        for arm in Arm.allCases where peripherals[arm] == nil {
            if let text = defaults.string(forKey: "arm.\(arm.rawValue)"),
                let id = UUID(uuidString: text),
                let p = central.retrievePeripherals(withIdentifiers: [id]).first
            {
                adopt(p, as: arm)
            }
        }
        // 2 and 3: arms connected to the phone already, then a scan; repeated until both
        // are found (2026-12-01: one scan found only the left arm and never the right).
        searchForMissingArms()
        if peripherals.count < 2 {
            log("Scanning for the glasses...")
            searchTimer?.invalidate()
            searchTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                self?.searchForMissingArms()
            }
        }
    }

    private func searchForMissingArms() {
        guard central.state == .poweredOn else { return }
        guard peripherals.count < 2 else {
            searchTimer?.invalidate()
            searchTimer = nil
            central.stopScan()
            return
        }
        // Arms already connected to this phone (by iOS or another app) don't advertise.
        if let service = defaults.string(forKey: "g2.service") {
            for p in central.retrieveConnectedPeripherals(withServices: [CBUUID(string: service)]) {
                if let arm = Self.arm(for: p.name), peripherals[arm] == nil { adopt(p, as: arm) }
            }
        }
        guard peripherals.count < 2 else { return }
        searchRounds += 1
        if searchRounds % 3 == 0 {
            let missing = Arm.allCases.filter { peripherals[$0] == nil }
            log("Still looking for the \(missing.map { $0 == .left ? "left" : "right" }.joined(separator: " and ")) arm")
        }
        // Restart the scan so devices seen earlier without a name get reported again.
        central.stopScan()
        central.scanForPeripherals(
            withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    static func arm(for name: String?) -> Arm? {
        guard let upper = name?.uppercased(), upper.contains("G2") else { return nil }
        if upper.contains("_L_") { return .left }
        if upper.contains("_R_") { return .right }
        return nil
    }

    private func adopt(_ peripheral: CBPeripheral, as arm: Arm) {
        peripherals[arm] = peripheral
        peripheral.delegate = self
        defaults.set(peripheral.identifier.uuidString, forKey: "arm.\(arm.rawValue)")
        setState(arm, "connecting")
        log("Connecting to \(arm == .left ? "left" : "right") arm (\(peripheral.name ?? "?"))")
        central.connect(peripheral, options: nil)
        if peripherals.count == 2 {
            central.stopScan()
            searchTimer?.invalidate()
            searchTimer = nil
        }
    }

    private func side(of peripheral: CBPeripheral) -> Arm? {
        peripherals.first { $0.value.identifier == peripheral.identifier }?.key
    }

    private func setState(_ arm: Arm, _ text: String) {
        armState[arm] = text
    }

    // MARK: - Writing with flow control

    private func pump(_ arm: Arm) {
        guard let p = peripherals[arm], let ch = writeChars[arm], p.state == .connected else {
            queues[arm] = []
            return
        }
        while let next = queues[arm]?.first, p.canSendWriteWithoutResponse {
            p.writeValue(Data(next), for: ch, type: .withoutResponse)
            queues[arm]?.removeFirst()
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension GlassesLink: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("Bluetooth on")
            start()
        case .unauthorized:
            log("Bluetooth permission is off for this app (Settings > G2 Relay)")
        case .poweredOff:
            log("Bluetooth is off")
        default:
            log("Bluetooth state \(central.state.rawValue)")
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        log("iOS relaunched the app (\(restored.count) arms restored)")
        for p in restored {
            if let arm = Self.arm(for: p.name) {
                peripherals[arm] = p
                p.delegate = self
            }
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        guard let arm = Self.arm(for: name), peripherals[arm] == nil else { return }
        log("Found \(name ?? "?") (signal \(RSSI) dBm)")
        adopt(peripheral, as: arm)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let arm = side(of: peripheral) else { return }
        setState(arm, "discovering")
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        guard let arm = side(of: peripheral) else { return }
        log("\(arm.rawValue) arm failed to connect: \(error?.localizedDescription ?? "?")")
        setState(arm, "retrying")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { central.connect(peripheral) }
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard let arm = side(of: peripheral) else { return }
        log("\(arm.rawValue) arm disconnected: \(error?.localizedDescription ?? "no reason")")
        writeChars[arm] = nil
        queues[arm] = []
        reassemblers[arm]?.reset()
        setState(arm, "reconnecting")
        onArmLost?(arm)
        central.connect(peripheral, options: nil)  // pending: completes whenever it's back
    }
}

// MARK: - CBPeripheralDelegate

extension GlassesLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard let arm = side(of: peripheral) else { return }
        for ch in service.characteristics ?? [] {
            switch ch.uuid {
            case Self.writeUUID:
                writeChars[arm] = ch
                defaults.set(service.uuid.uuidString, forKey: "g2.service")
            case Self.notifyUUID, Self.renderUUID:
                peripheral.setNotifyValue(true, for: ch)
            default:
                break
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let arm = side(of: peripheral), characteristic.uuid == Self.notifyUUID else { return }
        if let error {
            log("\(arm.rawValue) arm: can't subscribe (\(error.localizedDescription))")
            return
        }
        let size = peripheral.maximumWriteValueLength(for: .withoutResponse)
        log("\(arm.rawValue) arm connected (writes up to \(size) bytes)")
        setState(arm, "connected")
        onArmReady?(arm)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let arm = side(of: peripheral), let data = characteristic.value else { return }
        switch characteristic.uuid {
        case Self.notifyUUID:
            if let frame = reassemblers[arm]?.feed([UInt8](data)) {
                onFrame?(frame)
            }
        case Self.renderUUID:
            onAudio?(arm, [UInt8](data))
        default:
            break
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if let arm = side(of: peripheral) { pump(arm) }
    }
}
