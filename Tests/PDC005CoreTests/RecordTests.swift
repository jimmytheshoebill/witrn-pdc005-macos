import Foundation
import Testing
@testable import PDC005Core

func hex(_ s: String) -> [UInt8] {
    let c = Array(s); return stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0..<($0 + 2)]), radix: 16)! }
}

@Suite struct VoltageTests {
    @Test func recordLayoutMatchesVendorStruct() throws {
        // type, emark, epr, mV LE16, mA LE16, reserved x4, sum + 165
        let s = try VoltageSetting(mode: .customWithCurrent, millivolts: 8400, milliamps: 2500, epr: false, emark: true)
        #expect(s.record == hex("010100d020c4090000000064"))
        let f = try VoltageSetting(mode: .fixed, millivolts: 20000, epr: true, emark: true)
        #expect(f.record[0..<7] == [2, 1, 1, 0x20, 0x4E, 0, 0])
    }

    @Test func everyAllowedSettingRoundTrips() throws {
        for mode in VoltageSetting.Mode.allCases {
            for mv in stride(from: 3300, through: 28000, by: 20) where !mode.isFixed || VoltageSetting.fixedChoices.contains(mv) {
                let s = try VoltageSetting(mode: mode, millivolts: mv, milliamps: mode.hasCurrent ? 5000 : 0, epr: true, emark: true)
                let r = try #require(StoredVoltage(record: s.record))
                #expect(r.millivolts == mv && r.mode == mode && r.milliamps == s.milliamps && r.epr && r.emark)
            }
        }
    }

    @Test(arguments: [0, 3280, 3299, 28001, 28020, 65536, 70000, -5000, 5010, 12345])
    func rejectsBadVoltages(_ mv: Int) {
        #expect(throws: CableError.self) { try VoltageSetting(mode: .custom, millivolts: mv, epr: true, emark: true) }
    }

    @Test func enforcesCombinations() {
        #expect(throws: CableError.self) { try VoltageSetting(mode: .fixed, millivolts: 8400, epr: false, emark: false) }
        #expect(throws: CableError.self) { try VoltageSetting(mode: .fixed, millivolts: 28000, epr: false, emark: true) }
        #expect(throws: CableError.self) { try VoltageSetting(mode: .custom, millivolts: 20020, epr: false, emark: true) }
        #expect(throws: CableError.self) { try VoltageSetting(mode: .custom, millivolts: 9000, epr: true, emark: false) }
        #expect(throws: CableError.self) { try VoltageSetting(mode: .fixedWithCurrent, millivolts: 20000, milliamps: 5000, epr: false, emark: false) }
        #expect(throws: CableError.self) { try VoltageSetting(mode: .fixedWithCurrent, millivolts: 20000, milliamps: 9001, epr: true, emark: true) }
        #expect(throws: CableError.self) { try VoltageSetting(mode: .custom, millivolts: 9000, milliamps: 3000, epr: true, emark: true) }
        #expect(throws: Never.self) { try VoltageSetting(mode: .custom, millivolts: 20000, epr: false, emark: false) }
    }

    @Test func everythingButFiveVoltsNeedsConfirmation() throws {
        for mv in stride(from: 3300, through: 28000, by: 20) {
            let s = try VoltageSetting(mode: .custom, millivolts: mv, epr: true, emark: true)
            #expect(s.needsConfirmation == (mv != 5000))
            #expect(mv >= 5000 || s.warning!.contains("gives 5 V when first plugged in"))
        }
    }

    @Test func readsOnlyWhatTheCableAccepts() {
        #expect(StoredVoltage(record: [UInt8](repeating: 0xFF, count: 12)) == nil)
        var b: [UInt8] = [0, 1, 1, 0x61, 0x6D, 0, 0, 0, 0, 0, 0]   // 28001 mV
        b.append(recordChecksum(b[...]))
        #expect(StoredVoltage(record: b) == nil)
    }

    @Test func formatting() {
        #expect(VoltageSetting.volts(8400) == "8.4 V")
        #expect(VoltageSetting.volts(20000) == "20 V")
        #expect(VoltageSetting.amps(3350) == "3.35 A")
    }
}

