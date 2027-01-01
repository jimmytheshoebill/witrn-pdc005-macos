import Foundation
import Testing
@testable import PDC005Core

func open(_ c: SimulatedCable) throws -> CableSession {
    try CableSession(transport: c, trustedBootloaders: [SimulatedCable().bootloaderHash])
}
let outsideFirmware = Array(0..<0x2800) + Array(0xE800..<0x10000)
func same(_ a: [UInt8], _ b: [UInt8], _ idx: [Int]) -> Bool { idx.allSatisfy { a[$0] == b[$0] } }
func tempFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("pdc005-\(UUID().uuidString)") }

@Suite struct SessionTests {
    /// A request the real cable answered, rebuilt with the same clock fields.
    @Test func packetFormat() throws {
        let p = Packet.request(.readBlock, [0, 0, 0, 0x20, 0, 3], clock: 0)
        #expect(Array(p[0..<2]) == [0xFF, 0x55] && p[4] & 0x80 != 0 && p[8] == 11 && p[9] == 6)
        #expect(p[62] == UInt8((11 + 6 + 0x20 + 3) & 0xFF))
        #expect(p[63] == p[0..<62].reduce(0, &+))
        var bad = p; bad[20] ^= 1
        #expect(throws: CableError.self) { try Packet(parsing: bad) }
    }

    @Test func readsIdentity() throws {
        let id = try open(SimulatedCable()).identity()
        #expect(id == CableIdentity(serial: "123456", firmwareVersion: 0x11, firmwareValid: true, lockedByVendor: false))
    }

    @Test func setsVoltageAndTouchesNothingElse() throws {
        let c = SimulatedCable(), before = c.flash
        let s = try VoltageSetting(mode: .fixed, millivolts: 12000, epr: false, emark: true)
        let stored = try open(c).setVoltage(s)
        #expect(stored.millivolts == 12000)
        #expect(Array(c.flash[0xEC00..<0xEC0C]) == s.record)
        #expect(same(before, c.flash, Array(0..<0xEC00) + Array(0xEC0C..<0x10000)))
        #expect(!c.unlocked)
    }

