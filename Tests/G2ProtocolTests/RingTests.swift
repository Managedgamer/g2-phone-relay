// The phone's ring allowlist must pass exactly what g2/ring.py builds, and nothing
// dangerous. Expected bytes: pairAuth captured from Even's app; the rest computed
// by g2/ring.py (tests/test_ring.py) on 2026-12-01.

import XCTest

@testable import G2Protocol

final class RingTests: XCTestCase {
    func bytes(_ hex: String) -> [UInt8] {
        let clean = hex.replacingOccurrences(of: " ", with: "")
        return stride(from: 0, to: clean.count, by: 2).map {
            let start = clean.index(clean.startIndex, offsetBy: $0)
            return UInt8(clean[start..<clean.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    func testAllowedReadRequestsPass() {
        let allowed = [
            "00 97 19 53 F9 64 01 64 01 00 00 00 08 0D 00 3F 01 01",  // pairAuth
            "00 FE CE D5 C2 64 01 64 02 00 00 00 01 0C 00 AA B0",  // deviceStatus
            "00 A6 D9 CC 13 64 01 64 02 00 00 00 02 0C 00 FA E9",  // deviceInfo
            "00 6E 2B C4 5C 64 01 64 02 00 00 00 03 0C 00 CA DE",  // wearStatus
            "00 6F 38 CB 2B 64 02 64 02 00 00 01 01 0C 00 6B 0E",  // HR daily
            "00 65 33 3E 34 64 02 64 02 00 00 02 01 0C 00 B7 95",  // SpO2 daily
            "00 C2 64 7A 1F 64 02 64 02 00 00 04 01 0C 00 2E B2",  // HRV daily
            "00 B4 E4 38 5E 64 02 64 02 00 00 05 01 0C 00 9A C4",  // activity
            "00 BE EF CD 41 64 02 64 02 00 00 06 01 0C 00 46 5F",  // sleep daily
        ]
        for hex in allowed {
            XCTAssertTrue(Ring.isAllowed(bytes(hex)), hex)
        }
    }

    func frame(_ message: [UInt8]) -> [UInt8] {
        let crc = Ring.crc32cMSB(message)
        return [0, UInt8(crc & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 24)]
            + message
    }

    func testDangerousRequestsAreRefused() {
        // Valid checksums, but not on the list: systemTime, packetAck, advStart,
        // powerControl, pairDelete, and "measure now" on the health module.
        let refused: [[UInt8]] = [
            [0x64, 1, 0x64, 3, 0, 0, 0, 0x05, 18, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            [0x64, 1, 0x64, 3, 0, 1, 0, 0x7E, 22, 0, 0, 0] + [UInt8](repeating: 0, count: 10),
            [0x64, 1, 0x64, 3, 0, 0, 0, 0x0A, 12, 0, 0, 0],
            [0x64, 1, 0x64, 3, 0, 0, 0, 0x12, 12, 0, 0, 0],
            [0x64, 1, 0x64, 3, 0, 0, 0, 0x13, 12, 0, 0, 0],
            [0x64, 2, 0x64, 3, 0, 0, 1, 0x03, 12, 0, 0, 0],
            [0x64, 1, 0x64, 3, 0, 1, 0, 0x01, 12, 0, 0, 0],  // "set" status on a read
        ]
        for message in refused {
            XCTAssertFalse(Ring.isAllowed(frame(message)), "\(message)")
        }
    }

    func testHealthAcksPassButNoOtherSets() {
        // packetAck for a heart-rate push (serial 7), built by g2/ring.py.
        let ack = "00 22 24 FC 9C 64 01 64 09 00 01 00 7E 16 00 3A D9 02 01 01 00 07 00 00 00 00 00"
        XCTAssertTrue(Ring.isAllowed(bytes(ack)))
        // The same shape for a system push, or with a non-zero tail: refused.
        let systemAck: [UInt8] =
            [0x64, 1, 0x64, 9, 0, 1, 0, 0x7E, 22, 0, 0, 0, 1, 0, 1, 0, 7, 0, 0, 0, 0, 0]
        XCTAssertFalse(Ring.isAllowed(frame(systemAck)))
        let oddTail: [UInt8] =
            [0x64, 1, 0x64, 9, 0, 1, 0, 0x7E, 22, 0, 0, 0, 2, 1, 1, 0, 7, 0, 0, 0, 0, 1]
        XCTAssertFalse(Ring.isAllowed(frame(oddTail)))
    }

    func testDamagedOrOddFramesAreRefused() {
        var damaged = bytes("00 FE CE D5 C2 64 01 64 02 00 00 00 01 0C 00 AA B0")
        damaged[16] ^= 1
        XCTAssertFalse(Ring.isAllowed(damaged))
        XCTAssertFalse(Ring.isAllowed([0, 1, 2, 3]))
        var second = bytes("00 FE CE D5 C2 64 01 64 02 00 00 00 01 0C 00 AA B0")
        second[0] = 1  // a multi-part message: never needed for our requests
        XCTAssertFalse(Ring.isAllowed(second))
    }
}
