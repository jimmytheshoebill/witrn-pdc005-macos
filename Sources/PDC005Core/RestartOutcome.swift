import Foundation

/// What a restart looks like from the USB side. Working firmware connects first and
/// then hands over to the bootloader, which connects again: two reconnects. If the
/// firmware can't start, only the bootloader connects.
public enum RestartOutcome: Equatable, Sendable {
    case firmwareStarted, bootloaderOnly, notBack, neverLeft

    /// Call right after the restart command. `before` is what was connected until then;
    /// every reconnect has a new ID, so gaps too short to see don't matter.
    public static func watch(before: Set<UInt64>, timeout: TimeInterval = 8,
                             connected: () -> Set<UInt64> = IOKitTransport.connectedIDs,
                             now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                             pause: () -> Void = { usleep(20_000) }) -> RestartOutcome {
        let start = now()
        var seen = before
        var current = connected()
        while true {
            seen.formUnion(current)
            if seen.count - before.count >= 2 { return .firmwareStarted }
            guard now() - start < timeout else { break }
            pause()
            current = connected()
        }
        if current.isEmpty { return .notBack }
        return current.isSubset(of: before) ? .neverLeft : .bootloaderOnly
    }
}

extension CableSession {
    /// Whether the bootloader will try the firmware at the next start. The firmware clears
    /// this flag when it hands over, and the bootloader sets it again after a second on USB.
    public func firmwareStartsNext() throws -> Bool {
        let flag = try read(FlashMap.bootFlag.lowerBound, 4).le32(0)
        return flag >> 24 != 0xA5 || flag & 1 == 1
    }
}
