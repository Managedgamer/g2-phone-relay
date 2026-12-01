// A tiny protobuf encoder/decoder, just enough for the G2's messages.
// A port of g2/protobuf.py. Like proto3, zero and empty values are left out
// unless `always` is set; nested messages are always written.

import Foundation

func encodeVarint(_ value: UInt64) -> [UInt8] {
    var v = value
    var out: [UInt8] = []
    while v > 0x7F {
        out.append(UInt8(v & 0x7F) | 0x80)
        v >>= 7
    }
    out.append(UInt8(v))
    return out
}

/// Builds one protobuf message, field by field: Proto().varint(1, 4).varint(2, 42).bytes
struct Proto {
    var bytes: [UInt8] = []

    func varint(_ field: Int, _ value: Int, always: Bool = false) -> Proto {
        guard value != 0 || always else { return self }
        var copy = self
        copy.bytes += encodeVarint(UInt64(field << 3))
        copy.bytes += encodeVarint(UInt64(bitPattern: Int64(value)))
        return copy
    }

    func bool(_ field: Int, _ value: Bool, always: Bool = false) -> Proto {
        varint(field, value ? 1 : 0, always: always)
    }

    func raw(_ field: Int, _ data: [UInt8]) -> Proto {
        var copy = self
        copy.bytes += encodeVarint(UInt64(field << 3 | 2))
        copy.bytes += encodeVarint(UInt64(data.count))
        copy.bytes += data
        return copy
    }

    func text(_ field: Int, _ value: String?, always: Bool = false) -> Proto {
        guard let value, !value.isEmpty || always else { return self }
        return raw(field, Array(value.utf8))
    }

    func message(_ field: Int, _ sub: Proto) -> Proto {
        raw(field, sub.bytes)
    }
}

enum ProtoValue: Equatable {
    case int(UInt64)
    case bytes([UInt8])
}

typealias ProtoFields = [Int: [ProtoValue]]

struct ProtoError: Error {
    let reason: String
}

/// Parse one message into [field: [values]]. Nested messages stay as bytes.
func decodeProto(_ data: [UInt8]) throws -> ProtoFields {
    var fields: ProtoFields = [:]
    var pos = 0

    func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard pos < data.count else { throw ProtoError(reason: "truncated varint") }
            let byte = data[pos]
            pos += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { throw ProtoError(reason: "varint too long") }
        }
    }

    func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, pos + count <= data.count else {
            throw ProtoError(reason: "truncated field")
        }
        let slice = Array(data[pos..<pos + count])
        pos += count
        return slice
    }

    while pos < data.count {
        let tag = try readVarint()
        let field = Int(tag >> 3)
        let value: ProtoValue
        switch tag & 0x07 {
        case 0: value = .int(try readVarint())
        case 2: value = .bytes(try take(Int(try readVarint())))
        case 1: value = .bytes(try take(8))  // 64-bit fixed
        case 5: value = .bytes(try take(4))  // 32-bit fixed
        default: throw ProtoError(reason: "unsupported wire type \(tag & 0x07)")
        }
        fields[field, default: []].append(value)
    }
    return fields
}

extension Dictionary where Key == Int, Value == [ProtoValue] {
    /// The first value of a varint field, or nil.
    func int(_ field: Int) -> Int? {
        if case .int(let v)? = self[field]?.first { return Int(truncatingIfNeeded: v) }
        return nil
    }

    /// The first value of a bytes/string/nested field, or nil.
    func data(_ field: Int) -> [UInt8]? {
        if case .bytes(let b)? = self[field]?.first { return b }
        return nil
    }

    func string(_ field: Int) -> String? {
        data(field).map { String(decoding: $0, as: UTF8.self) }
    }
}
