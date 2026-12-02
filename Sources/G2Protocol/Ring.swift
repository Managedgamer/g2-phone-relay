// The Even R1 ring's own protocol: just enough for the phone to check every
// message the PC asks it to send. The PC builds the requests and reads the
// replies (g2/ring.py); the phone only passes them on, and refuses anything that
// isn't a read-only request on this short list.
//
// Also allowed (the user's decision 2026-12-01): packetAck for a health push, so
// the ring sends its next batch (full history and sleep). Those records then
// won't reach Even's app if it's switched back on.
//
// NEVER sent, whatever the PC asks: systemTime (a clock change can FORMAT the
// ring's health data), packetAck for anything but a health push, advStart,
// setAlgoKey, nvRecover, powerControl, pairDelete, removeRingNotify, touchSwitch,
// settings writes, anything on channel 1 (BAE80010) or the firmware-update service.
//
// Fragment: [index, 0 for a single one] [CRC-32C of the message, little-endian]
// [message]. Message: 64 | module | 64 | serial u16 | status | cmd | sub |
// length u16 | CRC-16, then data. Sources: reports/R1 ring health data over BLE.md.

enum Ring {
    static let service = "BAE80001-4F05-4503-8E65-3AF1F7329D1F"
    static let write = "BAE80012-4F05-4503-8E65-3AF1F7329D1F"
    static let notify = "BAE80013-4F05-4503-8E65-3AF1F7329D1F"
    static let header = 12

    /// CRC-32C, polynomial 0x1EDC6F41, MSB-first (not reflected), start 0.
    static func crc32cMSB<S: Sequence>(_ data: S) -> UInt32 where S.Element == UInt8 {
        var crc: UInt32 = 0
        for byte in data {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 {
                crc = (crc & 0x8000_0000) != 0 ? (crc << 1) ^ 0x1EDC_6F41 : crc << 1
            }
        }
        return crc
    }

    /// True only for the read-only requests we allow (the same list as g2/ring.py).
    static func isAllowed(_ fragment: [UInt8]) -> Bool {
        guard fragment.count >= 5 + header, fragment[0] == 0 else { return false }
        let message = Array(fragment[5...])
        let stated =
            UInt32(fragment[1]) | UInt32(fragment[2]) << 8 | UInt32(fragment[3]) << 16
            | UInt32(fragment[4]) << 24
        guard crc32cMSB(message) == stated else { return false }
        guard message[0] == 0x64, message[2] == 0x64 else { return false }
        guard Int(message[8]) | Int(message[9]) << 8 == message.count else { return false }
        let module = message[1]
        let status = message[5]
        let cmd = message[6]
        let sub = message[7]
        let data = Array(message[header...])
        if status == 1 {  // "set": only packetAck for a health push
            return isHealthAck(module: module, cmd: cmd, sub: sub, data: data)
        }
        guard status == 0 else { return false }  // otherwise a plain request
        switch module {
        case 1:  // system: pairAuth (data exactly 01), deviceStatus, deviceInfo, wearStatus
            guard cmd == 0 else { return false }
            if sub == 0x08 { return data == [0x01] }
            return [0x01, 0x02, 0x03].contains(sub) && data.isEmpty
        case 2:  // health: the "daily" reads of HR, SpO2, HRV, activity and sleep
            return sub == 0x01 && [1, 2, 4, 5, 6].contains(cmd) && data.isEmpty
        default:
            return false
        }
    }

    /// packetAck (system 00/7E) for a health push: [02][cmd][01][00][serial u16][00 00 00 00].
    static func isHealthAck(module: UInt8, cmd: UInt8, sub: UInt8, data: [UInt8]) -> Bool {
        guard module == 1, cmd == 0, sub == 0x7E, data.count == 10 else { return false }
        guard data[0] == 2, [1, 2, 4, 5, 6].contains(data[1]) else { return false }
        guard data[2] == 1, data[3] == 0 else { return false }
        return data[6..<10].allSatisfy { $0 == 0 }
    }
}