    /// Cuts the power at every packet, with many random patterns for torn writes.
    /// Apart from the erase pulse itself, which is random by nature, the cable must
    /// hold the old setting, something lower that was being retired, the new one, or nothing.
    @Test(arguments: [nil, 9000, 20000]) func interruptedVoltageWrite(_ old: Int?) throws {
        let new = try VoltageSetting(mode: .custom, millivolts: 27980, epr: true, emark: true)
        func cable() throws -> SimulatedCable {
            let c = SimulatedCable()
            if let old { c.flash.replaceSubrange(0xEC00..<0xEC0C, with: try VoltageSetting(mode: .fixed, millivolts: old, epr: true, emark: true).record) }
            return c
        }
        let clean = try cable()
        try open(clean).setVoltage(new)
        let erase = try #require(clean.commands.firstIndex(of: 8))
        for n in 0..<clean.commands.count {
            for cut in SimulatedCable.Cut.allCases {
                for seed in 0..<(cut == .torn && clean.commands[n] == 9 ? 300 : 1) {
                    let c = try cable(), before = c.flash
                    c.cutAt = n; c.cut = cut; c.seed = UInt64(seed)
                    _ = try? open(c).setVoltage(new)
                    let v = StoredVoltage(record: Array(c.flash[0xEC00..<0xEC0C]))?.millivolts
                    if n < erase { #expect(v == nil || v! <= old!) }
                    if n > erase { #expect(v == nil || v == 27980) }
                    #expect(same(before, c.flash, Array(0..<0xEC00) + Array(0xF000..<0x10000)))
                }
            }
        }
    }

    /// From the first write to the last read, a lost connection must be reported as
    /// "setting unknown", and never before that.
    @Test func lostConnectionIsReportedHonestly() throws {
        let new = try VoltageSetting(mode: .fixed, millivolts: 12000, epr: true, emark: true)
        func cable() -> SimulatedCable {
            let c = SimulatedCable()
            // The remains of an interrupted write: not valid, but not blank either.
            c.flash.replaceSubrange(0xEC01..<0xEC0C, with: new.record[1...])
            return c
        }
        let clean = cable()
        try open(clean).setVoltage(new)
        #expect(clean.touched.first?.command == 8)   // its mode byte is 255: erased directly
        let first = try #require(clean.commands.firstIndex(of: 8))
        for n in 1..<clean.commands.count {
            let c = cable()
            c.cutAt = n
            do { try open(c).setVoltage(new); Issue.record("no error at \(n)") } catch let e as CableError {
                var unknown = false
                if case .voltageUnknown = e { unknown = true }
                #expect(unknown == (n >= first), "packet \(n)")
            }
        }
    }

    @Test func failedVoltageWriteSaysTheSettingIsUnknown() throws {
        let c = SimulatedCable()
        c.stuckAddress = 0x0800_EC03
        do {
            try open(c).setVoltage(VoltageSetting(mode: .fixed, millivolts: 9000, epr: false, emark: false))
            Issue.record("should have failed")
        } catch { #expect(error.localizedDescription.contains("now unknown")) }
        #expect(StoredVoltage(record: Array(c.flash[0xEC00..<0xEC0C])) == nil)
    }

    @Test func scopesAreEnforced() throws {
        let c = SimulatedCable(), before = c.flash, s = try open(c)
        let bad: [(WriteScope, UInt32)] = [
            (.firmware, 0x0800_0000), (.firmware, 0x0800_2400), (.firmware, 0x0800_E800), (.firmware, 0x0800_EC00),
            (.firmware, 0x0800_F800), (.firmware, 0x0800_FC00), (.firmware, 0x1FFF_F800), (.firmware, 0), (.firmware, .max - 1023),
            (.firmware, 0x0800_2900), (.voltage, 0x0800_E800), (.voltage, 0x0800_F000), (.emark, 0x0800_EC00), (.emark, 0x0800_F400),
        ]
        for (scope, a) in bad {
            #expect(throws: CableError.self) { try s.withWriterForTest(scope) { try $0.erasePage(a) } }
        }
        let t = try open(c)
        #expect(throws: CableError.self) { try t.withWriterForTest(.voltage) { try $0.write(0x0800_EFFF, [1, 2]) } }
        #expect(throws: CableError.self) { try t.withWriterForTest(.firmware) { try $0.write(0x0800_27FF, [1, 2]) } }
        #expect(throws: CableError.self) { try t.withWriterForTest(.emark) { try $0.write(0x0800_F000, []) } }
        #expect(c.touched.isEmpty && c.flash == before)
    }

    @Test func writerIsUselessAfterwards() throws {
        let s = try open(SimulatedCable())
        var kept: FlashWriter?
        try s.withWriter(.voltage) { kept = $0 }
        #expect(throws: CableError.self) { try kept!.erasePage(FlashMap.voltage) }
    }

    @Test func refusesToWriteWhenFirmwareIsRunningOrBootloaderUnknown() throws {
        let setting = try VoltageSetting(mode: .fixed, millivolts: 5000, epr: false, emark: false)
        let c = SimulatedCable(); c.runningFirmware = true
        #expect(throws: CableError.notInUpdateMode) { try open(c).setVoltage(setting) }
        let d = SimulatedCable(); d.flash[0x100] ^= 1
        #expect(throws: CableError.self) { try open(d).setVoltage(setting) }
        #expect(c.touched.isEmpty && d.touched.isEmpty)
    }

    @Test func stopsAfterAnyError() throws {
        let c = SimulatedCable(), s = try open(c)
        c.refuseCommand = 8
        let v = try VoltageSetting(mode: .fixed, millivolts: 5000, epr: false, emark: false)
        #expect(throws: CableError.self) { try s.setVoltage(v) }
        c.refuseCommand = nil
        #expect(throws: CableError.sessionBroken) { try s.identity() }
        #expect(!c.touched.contains { $0.command == 9 })
        #expect(!c.unlocked)
    }

    @Test func refusesASwappedCable() throws {
        let s = try open(SimulatedCable())
        #expect(throws: Never.self) { try s.requireCable(serial: "123456") }
        #expect(throws: CableError.differentCable(expected: "123457", found: "123456")) { try s.requireCable(serial: "123457") }
    }

    @Test func ignoresTelemetry() throws {
        let c = SimulatedCable(); c.chatter = true
        #expect(try open(c).identity().serial == "123456")
    }

    @Test func emarkRoundTripAndErase() throws {
        let c = SimulatedCable(), before = c.flash, s = try open(c)
        #expect(try s.storedEmark() == nil)
        var e = Emark(); e[Emark.vendorID] = 0x17EF
        try s.writeEmark(e)
        #expect(try s.storedEmark() == e)
        try s.eraseEmark()
        #expect(try s.storedEmark() == nil)
        #expect(c.flash == before)
    }
}

extension CableSession {
    /// Expected failures here happen before any packet, so the session can go on.
    func withWriterForTest(_ scope: WriteScope, _ work: (FlashWriter) throws -> Void) throws {
        var failure: Error?
        try withWriter(scope) { w in do { try work(w) } catch { failure = error } }
        if let failure { throw failure }
    }
}

@Suite struct UpdateTests {
    let body = TestFirmware.image(size: 3500, version: 0x13, fill: 0xA7)

    @Test func updatesAndLeavesTheRestAlone() throws {
        let c = SimulatedCable(), before = c.flash, folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let s = try open(c)
        var steps: [UpdateStep] = []
        let r = try s.updateFirmware(FirmwareFile(data: TestFirmware.file(body)), backupFolder: folder, allowUnknownFile: true) { p, _ in
            if steps.last != p { steps.append(p) }
        }
        #expect(steps == UpdateStep.allCases)
        #expect(try [UInt8](Data(contentsOf: r.backup)) == before)
        var want = body; want[0xC00] = 0xFE
        #expect(Array(c.flash[0x2800..<(0x2800 + body.count)]) == want)
        #expect(same(before, c.flash, outsideFirmware))
        #expect(c.startsFirmware && !c.unlocked)
        #expect(try s.identity().firmwareVersion == 0x13)
        // The valid word is the very last write.
        let writes = c.touched.filter { $0.command == 9 }
        #expect(writes.last?.address == FlashMap.firmwareValidWord && writes.last?.count == 4)
    }

    static let shards = 8

    /// Cuts the power at every packet of an update, in parallel shards that together
    /// cover every packet. The cable must never try to start incomplete firmware,
    /// and a second attempt must succeed.
    @Test(arguments: SimulatedCable.Cut.allCases, 0..<shards)
    func survivesPowerCutsEverywhere(_ cut: SimulatedCable.Cut, _ shard: Int) throws {
        let file = try FirmwareFile(data: TestFirmware.file(body))
        let clean = SimulatedCable(), folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try open(clean).updateFirmware(file, backupFolder: folder.appendingPathComponent("clean"), allowUnknownFile: true) { _, _ in }
        let total = clean.commands.count
        let unlock = try #require(clean.commands.firstIndex(of: 5))
        #expect(total - unlock > 100)
        for n in unlock..<total where n % Self.shards == shard {
            let c = SimulatedCable(), before = c.flash
            c.cutAt = n; c.cut = cut
            do {
                _ = try open(c).updateFirmware(file, backupFolder: folder.appendingPathComponent("\(n)a"), allowUnknownFile: true) { _, _ in }
            } catch {}
            let whole = body.indices.allSatisfy { $0 == 0xC00 || c.flash[0x2800 + $0] == body[$0] }
            #expect(!c.startsFirmware || whole || c.flash == before, "cut \(cut) at \(n)")
            #expect(same(before, c.flash, outsideFirmware), "cut \(cut) at \(n)")
            if cut == .halfway || cut == .torn {
                c.replug()
                _ = try open(c).updateFirmware(file, backupFolder: folder.appendingPathComponent("\(n)b"), allowUnknownFile: true) { _, _ in }
                #expect(c.startsFirmware && same(before, c.flash, outsideFirmware))
            }
        }
    }

    @Test func badFlashCellNeverGetsMarkedValid() throws {
        let c = SimulatedCable(), folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        c.stuckAddress = 0x0800_2A01
        #expect(throws: CableError.verifyFailed(0x0800_2A01)) {
            try open(c).updateFirmware(FirmwareFile(data: TestFirmware.file(body)), backupFolder: folder, allowUnknownFile: true) { _, _ in }
        }
        #expect(!c.startsFirmware && c.flash.le32(0x3400) == .max)
    }

    /// The gap the flash review found: a half-erased first page can look startable.
    @Test func tornFirstEraseNeverStarts() throws {
        let file = try FirmwareFile(data: TestFirmware.file(body)), folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clean = SimulatedCable()
        _ = try open(clean).updateFirmware(file, backupFolder: folder, allowUnknownFile: true) { _, _ in }
        #expect(clean.touched.first?.command == 9 && clean.touched.first?.address == FlashMap.firmwareTag)
        let firstErase = try #require(clean.commands.firstIndex(of: 8))
        for extra in 0..<4 {   // covers each of the four 256-byte pages
            let c = SimulatedCable()
            c.cutAt = firstErase + extra * 2; c.cut = .torn
            #expect(throws: CableError.self) {
                try open(c).updateFirmware(file, backupFolder: folder.appendingPathComponent("\(extra)"), allowUnknownFile: true) { _, _ in }
            }
            #expect(!c.startsFirmware)
        }
    }

    @Test func lateDamageIsNotLeftMarkedValid() throws {
        let c = SimulatedCable(), folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        c.lateFault = true
        #expect(throws: CableError.verifyFailed(0x0800_2950)) {
            try open(c).updateFirmware(FirmwareFile(data: TestFirmware.file(body)), backupFolder: folder, allowUnknownFile: true) { _, _ in }
        }
        #expect(!c.startsFirmware)
    }

