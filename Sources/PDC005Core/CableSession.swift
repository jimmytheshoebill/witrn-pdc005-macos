import CryptoKit
import Foundation

public protocol HIDTransport: AnyObject {
    /// Sends one 64-byte report.
    func send(_ report: [UInt8]) throws
    /// Returns the next report, or nil if none arrives in time.
    func receive(timeout: TimeInterval) throws -> [UInt8]?
    func close()
}

public struct CableIdentity: Equatable, Sendable {
    public var serial: String
    /// High nibble = major, low nibble = minor. Nil when no firmware is installed.
    public var firmwareVersion: UInt8?
    public var firmwareValid: Bool
    public var lockedByVendor: Bool

    public init(serial: String, firmwareVersion: UInt8?, firmwareValid: Bool, lockedByVendor: Bool) {
        self.serial = serial
        self.firmwareVersion = firmwareVersion
        self.firmwareValid = firmwareValid
        self.lockedByVendor = lockedByVendor
    }

    public var versionText: String { firmwareVersion.map(Self.text) ?? "none" }
    public static func text(_ v: UInt8) -> String { "\(v >> 4).\(v & 0xF)" }
}

/// One conversation with a cable in PC mode. Use it from a single thread.
/// After any communication error it refuses further work: a late reply could
/// otherwise be taken for the answer to a newer command.
public final class CableSession {
    /// SHA-256 of the bootloader code (0000-23FF) of every version whose erase,
    /// write and boot logic has been analysed.
    public static let analysedBootloaders: Set<String> = [
        "012966138701b22da3f233eedd253e9877f4a6fb0b3252ac1b63ce417757f87c",
    ]

    /// Where the bootloader keeps the packet it is working on. Finding our own
    /// request there proves the bootloader is running, not the firmware.
    static let bootloaderPacketBuffer: UInt32 = 0x2000_0194

    private let transport: HIDTransport
    private let trustedBootloaders: Set<String>
    private var broken = false
    private var clearedForWriting = false

    static let replyTimeout: TimeInterval = 2
    static let maxWrite = 40
    static let maxRead = 1000

    public init(transport: HIDTransport, trustedBootloaders: Set<String> = CableSession.analysedBootloaders) throws {
        self.transport = transport
        self.trustedBootloaders = trustedBootloaders
        // Throw away anything left over from an earlier program.
        var stale = 0
        while try transport.receive(timeout: 0.02) != nil {
            stale += 1
            if stale > 1000 { throw CableError.badPacket("the cable keeps sending data") }
        }
        try acknowledged(.connect, [], "connect")
    }

    public func close() { transport.close() }

    // MARK: Packets

    private func exchange<T>(_ work: () throws -> T) throws -> T {
        guard !broken else { throw CableError.sessionBroken }
        do { return try work() } catch {
            broken = true
            throw error
        }
    }

    private func nextReply(_ what: String) throws -> Packet {
        let deadline = Date().addingTimeInterval(Self.replyTimeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0, let raw = try transport.receive(timeout: left) else { throw CableError.timeout(what) }
            let p = try Packet(parsing: raw)
            if p.command == Reply.telemetry { continue }
            return p
        }
    }

    private func acknowledged(_ command: Command, _ data: [UInt8], _ what: String) throws {
        try exchange {
            try transport.send(Packet.request(command, data))
            let r = try nextReply(what)
            switch r.command {
            case Reply.ok: return
            case Reply.refused: throw CableError.refused(what)
            default: throw CableError.badPacket("command \(r.command) while waiting for: \(what)")
            }
        }
    }

    // MARK: Reading

    public func read(_ address: UInt32, _ count: Int, progress: ((Double) -> Void)? = nil) throws -> [UInt8] {
        try exchange {
            var out: [UInt8] = []
            out.reserveCapacity(count)
            while out.count < count {
                let n = min(Self.maxRead, count - out.count)
                let request = (address + UInt32(out.count)).leBytes + [UInt8(n & 0xFF), UInt8(n >> 8)]
                try transport.send(Packet.request(.readBlock, request))
                var got = 0
                while got < n {
                    let r = try nextReply("read")
                    let want = min(40, n - got)
                    guard r.command == Command.readBlock.rawValue else {
                        throw CableError.badPacket("command \(r.command) during a read")
                    }
                    guard Int(r.length) == want else {
                        throw CableError.badPacket("\(r.length) bytes instead of \(want) during a read")
                    }
                    out += r.payload[0..<want]
                    got += want
                }
                progress?(Double(out.count) / Double(count))
            }
            return out
        }
    }

