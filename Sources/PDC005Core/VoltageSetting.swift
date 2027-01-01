import Foundation

/// The voltage the cable asks a charger for. Stored as a 12-byte record at 0x0800EC00:
/// mode, e-marker on, EPR on, mV (LE16), mA (LE16), 4 reserved bytes, checksum.
public struct VoltageSetting: Equatable, Sendable {
    public enum Mode: UInt8, CaseIterable, Sendable {
        /// Any voltage; the cable picks the most powerful fixed, PPS or AVS mode that fits.
        case custom = 0
        case customWithCurrent = 1
        /// Only the charger's fixed-voltage modes.
        case fixed = 2
        case fixedWithCurrent = 3

        public var isFixed: Bool { self == .fixed || self == .fixedWithCurrent }
        public var hasCurrent: Bool { self == .customWithCurrent || self == .fixedWithCurrent }
    }

    public static let recordSize = 12
    public static let fixedChoices = [5000, 9000, 12000, 15000, 20000, 28000]
    public static let millivoltRange = 3300...28000
    public static let millivoltStep = 20
    /// WITRN's product page rates the 170 W version at 7 A, 9 A peak; the 140 W version is lower.
    public static let milliampRange = 100...9000
    /// What the cable gives without a valid setting, without a matching charger mode, and when first plugged in.
    public static let fallback = 5000

    public let mode: Mode
    public let millivolts: Int
    /// 0 unless the mode includes a current.
    public let milliamps: Int
    public let epr: Bool
    public let emark: Bool

    /// Above 20 V only exists in EPR.
    public static func needsEPR(millivolts: Int) -> Bool { millivolts > 20000 }
    /// Chargers only offer EPR, or more than 3 A, to a cable with an e-marker.
    public static func needsEmark(milliamps: Int, epr: Bool) -> Bool { epr || milliamps > 3000 }

    public init(mode: Mode, millivolts: Int, milliamps: Int = 0, epr: Bool, emark: Bool) throws {
        guard Self.millivoltRange.contains(millivolts) else {
            throw CableError.invalidVoltage("Voltage must be between 3.3 V and 28 V.")
        }
        guard millivolts % Self.millivoltStep == 0 else {
            throw CableError.invalidVoltage("Voltage must be a multiple of 20 mV.")
        }
        if mode.isFixed, !Self.fixedChoices.contains(millivolts) {
            throw CableError.invalidVoltage("Fixed mode supports 5, 9, 12, 15, 20 and 28 V.")
        }
        if mode.hasCurrent {
            guard Self.milliampRange.contains(milliamps) else {
                throw CableError.invalidVoltage("Current must be between 0.1 A and 9 A.")
            }
        } else if milliamps != 0 {
            throw CableError.invalidVoltage("This mode doesn't take a current.")
        }
        if Self.needsEPR(millivolts: millivolts), !epr {
            throw CableError.invalidVoltage("Voltages above 20 V need EPR turned on.")
        }
        if Self.needsEmark(milliamps: milliamps, epr: epr), !emark {
            throw CableError.invalidVoltage("EPR and currents above 3 A need the virtual e-marker turned on.")
        }
        self.mode = mode
        self.millivolts = millivolts
        self.milliamps = milliamps
        self.epr = epr
        self.emark = emark
    }

    /// What to tell the person before writing this, or nil for plain 5 V.
    public var warning: String? {
        let v = Self.volts(millivolts)
        if millivolts > Self.fallback {
            return "Anything plugged into this cable can get \(v). A device that isn't made for it can be damaged."
        }
        if millivolts < Self.fallback {
            return "The cable gives 5 V when first plugged in, and stays at 5 V if the charger can't supply \(v). A device that can't take 5 V can be damaged."
        }
        return nil
    }
    public var needsConfirmation: Bool { warning != nil }

    public var record: [UInt8] {
        let mv = UInt16(millivolts), ma = UInt16(milliamps)
        var b: [UInt8] = [mode.rawValue, emark ? 1 : 0, epr ? 1 : 0,
                          UInt8(mv & 0xFF), UInt8(mv >> 8), UInt8(ma & 0xFF), UInt8(ma >> 8), 0, 0, 0, 0]
        b.append(recordChecksum(b[...]))
        return b
    }