@Suite struct EmarkTests {
    /// Read from a PDC005; the same bytes as WITRN's Lenovo C170 file.
    let c170 = hex("5b636f7069656420656d61726b5d0000000000000241a000ffef17001818150000000074a540460a00000000000000000000000000000000000000000000000000d7")

    @Test func parsesRealRecord() throws {
        let e = try Emark(record: c170)
        #expect(e.name == "[copied emark]" && e.isPD3)
        #expect(e.idHeader == 0x180017EF && e.certStat == 0x1518 && e.productVDO == 0xA5740000 && e.cableVDO == 0x000A4640)
        #expect(e[Emark.vendorID] == 0x17EF && e[Emark.productType] == 3 && e[Emark.current] == 2)
        #expect(e[Emark.maxVoltage] == 3 && e[Emark.eprCapable] == 1 && e[Emark.latency] == 2 && e[Emark.plugType] == 2)
        #expect(e.record == c170)
    }

    @Test func defaultMatchesVendorReset() {
        let e = Emark()
        #expect(e.name == "my emark1" && e.cableVDO == 0x000A2640 && e.idHeader == 0x18600000)
        #expect(Array(e.record[21..<25]) == [0x41, 0xA0, 0x00, 0xFF])
        #expect((try? Emark(record: e.record)) == e)
    }

    @Test func rejectsDamage() {
        var b = c170; b[30] ^= 1
        #expect(throws: CableError.self) { try Emark(record: b) }
        #expect(throws: CableError.self) { try Emark(record: [UInt8](repeating: 0xFF, count: 66)) }
        #expect(throws: CableError.self) { try Emark(record: Array(c170.dropLast())) }
    }

    @Test func fieldsStayInTheirBits() {
        var e = Emark(); let before = e.cableVDO
        e[Emark.current] = 7
        #expect(e.cableVDO == before | 0x60)
        e.name = "a name that is far too long ✓"
        #expect(e.name == "a name that is f" && e.record[16...18] == [0, 0, 0])
    }
}

@Suite struct SourceCapsTests {
    @Test func parsesRealRecord() throws {
        let r = hex("785634122c91810a2cd102002cb10400f4410600f4d107e06421a4c100000000f4c108008c9630d2000000000000000006029b")
        let c = try #require(SourceCaps(record: r))
        #expect(c.spr.map(\.detail) == ["5 V at 3 A", "9 V at 3 A", "15 V at 3 A", "20 V at 5 A",
                                        "9 V to 15 V at 5 A, 15 V to 20 V at 5 A", "3.3 V to 21 V at 5 A"])
        #expect(c.epr.map(\.detail) == ["28 V at 5 A", "15 V to 28 V, 140 W"])
        #expect(c.epr.map(\.name) == ["Fixed", "EPR AVS"])
        var bad = r; bad[10] ^= 1
        #expect(SourceCaps(record: bad) == nil)
    }
}

@Suite struct FirmwareFileTests {
    let body = TestFirmware.image(size: 5000, version: 0x13, fill: 0)

    @Test func acceptsGoodFile() throws {
        let f = try FirmwareFile(data: TestFirmware.file(body))
        #expect(f.image == body && f.versionText == "1.3" && f.date == "2026-12-28" && f.knownAs == nil)
    }

    @Test func rejectsBadFiles() {
        func bad(_ change: (inout [UInt8]) -> Void) {
            #expect(throws: CableError.self) { try FirmwareFile(data: TestFirmware.file(body, change: change)) }
        }
        bad { $0[0] = 0 }; bad { $0[20] ^= 1 }; bad { $0[36] ^= 1 }; bad { $0[500] ^= 1 }
        bad { $0.removeLast() }; bad { $0[9] = 13 }
        func badBody(_ change: (inout [UInt8]) -> Void) {
            var b = body; change(&b)
            #expect(throws: CableError.self) { try FirmwareFile(data: TestFirmware.file(b)) }
        }
        badBody { $0[0xC00] = 0xFE }; badBody { $0[0x810] = 0 }; badBody { $0[5] = 0 }
        badBody { $0.replaceSubrange(0..<4, with: [255, 255, 255, 255]) }
        #expect(throws: CableError.self) { try FirmwareFile(data: []) }
        #expect(throws: CableError.self) { try FirmwareFile(data: TestFirmware.file(TestFirmware.image(size: 0xC001, version: 1, fill: 0))) }
        #expect(throws: Never.self) { try FirmwareFile(data: TestFirmware.file(TestFirmware.image(size: 0xC000, version: 1, fill: 0))) }
    }