    public func identity() throws -> CableIdentity {
        let serial = try read(FlashMap.serial, 6).reversed().map { Cipher.encode($0) }
        let version = try read(FlashMap.firmwareVersion, 1)[0]
        let firstWord = try read(FlashMap.firmware.lowerBound, 4).le32(0)
        let valid = try read(FlashMap.firmwareValidWord, 4).le32(0)
        let marker = try read(FlashMap.lockMarker, 4).le32(0)
        let installed = firstWord != 0 && firstWord != .max
        return CableIdentity(
            serial: String(decoding: serial, as: UTF8.self),
            firmwareVersion: installed && version != 0xFF ? version : nil,
            firmwareValid: installed && valid != .max,
            lockedByVendor: marker == 0x1234_5678)
    }

    /// Makes sure this is the cable the person confirmed, not one swapped in since.
    public func requireCable(serial: String) throws {
        let found = try identity().serial
        guard found == serial else { throw CableError.differentCable(expected: serial, found: found) }
    }

    /// Reads the whole flash.
    public func readEverything(progress: ((Double) -> Void)? = nil) throws -> [UInt8] {
        try read(FlashMap.whole.lowerBound, FlashMap.whole.count, progress: progress)
    }

    // MARK: Writing

    /// Confirms that the bootloader is answering and that it's a version we know.
    func clearForWriting() throws {
        if clearedForWriting { return }
        let request = Packet.request(.readBlock, Self.bootloaderPacketBuffer.leBytes + [40, 0])
        let echo: [UInt8] = try exchange {
            try transport.send(request)
            let r = try nextReply("PC mode check")
            guard r.command == Command.readBlock.rawValue, r.length == 40 else {
                throw CableError.badPacket("PC mode check")
            }
            return Array(r.payload[0..<40])
        }
        guard echo == Array(request[0..<40]) else { throw CableError.notInUpdateMode }

        let code = try read(FlashMap.bootloaderCode.lowerBound, FlashMap.bootloaderCode.count)
        let hash = SHA256.hash(data: code).map { String(format: "%02x", $0) }.joined()
        guard trustedBootloaders.contains(hash) else { throw CableError.unknownBootloader(String(hash.prefix(16))) }
        clearedForWriting = true
    }

    /// Runs `work` with flash unlocked, limited to one scope, and always locks afterwards.
    func withWriter<T>(_ scope: WriteScope, _ work: (FlashWriter) throws -> T) throws -> T {
        try clearForWriting()
        try acknowledged(.unlock, [], "unlock flash")
        let writer = FlashWriter(session: self, scope: scope)
        do {
            let result = try work(writer)
            writer.finished = true
            try acknowledged(.lock, [], "lock flash")
            return result
        } catch {
            writer.finished = true
            // Best effort, even on a broken session: nothing is read back from here on.
            try? transport.send(Packet.request(.lock))
            broken = true
            throw error
        }
    }

    /// Restarts the cable. It reappears on USB by itself.
    public func reboot() throws { try acknowledged(.reboot, [], "restart") }

    fileprivate func sendErase(_ address: UInt32) throws {
        try acknowledged(.erase, address.leBytes, "erase")
    }

    fileprivate func sendWrite(_ address: UInt32, _ data: [UInt8]) throws {
        try acknowledged(.write, address.leBytes + [UInt8(data.count)] + data, "write")
    }
}

/// The only path to an erase or write command. Checks every address against its scope.
final class FlashWriter {
    private let session: CableSession
    let scope: WriteScope
    fileprivate var finished = false
    /// True from the first erase or write command on, whether or not it succeeded.
    private(set) var mayHaveChanged = false

    fileprivate init(session: CableSession, scope: WriteScope) {
        self.session = session
        self.scope = scope
    }

    /// Erases one 1 KB page and confirms that it's blank.
    func erasePage(_ address: UInt32) throws {
        guard !finished else { throw CableError.sessionBroken }
        guard address % FlashMap.pageSize == 0 else {
            throw CableError.addressOutsideScope(address: address, count: Int(FlashMap.pageSize), scope: scope.rawValue)
        }
        try scope.check(address, count: Int(FlashMap.pageSize))
        mayHaveChanged = true
        try session.sendErase(address)
        let back = try session.read(address, Int(FlashMap.pageSize))
        if let i = back.firstIndex(where: { $0 != 0xFF }) { throw CableError.eraseNotBlank(address + UInt32(i)) }
    }

    /// Writes data in pieces of up to 40 bytes, like the vendor app.
    func write(_ address: UInt32, _ data: [UInt8], progress: ((Int) -> Void)? = nil) throws {
        guard !finished else { throw CableError.sessionBroken }
        try scope.check(address, count: data.count)
        var done = 0
        mayHaveChanged = true
        while done < data.count {
            let n = min(CableSession.maxWrite, data.count - done)
            try session.sendWrite(address + UInt32(done), Array(data[done..<(done + n)]))
            done += n
            progress?(done)
        }
    }

    func read(_ address: UInt32, _ count: Int) throws -> [UInt8] { try session.read(address, count) }

    func verify(_ address: UInt32, _ data: [UInt8]) throws {
        let back = try read(address, data.count)
        if let i = zip(back, data).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
            throw CableError.verifyFailed(address + UInt32(i))
        }
    }
}
