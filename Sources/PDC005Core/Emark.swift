import Foundation

/// The virtual e-marker record (66 bytes), identical to WITRN's .wtemark files.
/// Bytes this program doesn't understand are kept as they were.
public struct Emark: Equatable, Sendable {
    public static let recordSize = 66
    public static let maxNameLength = 16
    private var raw: [UInt8]

    /// WITRN's "Reset" values: a passive 50 V / 5 A / EPR, USB 2.0 cable.
    public init() {
        raw = [UInt8](repeating: 0, count: Self.recordSize)
        raw[20] = 2
        set32(21, 0xFF00_A041)
        idHeader = 0x1860_0000
        cableVDO = 0x000A_2640
        set32(41, 0x3C50_0008)
        set32(45, 0xFF00_A042)
        set32(49, 0x8087_0000)
        set32(57, 0x8087_A043)
        set32(61, 0x0001_0001)
        setName("my emark1")
    }

    public init(record: [UInt8]) throws {
        guard record.count == Self.recordSize else {
            throw CableError.invalidEmark("An e-marker file has \(Self.recordSize) bytes; this one has \(record.count).")
        }
        guard recordChecksum(record[0..<65]) == record[65] else {
            throw CableError.invalidEmark("The e-marker data is damaged or empty (checksum mismatch).")
        }
        guard record[0..<19].contains(0) else {
            throw CableError.invalidEmark("The e-marker name isn't terminated, so the cable would ignore it.")
        }
        raw = record
        raw[65] = 0   // worked out again in `record`, so equal markers compare equal
    }

    public var record: [UInt8] {
        var b = raw
        b[65] = recordChecksum(b[0..<65])
        return b
    }

    private func get32(_ i: Int) -> UInt32 { raw.le32(i) }
    private mutating func set32(_ i: Int, _ v: UInt32) { raw.replaceSubrange(i..<(i + 4), with: v.leBytes) }

    public var name: String {
        get { String(decoding: raw[0..<19].prefix { $0 != 0 }, as: UTF8.self) }
        set { setName(newValue) }
    }
    private mutating func setName(_ s: String) {
        let ascii = Array(s.utf8.filter { (0x20...0x7E).contains($0) }.prefix(Self.maxNameLength))
        raw.replaceSubrange(0..<19, with: ascii + [UInt8](repeating: 0, count: 19 - ascii.count))
    }

    /// The firmware treats 2 as PD 3.0/3.1 and everything else as PD 2.0.
    public var isPD3: Bool {
        get { raw[20] == 2 }
        set { raw[20] = newValue ? 2 : 1 }
    }
    public var idHeader: UInt32 { get { get32(25) } set { set32(25, newValue) } }
    public var certStat: UInt32 { get { get32(29) } set { set32(29, newValue) } }
    public var productVDO: UInt32 { get { get32(33) } set { set32(33, newValue) } }
    public var cableVDO: UInt32 { get { get32(37) } set { set32(37, newValue) } }

    /// Bit fields, numbered as in the USB PD specification.
    public struct Field: Sendable {
        let word: WritableKeyPath<Emark, UInt32> & Sendable
        let shift: UInt32
        let width: UInt32
        public var maxValue: UInt32 { width == 32 ? .max : (1 << width) - 1 }
    }
    public static let vendorID = Field(word: \.idHeader, shift: 0, width: 16)
    public static let connectorType = Field(word: \.idHeader, shift: 21, width: 2)
    public static let modalOperation = Field(word: \.idHeader, shift: 26, width: 1)
    public static let productType = Field(word: \.idHeader, shift: 27, width: 3)
    public static let asDevice = Field(word: \.idHeader, shift: 30, width: 1)
    public static let asHost = Field(word: \.idHeader, shift: 31, width: 1)
    public static let deviceVersion = Field(word: \.productVDO, shift: 0, width: 16)
    public static let productID = Field(word: \.productVDO, shift: 16, width: 16)
    public static let usbSpeed = Field(word: \.cableVDO, shift: 0, width: 3)
    public static let current = Field(word: \.cableVDO, shift: 5, width: 2)
    public static let maxVoltage = Field(word: \.cableVDO, shift: 9, width: 2)
    public static let termination = Field(word: \.cableVDO, shift: 11, width: 2)
    public static let latency = Field(word: \.cableVDO, shift: 13, width: 4)
    public static let eprCapable = Field(word: \.cableVDO, shift: 17, width: 1)
    public static let plugType = Field(word: \.cableVDO, shift: 18, width: 2)
    public static let vdoVersion = Field(word: \.cableVDO, shift: 21, width: 3)
    public static let firmwareVersion = Field(word: \.cableVDO, shift: 24, width: 4)
    public static let hardwareVersion = Field(word: \.cableVDO, shift: 28, width: 4)

    public subscript(field: Field) -> UInt32 {
        get { (self[keyPath: field.word] >> field.shift) & field.maxValue }
        set {
            let mask = field.maxValue << field.shift
            self[keyPath: field.word] = (self[keyPath: field.word] & ~mask) | ((newValue & field.maxValue) << field.shift)
        }
    }

    public var summary: String {
        let amps = ["?", "3 A", "5 A", "?"][Int(self[Self.current])]
        let volts = [20, 30, 40, 50][Int(self[Self.maxVoltage])]
        return "\"\(name)\", \(isPD3 ? "PD 3.x" : "PD 2.0"), \(volts) V, \(amps), EPR \(self[Self.eprCapable] == 1 ? "yes" : "no"), "
            + String(format: "VID %04X PID %04X", self[Self.vendorID], self[Self.productID])
    }
}

extension CableSession {
    /// Nil when no valid record is stored; the cable then uses its built-in e-marker.
    public func storedEmark() throws -> Emark? {
        let record = try read(FlashMap.emark, Emark.recordSize)
        return try? Emark(record: record)
    }

    public func writeEmark(_ emark: Emark) throws {
        guard !emark.name.isEmpty else { throw CableError.invalidEmark("Give the e-marker a name first.") }
        let record = emark.record
        try withWriter(.emark) { w in
            try w.erasePage(FlashMap.emark)
            try w.write(FlashMap.emark, record)
            try w.verify(FlashMap.emark, record)
        }
    }

    public func eraseEmark() throws {
        try withWriter(.emark) { try $0.erasePage(FlashMap.emark) }
    }
}