    public var summary: String {
        var s = Self.volts(millivolts)
        if mode.hasCurrent { s += " at " + Self.amps(milliamps) }
        s += mode.isFixed ? ", fixed modes only" : ", best matching mode"
        s += ", EPR \(epr ? "on" : "off"), e-marker \(emark ? "on" : "off")"
        return s
    }

    public static func volts(_ mv: Int) -> String { trimmed(mv) + " V" }
    public static func amps(_ ma: Int) -> String { trimmed(ma) + " A" }
    private static func trimmed(_ milli: Int) -> String {
        var s = String(format: "%d.%03d", milli / 1000, milli % 1000)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}

/// What is stored on the cable, which can be something this program would never write.
public struct StoredVoltage: Equatable, Sendable {
    public let modeByte: UInt8
    public let millivolts: Int
    public let milliamps: Int
    public let epr: Bool
    public let emark: Bool

    /// Nil when the cable itself would reject the record and fall back to 5 V.
    public init?(record b: [UInt8]) {
        guard b.count == VoltageSetting.recordSize, recordChecksum(b[0..<11]) == b[11],
              b[0] <= 3, b.le16(3) <= 28000 else { return nil }
        modeByte = b[0]
        emark = b[1] != 0
        epr = b[2] != 0
        millivolts = Int(b.le16(3))
        milliamps = Int(b.le16(5))
    }

    public var mode: VoltageSetting.Mode { VoltageSetting.Mode(rawValue: modeByte)! }

    public var summary: String {
        var s = VoltageSetting.volts(millivolts)
        if mode.hasCurrent { s += " at " + VoltageSetting.amps(milliamps) }
        s += mode.isFixed ? ", fixed modes only" : ", best matching mode"
        return s + ", EPR \(epr ? "on" : "off"), e-marker \(emark ? "on" : "off")"
    }
}

extension CableSession {
    public func storedVoltage() throws -> StoredVoltage? {
        StoredVoltage(record: try read(FlashMap.voltage, VoltageSetting.recordSize))
    }

    /// Writes the setting, reads it back and returns what the cable now holds.
    @discardableResult
    public func setVoltage(_ setting: VoltageSetting) throws -> StoredVoltage {
        let record = setting.record
        try changeVoltagePage { w in
            try w.clearVoltageRecord()
            try w.writeVoltageRecord(record)
        }
        do {
            guard let stored = try storedVoltage(),
                  stored.mode == setting.mode, stored.millivolts == setting.millivolts,
                  stored.milliamps == setting.milliamps, stored.epr == setting.epr, stored.emark == setting.emark
            else { throw CableError.verifyFailed(FlashMap.voltage) }
            return stored
        } catch { throw CableError.voltageUnknown(error.localizedDescription) }
    }

    /// Once the page may have been touched, any failure, even while locking flash
    /// afterwards, means the setting can't be trusted.
    func changeVoltagePage(_ work: (FlashWriter) throws -> Void) throws {
        var writer: FlashWriter?
        do {
            try withWriter(.voltage) { w in
                writer = w
                do { try work(w) } catch {
                    // Blank means 5 V. Does nothing on a lost connection.
                    if w.mayHaveChanged { try? w.erasePage(FlashMap.voltage) }
                    throw error
                }
            }
        } catch {
            throw writer?.mayHaveChanged == true ? CableError.voltageUnknown(error.localizedDescription) : error
        }
    }
}

/// The cable accepts a record only if its checksum fits, its mode is at most 3 and
/// its voltage at most 28 V. These steps keep a record that lost power halfway
/// through a write from passing that check with a different voltage.
extension FlashWriter {
    /// Retires an old record before erasing it: first the checksum, then the rest.
    /// Anything with a mode above 3 is left alone: an erase only sets bits, so it
    /// can't turn into a valid record on the way.
    func clearVoltageRecord() throws {
        let page = FlashMap.voltage
        if try read(page, 1)[0] <= 3 {
            try write(page + 11, [0])
            try verify(page + 11, [0])
            try write(page, [UInt8](repeating: 0, count: 11))
            try verify(page, [UInt8](repeating: 0, count: 12))
        }
        try erasePage(page)
    }

    /// Writes the mode byte last. Until then it reads 255, which the cable rejects,
    /// and a half-written mode can't match the checksum that is already in place.
    func writeVoltageRecord(_ record: [UInt8]) throws {
        let page = FlashMap.voltage
        try write(page + 1, Array(record[1...]))
        try verify(page, [0xFF] + record[1...])
        try write(page, [record[0]])
        try verify(page, record)
    }
}
