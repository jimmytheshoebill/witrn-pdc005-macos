import CryptoKit
import Foundation

/// A .dc5 file: substitution-coded, with a 48-byte header and a flat image for 0x08002800.
public struct FirmwareFile: Equatable, Sendable {
    static let headerSize = 48
    static let magic = Array("gzutapp".utf8)
    static let productID: [UInt8] = [0x7F, 0x01, 0xA2, 0x21, 0x6E, 0x46, 0x9E, 0x48,
                                     0xBF, 0x31, 0x99, 0xF5, 0x44, 0x30, 0xF9, 0xF9]
    static let versionOffset = Int(FlashMap.firmwareVersion - FlashMap.firmware.lowerBound)
    static let tagOffset = Int(FlashMap.firmwareTag - FlashMap.firmware.lowerBound)
    static let validOffset = Int(FlashMap.firmwareValidWord - FlashMap.firmware.lowerBound)
    static let validWord: UInt32 = 0xFFFF_FFFE

    /// Files from WITRN's PDC005_V13.zip package.
    static let known = [
        "71354391139e211656f28865d4e7988ee624114b9d4b94f778404e4702bbb12b": "WITRN standard firmware 1.3",
        "54c8057e24edeb44006c798a0fc3dc048c9bb28d14276ff4b987539b55b0c2f3": "WITRN MIPPS lab firmware 1.0 (Xiaomi/CUKTECH chargers only)",
    ]

    public let image: [UInt8]
    public let version: UInt8
    public let date: String
    /// Set when the file is one of WITRN's published files, byte for byte.
    public let knownAs: String?

    public init(contentsOf url: URL) throws {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw CableError.invalidFirmware(error.localizedDescription) }
        try self.init(data: [UInt8](data))
    }

    public init(data: [UInt8]) throws {
        func fail(_ m: String) -> CableError { .invalidFirmware(m) }
        guard data.count > Self.headerSize + Self.validOffset + 4 else { throw fail("too short") }
        guard data.count <= Self.headerSize + FlashMap.firmware.count else { throw fail("too large") }
        let d = data.map(Cipher.decode)
        guard Array(d[0..<7]) == Self.magic else { throw fail("wrong file type") }
        let year = Int(d.le16(7)), month = Int(d[9]), day = Int(d[10])
        guard (2020..<2050).contains(year), (1...12).contains(month), (1...31).contains(day) else { throw fail("bad date") }
        guard Array(d[20..<36]) == Self.productID else { throw fail("made for a different product") }
        let body = Array(d[Self.headerSize...])
        guard Int(d.le32(36)) == body.count else { throw fail("wrong size") }
        guard d.le32(40) == UInt32(body.reduce(0, ^)),
              d.le32(44) == body.reduce(UInt32(0), { $0 &+ UInt32($1) }) else { throw fail("checksum mismatch") }

        // What the bootloader looks at before it starts the firmware.
        guard body.le32(0) != 0, body.le32(0) != .max, body.le32(4) == 0x2800 else { throw fail("no start code") }
        guard Array(body[Self.tagOffset..<(Self.tagOffset + 4)]) == Array("PDC5".utf8) else { throw fail("no PDC005 tag") }
        // This word must stay blank until the image has been verified.
        guard body.le32(Self.validOffset) == .max else { throw fail("the valid word isn't blank") }

        image = body
        version = body[Self.versionOffset]
        date = String(format: "%04d-%02d-%02d", year, month, day)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        knownAs = Self.known[hash]
    }

    public var versionText: String { CableIdentity.text(version) }
}