    static let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../vendor/package/02-固件")
    @Test(.enabled(if: FileManager.default.fileExists(atPath: vendor.path)))
    func acceptsVendorFiles() throws {
        let a = try FirmwareFile(contentsOf: Self.vendor.appendingPathComponent("PDC005_1.3.dc5"))
        #expect(a.versionText == "1.3" && a.image.count == 38592 && a.knownAs?.contains("standard") == true)
        let b = try FirmwareFile(contentsOf: Self.vendor.appendingPathComponent("实验室固件-MIPPS协议/PDC005_MI_V1.0.dc5"))
        #expect(b.versionText == "1.0" && b.knownAs?.contains("MIPPS") == true)
    }
}

@Suite struct InputTests {
    @Test(arguments: [("8.4", 8400), ("20", 20000), ("3.3", 3300), ("12.345", 12345), ("0.1", 100), ("05", 5000), ("12.040", 12040)])
    func exactUnits(_ c: (String, Int)) { #expect(UserInput.milli(fromUnits: c.0) == c.1) }

    @Test(arguments: ["", ".", "8.", ".4", "8,4", "8.4.5", "1e3", "-5", "+5", " 9", "9v", "8.4001", "٩", "２０", "0x9", "123456", "99999999999999999999"])
    func refusesAnythingElse(_ s: String) { #expect(UserInput.milli(fromUnits: s) == nil) }

    @Test func millis() {
        #expect(UserInput.milli(fromMilli: "8400") == 8400)
        #expect(UserInput.milli(fromMilli: "8.4") == nil && UserInput.milli(fromMilli: "") == nil)
    }
}

@Suite struct VoltageFormTests {
    @Test func startsAtFiveVolts() throws {
        #expect(try VoltageForm().setting.get().millivolts == 5000)
    }

    @Test func fixedModeIgnoresTheTextField() throws {
        var f = VoltageForm(); f.voltText = "28"; f.mode = .fixed; f.fixedMV = 9000
        #expect(try f.setting.get().millivolts == 9000)
        f.mode = .custom
        #expect(try f.setting.get().millivolts == 28000)
    }

    @Test func forcesEPRAndEmark() throws {
        var f = VoltageForm(); f.epr = false; f.emark = false; f.mode = .custom; f.voltText = "20.02"
        #expect(f.eprForced && f.emarkForced)
        let s = try f.setting.get()
        #expect(s.epr && s.emark)
        f.voltText = "20"
        #expect(!f.eprForced && !f.eprOn && !f.emarkOn)
        f.mode = .customWithCurrent; f.ampText = "3.05"
        #expect(f.emarkForced && !f.eprOn)
    }

    @Test func unitSwitchKeepsTheValue() throws {
        var f = VoltageForm(); f.mode = .custom; f.voltText = "8.4"
        f.setVoltUnit(.milli)
        #expect(f.voltText == "8400" && f.millivolts == 8400)
        f.setVoltUnit(.whole)
        #expect(f.voltText == "8.4" && f.millivolts == 8400)
        f.voltText = "abc"; f.setVoltUnit(.milli)
        #expect(f.millivolts == nil)
    }

    @Test func badTextNeverBecomesASetting() {
        for t in ["", "8,4", "1e1", "28.02", "3.2", "9 V"] {
            var f = VoltageForm(); f.mode = .custom; f.voltText = t
            #expect(throws: CableError.self) { try f.setting.get() }
        }
    }

    @Test func showsWhatTheCableHolds() throws {
        for mode in VoltageSetting.Mode.allCases {
            let s = try VoltageSetting(mode: mode, millivolts: 20000, milliamps: mode.hasCurrent ? 4700 : 0, epr: true, emark: true)
            let f = VoltageForm(try #require(StoredVoltage(record: s.record)))
            #expect(try f.setting.get() == s)
        }
    }
}
