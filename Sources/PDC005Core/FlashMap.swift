import Foundation

/// Addresses in the PDC005's 64 KB flash. Checked against the vendor app, the
/// bootloader's code and a full read of a real cable. See docs/DESIGN.md.
public enum FlashMap {
    public static let whole: Range<UInt32> = 0x0800_0000..<0x0801_0000
    public static let bootloaderCode: Range<UInt32> = 0x0800_0000..<0x0800_2400
    public static let bootloaderAndInfo: Range<UInt32> = 0x0800_0000..<0x0800_2800
    public static let firmware: Range<UInt32> = 0x0800_2800..<0x0800_E800
    public static let sourceCaps: UInt32 = 0x0800_E800
    public static let voltage: UInt32 = 0x0800_EC00
    public static let emark: UInt32 = 0x0800_F000
    public static let bootFlag: Range<UInt32> = 0x0800_F400..<0x0800_F500
    public static let lockMarker: UInt32 = 0x0800_FC00

    public static let bootloaderTag: UInt32 = 0x0800_1414
    public static let serial: UInt32 = 0x0800_24FA
    public static let firmwareVersion: UInt32 = 0x0800_3000
    /// "PDC5". The bootloader doesn't start firmware without it.
    public static let firmwareTag: UInt32 = 0x0800_3010
    public static let firmwareValidWord: UInt32 = 0x0800_3400

    public static let pageSize: UInt32 = 1024
}

/// What a write is for. Each scope owns one address range and nothing else:
/// the bootloader itself would happily erase its own code.
public enum WriteScope: String, Sendable {
    case firmware, voltage, emark

    public var range: Range<UInt32> {
        switch self {
        case .firmware: return FlashMap.firmware
        case .voltage: return FlashMap.voltage..<(FlashMap.voltage + FlashMap.pageSize)
        case .emark: return FlashMap.emark..<(FlashMap.emark + FlashMap.pageSize)
        }
    }

    func check(_ address: UInt32, count: Int) throws {
        let end = UInt64(address) + UInt64(max(count, 0))
        guard count > 0, address >= range.lowerBound, end <= UInt64(range.upperBound) else {
            throw CableError.addressOutsideScope(address: address, count: count, scope: rawValue)
        }
    }
}
