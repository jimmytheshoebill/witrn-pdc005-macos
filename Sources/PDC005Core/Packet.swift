import Foundation

/// The only commands this program can send. Command 6 turns on the chip's read
/// protection and is left out on purpose.
enum Command: UInt8 {
    case connect = 3
    case lock = 4
    case unlock = 5
    case erase = 8
    case write = 9
    case readBlock = 11
    case reboot = 23
}

enum Reply {
    static let refused: UInt8 = 1
    static let ok: UInt8 = 2
    /// Live measurements that other WITRN devices push without being asked.
    static let telemetry: UInt8 = 26
}

struct Packet: Equatable {
    static let size = 64
    static let maxPayload = 52

    var command: UInt8
    var length: UInt8
    var payload: [UInt8]   // always 52 bytes

    static func request(_ command: Command, _ data: [UInt8] = [], clock: UInt32 = Packet.now()) -> [UInt8] {
        precondition(data.count <= maxPayload)
        var b = [UInt8](repeating: 0, count: size)
        b[0] = 0xFF
        b[1] = 0x55
        b[2] = UInt8(truncatingIfNeeded: clock / 1000)
        b[3] = UInt8(truncatingIfNeeded: clock % 1000)
        b[4] = UInt8(truncatingIfNeeded: clock / 30) | 0x80   // always ask for a reply
        b[5] = UInt8(truncatingIfNeeded: clock / 100)
        b[6] = UInt8(truncatingIfNeeded: clock % 100)
        b[7] = UInt8(truncatingIfNeeded: clock / 80)
        b[8] = command.rawValue
        b[9] = UInt8(data.count)
        for (i, v) in data.enumerated() { b[10 + i] = v }
        seal(&b)
        return b
    }

    static func seal(_ b: inout [UInt8]) {
        b[62] = sum(b[8..<62])
        b[63] = sum(b[0..<62])
    }

    init(parsing b: [UInt8]) throws {
        guard b.count == Packet.size else { throw CableError.badPacket("\(b.count) bytes") }
        guard b[0] == 0xFF, b[1] == 0x55 else { throw CableError.badPacket("wrong header") }
        guard b[62] == Packet.sum(b[8..<62]), b[63] == Packet.sum(b[0..<62]) else {
            throw CableError.badPacket("checksum mismatch")
        }
        command = b[8]
        length = b[9]
        payload = Array(b[10..<62])
    }

    static func sum(_ s: ArraySlice<UInt8>) -> UInt8 { s.reduce(0, &+) }

    static func now() -> UInt32 {
        UInt32(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}

extension UInt32 {
    var leBytes: [UInt8] { [UInt8(truncatingIfNeeded: self), UInt8(truncatingIfNeeded: self >> 8),
                            UInt8(truncatingIfNeeded: self >> 16), UInt8(truncatingIfNeeded: self >> 24)] }
}

extension Array where Element == UInt8 {
    func le32(_ i: Int) -> UInt32 {
        UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
    func le16(_ i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
}

/// Checksum used by every record the cable stores: byte sum plus 165.
func recordChecksum(_ bytes: ArraySlice<UInt8>) -> UInt8 { bytes.reduce(165, &+) }
