import Foundation

/// The charger's advertised modes, recorded by the cable the last time it was
/// plugged into one. 51 bytes: magic, 7 SPR and 4 EPR objects, counts, checksum.
public struct SourceCaps: Equatable, Sendable {
    public static let recordSize = 51
    public let spr: [PowerMode]
    public let epr: [PowerMode]

    public init?(record b: [UInt8]) {
        guard b.count == Self.recordSize, b.le32(0) == 0x1234_5678, recordChecksum(b[0..<50]) == b[50],
              b[48] <= 7, b[49] <= 4 else { return nil }
        spr = (0..<Int(b[48])).map { PowerMode(pdo: b.le32(4 + 4 * $0)) }
        epr = (0..<Int(b[49])).map { PowerMode(pdo: b.le32(32 + 4 * $0)) }
    }
}

public struct PowerMode: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case fixed(mV: Int, mA: Int)
        case battery(minMV: Int, maxMV: Int, mW: Int)
        case variable(minMV: Int, maxMV: Int, mA: Int)
        case pps(minMV: Int, maxMV: Int, mA: Int)
        /// Zero at 20 V means the charger stops at 15 V.
        case sprAVS(mAto15V: Int, mAto20V: Int)
        case eprAVS(minMV: Int, maxMV: Int, watts: Int)
        case unknown(UInt32)
    }
    public let kind: Kind

    public init(pdo p: UInt32) {
        func bits(_ shift: UInt32, _ width: UInt32) -> Int { Int((p >> shift) & ((1 << width) - 1)) }
        switch (bits(30, 2), bits(28, 2)) {
        case (0, _): kind = .fixed(mV: bits(10, 10) * 50, mA: bits(0, 10) * 10)
        case (1, _): kind = .battery(minMV: bits(10, 10) * 50, maxMV: bits(20, 10) * 50, mW: bits(0, 10) * 250)
        case (2, _): kind = .variable(minMV: bits(10, 10) * 50, maxMV: bits(20, 10) * 50, mA: bits(0, 10) * 10)
        case (3, 0): kind = .pps(minMV: bits(8, 8) * 100, maxMV: bits(17, 8) * 100, mA: bits(0, 7) * 50)
        case (3, 1): kind = .eprAVS(minMV: bits(8, 8) * 100, maxMV: bits(17, 9) * 100, watts: bits(0, 8))
        case (3, 2): kind = .sprAVS(mAto15V: bits(10, 10) * 10, mAto20V: bits(0, 10) * 10)
        default: kind = .unknown(p)
        }
    }

    public var name: String {
        switch kind {
        case .fixed: return "Fixed"
        case .battery: return "Battery"
        case .variable: return "Variable"
        case .pps: return "PPS"
        case .sprAVS: return "SPR AVS"
        case .eprAVS: return "EPR AVS"
        case .unknown: return "Unknown"
        }
    }

    public var detail: String {
        let v = VoltageSetting.volts, a = VoltageSetting.amps
        switch kind {
        case .fixed(let mv, let ma): return "\(v(mv)) at \(a(ma))"
        case .battery(let lo, let hi, let mw): return "\(v(lo)) to \(v(hi)), \(Double(mw) / 1000) W"
        case .variable(let lo, let hi, let ma), .pps(let lo, let hi, let ma): return "\(v(lo)) to \(v(hi)) at \(a(ma))"
        case .sprAVS(let a15, let a20):
            return a20 == 0 ? "9 V to 15 V at \(a(a15))" : "9 V to 15 V at \(a(a15)), 15 V to 20 V at \(a(a20))"
        case .eprAVS(let lo, let hi, let w): return "\(v(lo)) to \(v(hi)), \(w) W"
        case .unknown(let p): return String(format: "0x%08X", p)
        }
    }
}

extension CableSession {
    public func sourceCaps() throws -> SourceCaps? {
        SourceCaps(record: try read(FlashMap.sourceCaps, SourceCaps.recordSize))
    }
}
