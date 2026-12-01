// The G2's packet framing: an 8-byte header, a payload and a CRC-16.
// A port of g2/framing.py (checked against Even's official test vectors there).
//
//   byte 0  0xAA   magic
//   byte 1  0x21   to the glasses (0x12 = from the glasses)
//   byte 2  sync   SAME on every fragment of one message
//   byte 3  length bytes after the header in this fragment (incl. CRC)
//   byte 4  total fragments
//   byte 5  this fragment's number, from 1
//   byte 6  service (0x80 device, 0xE0 EvenHub pages, ...)
//   byte 7  flag (0x20 app command, 0x00 plain)
//   payload chunk; the last fragment ends with the CRC-16 of the whole payload,
//   little-endian.

import Foundation

enum Arm: String, CaseIterable {
    case left = "L"
    case right = "R"
}

struct Frame {
    let arm: Arm
    let sync: UInt8
    let service: UInt8
    let flag: UInt8
    let payload: [UInt8]
    let crcOK: Bool
}

enum Framing {
    static let magic: UInt8 = 0xAA
    static let toGlasses: UInt8 = 0x21
    static let headerLength = 8
    static let crcLength = 2
    static let defaultChunk = 230  // 8 header + 230 + 2 CRC = 240 of the 244 an MTU of 247 allows

    /// CRC-16/CCITT-FALSE: polynomial 0x1021, start 0xFFFF, no reflection, no final XOR.
    static func crc16(_ data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }

    /// Split one message into ready-to-write fragments.
    static func packets(
        sync: UInt8, service: UInt8, payload: [UInt8], flag: UInt8, chunk: Int = defaultChunk
    ) -> [[UInt8]] {
        var pieces: [[UInt8]] = stride(from: 0, to: payload.count, by: chunk).map {
            Array(payload[$0..<Swift.min($0 + chunk, payload.count)])
        }
        if pieces.isEmpty { pieces = [[]] }
        let total = pieces.count
        let crc = crc16(payload)
        return pieces.enumerated().map { index, piece in
            let number = index + 1
            var body = piece
            if number == total { body += [UInt8(crc & 0xFF), UInt8(crc >> 8)] }
            let header: [UInt8] = [
                magic, toGlasses, sync, UInt8(body.count), UInt8(total), UInt8(number), service, flag,
            ]
            return header + body
        }
    }
}

/// Collects fragments from one arm and returns whole messages.
final class Reassembler {
    let arm: Arm
    private var partial: [Int: [UInt8]] = [:]  // key: service << 8 | sync

    init(arm: Arm) {
        self.arm = arm
    }

    func reset() {
        partial.removeAll()
    }

    func feed(_ packet: [UInt8]) -> Frame? {
        guard packet.count >= Framing.headerLength, packet[0] == Framing.magic else { return nil }
        let length = Int(packet[3])
        let total = packet[4]
        let number = packet[5]
        let sync = packet[2]
        let service = packet[6]
        let flag = packet[7]
        let end = Swift.min(Framing.headerLength + length, packet.count)
        let body = Array(packet[Framing.headerLength..<end])
        let key = Int(service) << 8 | Int(sync)

        if number == 1 { partial[key] = [] }
        guard var buffer = partial[key] else { return nil }  // missed the first fragment

        if number == total {
            guard body.count >= Framing.crcLength else {
                partial[key] = nil
                return nil
            }
            buffer += body.dropLast(Framing.crcLength)
            let received = UInt16(body[body.count - 2]) | UInt16(body[body.count - 1]) << 8
            partial[key] = nil
            return Frame(
                arm: arm, sync: sync, service: service, flag: flag, payload: buffer,
                crcOK: Framing.crc16(buffer) == received)
        }
        buffer += body
        partial[key] = buffer
        return nil
    }
}
