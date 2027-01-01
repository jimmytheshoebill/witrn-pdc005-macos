import Foundation
import Testing
@testable import PDC005Core

/// Plays back which USB IDs are connected over time. The clock moves only when the watch pauses.
private func watch(_ timeline: [(from: TimeInterval, ids: Set<UInt64>)]) -> (outcome: RestartOutcome, took: TimeInterval) {
    var t: TimeInterval = 0
    let outcome = RestartOutcome.watch(before: [1], timeout: 8, connected: { timeline.last { $0.from <= t }!.ids }, now: { t }, pause: { t += 0.02 })
    return (outcome, t)
}

@Suite struct RestartTests {
    /// Times measured on a real cable with firmware 1.3.
    @Test func twoReconnectsMeanTheFirmwareStarted() {
        let r = watch([(0, [1]), (0.37, []), (0.82, [2]), (1.68, []), (2.40, [3])])
        #expect(r.outcome == .firmwareStarted)
        #expect(r.took < 2.5)
    }

    @Test func gapsTooShortToSeeStillCountAsReconnects() {
        #expect(watch([(0, [1]), (0.5, [2]), (1.5, [3])]).outcome == .firmwareStarted)
    }

    @Test func oneReconnectMeansOnlyTheBootloaderStarted() {
        let r = watch([(0, [1]), (0.37, []), (0.82, [2])])
        #expect(r.outcome == .bootloaderOnly)
        #expect(r.took >= 8)
    }

    @Test func neverComingBackIsReported() {
        #expect(watch([(0, [1]), (0.37, [])]).outcome == .notBack)
    }

    /// The firmware started but never handed over, so there is nothing to talk to.
    @Test func disappearingAfterOneReconnectIsReported() {
        #expect(watch([(0, [1]), (0.37, []), (0.82, [2]), (1.68, [])]).outcome == .notBack)
    }

    @Test func notRestartingAtAllIsReported() {
        #expect(watch([(0, [1])]).outcome == .neverLeft)
    }

    /// For its first second the bootloader still has the flag the firmware left,
    /// so a restart then would skip the firmware.
    @Test(arguments: [(0xA500_0000, false), (0xA5FF_FFFE, false), (0xA500_0001, true), (0xA5FF_FFFF, true), (0xFFFF_FFFF, true), (0, true)] as [(UInt32, Bool)])
    func bootFlagSaysWhetherTheFirmwareIsNext(flag: UInt32, firmwareNext: Bool) throws {
        let c = SimulatedCable()
        c.flash.replaceSubrange(0xF400..<0xF404, with: flag.leBytes)
        #expect(try open(c).firmwareStartsNext() == firmwareNext)
    }
}