    @Test func unknownFilesNeedPermission() throws {
        let c = SimulatedCable()
        #expect(throws: CableError.unknownFirmware) {
            try open(c).updateFirmware(FirmwareFile(data: TestFirmware.file(body)), backupFolder: tempFolder()) { _, _ in }
        }
        #expect(c.touched.isEmpty)
    }

    @Test func flashTestKeepsTheSetting() throws {
        let c = SimulatedCable()
        try open(c).testFlash()
        #expect(c.flash == SimulatedCable().flash)
        let v = try VoltageSetting(mode: .fixed, millivolts: 9000, epr: false, emark: false)
        c.flash.replaceSubrange(0xEC00..<0xEC0C, with: v.record)
        let before = c.flash
        try open(c).testFlash()
        #expect(c.flash == before)
    }

    @Test func nothingIsErasedWithoutABackup() throws {
        let c = SimulatedCable(), before = c.flash
        #expect(throws: CableError.self) {
            try open(c).updateFirmware(FirmwareFile(data: TestFirmware.file(body)),
                                       backupFolder: URL(fileURLWithPath: "/dev/null/nope"), allowUnknownFile: true) { _, _ in }
        }
        #expect(c.flash == before && c.touched.isEmpty)
    }

    @Test func silentCableStopsTheUpdate() throws {
        let c = SimulatedCable(), folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        c.muteFrom = 90
        #expect(throws: CableError.self) {
            try open(c).updateFirmware(FirmwareFile(data: TestFirmware.file(body)), backupFolder: folder, allowUnknownFile: true) { _, _ in }
        }
    }
}
