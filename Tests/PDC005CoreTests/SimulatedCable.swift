import CryptoKit
import Foundation
@testable import PDC005Core

/// Behaves like the PDC005's bootloader, including the parts that are dangerous:
/// it erases its own code if told to, and flash writes can only clear bits.
final class SimulatedCable: HIDTransport {
    /// `torn`: power fails inside one 256-byte page erase or program, which leaves random bits.
    enum Cut: CaseIterable { case before, halfway, torn, after }

    var flash: [UInt8]
    /// Only tracked: the real bootloader unlocks flash by itself for every erase and write.
    var unlocked = false
    private var noise = SplitMix(seed: 1)
    var seed: UInt64 = 0
    var commands: [UInt8] = []
    var touched: [(command: UInt8, address: UInt32, count: Int)] = []
    private var packetBuffer = [UInt8](repeating: 0, count: 64)
    private var replies: [[UInt8]] = []

    // Faults
    var cutAt: Int?
    var cut = Cut.before
    var dead = false
    var muteFrom: Int?
    var refuseCommand: UInt8?
    var stuckAddress: UInt32?
    var runningFirmware = false
    var chatter = false
    /// Damages a firmware byte as the valid word is written.
    var lateFault = false

    init(flash: [UInt8] = SimulatedCable.factoryFlash()) { self.flash = flash }

    static func factoryFlash() -> [UInt8] {
        var f = [UInt8](repeating: 0xFF, count: 0x10000)
        for i in 0..<0x2800 { f[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 8) }
        for (i, c) in "123456".utf8.reversed().enumerated() { f[0x24FA + i] = Cipher.decodeInverse(c) }
        let old = TestFirmware.image(size: 9000, version: 0x11, fill: 0x5C)
        f.replaceSubrange(0x2800..<(0x2800 + old.count), with: old)
        f.replaceSubrange(0x3400..<0x3404, with: [0xFE, 0xFF, 0xFF, 0xFF])
        f.replaceSubrange(0xF400..<0xF404, with: [0xFF, 0xFF, 0xFF, 0xA5])
        for i in 0..<27 { f[0xF800 + i] = UInt8(i * 7); f[0xF900 + i] = UInt8(i * 7) }
        f.replaceSubrange(0xFC00..<0xFC04, with: [0x5A, 0, 0, 0xA5])
        return f
    }

    var bootloaderHash: String {
        SHA256.hash(data: flash[0..<0x2400]).map { String(format: "%02x", $0) }.joined()
    }

    /// The bootloader's own decision, from its code at 0x046C and 0x04A2.
    var startsFirmware: Bool {
        let first = flash.le32(0x2800)
        return first != 0 && first != .max && flash.le32(0x3400) != .max
            && Array(flash[0x3010..<0x3014]) == Array("PDC5".utf8)
    }

    func replug() {
        dead = false; cutAt = nil; muteFrom = nil; unlocked = false; replies = []; commands = []; touched = []
    }

    func close() {}

    func send(_ r: [UInt8]) throws {
        if dead { throw CableError.disconnected }
        let p = try Packet(parsing: r)
        let index = commands.count
        commands.append(p.command)
        let cutting = cutAt == index
        if cutting, cut == .before { dead = true; return }
        packetBuffer = r
        if let m = muteFrom, index >= m { return }
        if p.command == refuseCommand { reply(1); return }
        let address = p.payload.le32(0)
        if chatter { reply(26) }

        switch p.command {
        case 3: reply(2)
        case 4: unlocked = false; reply(2)
        case 5: unlocked = true; reply(2)
        case 8:
            touched.append((8, address, 1024))
            let pages = address <= 0x0800_FBFF ? 4 : 1
            noise = SplitMix(seed: UInt64(index) &+ seed &* 1000)
            let tornPage = (index + Int(seed)) % pages
            for page in 0..<(cutting && cut == .halfway ? pages / 2 : pages) {
                let start = (Int(address - 0x0800_0000) & ~0xFF) + page * 256
                if cutting, cut == .torn, page >= tornPage {
                    if page == tornPage { for i in start..<(start + 256) { flash[i] |= noise.byte() } }
                    continue
                }
                for i in start..<(start + 256) { flash[i] = 0xFF }
            }
            reply(2)
        case 9:
            let n = Int(p.payload[4])
            touched.append((9, address, n))
            noise = SplitMix(seed: UInt64(index) &+ seed &* 1000)
            for i in 0..<(cutting && cut == .halfway ? n / 2 : n) {
                let at = Int(address - 0x0800_0000) + i
                flash[at] &= p.payload[5 + i] | (cutting && cut == .torn ? noise.byte() : 0)
                if stuckAddress == address + UInt32(i) { flash[at] = 0 }
            }
            if lateFault, address == FlashMap.firmwareValidWord { flash[0x2950] ^= 1 }
            reply(2)
        case 11:
            let n = Int(p.payload.le16(4))
            let data = memory(address, n)
            for s in stride(from: 0, to: n, by: 40) { reply(11, Array(data[s..<min(s + 40, n)])) }
        case 23: reply(2); dead = true
        case 6: fatalError("read protection command sent")
        default: fatalError("unexpected command \(p.command)")
        }
        if cutting { dead = true }
    }

    private func memory(_ a: UInt32, _ n: Int) -> [UInt8] {
        if a >= 0x2000_0000 {
            let o = Int(a - CableSession.bootloaderPacketBuffer)
            return runningFirmware ? [UInt8](repeating: 0x33, count: n) : Array(packetBuffer[o..<(o + n)])
        }
        let o = Int(a - 0x0800_0000)
        return Array(flash[o..<(o + n)])
    }

    private func reply(_ command: UInt8, _ data: [UInt8] = []) {
        var b = [UInt8](repeating: 0, count: 64)
        b[0] = 0xFF; b[1] = 0x55; b[8] = command; b[9] = UInt8(data.count)
        for (i, v) in data.enumerated() { b[10 + i] = v }
        Packet.seal(&b)
        replies.append(b)
    }

    func receive(timeout: TimeInterval) throws -> [UInt8]? {
        if dead { throw CableError.disconnected }
        return replies.isEmpty ? nil : replies.removeFirst()
    }
}

extension Cipher {
    /// Flash holds the serial so that `encode` turns it into text.
    static func decodeInverse(_ c: UInt8) -> UInt8 { UInt8(encodeTable.firstIndex(of: c)!) }
}

enum TestFirmware {
    static func image(size: Int, version: UInt8, fill: UInt8) -> [UInt8] {
        var b = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 13) ^ fill }
        b.replaceSubrange(0..<8, with: [0x6F, 0x20, 0xE0, 0x01, 0x00, 0x28, 0x00, 0x00])
        b[0x800] = version
        b.replaceSubrange(0x810..<0x814, with: Array("PDC5".utf8))
        b.replaceSubrange(0xC00..<0xC04, with: [0xFF, 0xFF, 0xFF, 0xFF])
        return b
    }

    static func file(_ body: [UInt8], change: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
        var h = Array("gzutapp".utf8) + [0xEA, 0x07, 12, 28] + [UInt8](repeating: 0, count: 9) + FirmwareFile.productID
        h += UInt32(body.count).leBytes + UInt32(body.reduce(0, ^)).leBytes
        h += body.reduce(UInt32(0), { $0 &+ UInt32($1) }).leBytes
        var d = h + body
        change(&d)
        return d.map(Cipher.encode)
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
    mutating func byte() -> UInt8 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return UInt8(truncatingIfNeeded: z ^ (z >> 31))
    }
}
