import Foundation

public enum CableError: Error, Equatable, LocalizedError {
    case noCable
    case severalCables(Int)
    case openFailed(Int32)
    case disconnected
    case sendFailed(Int32)
    case timeout(String)
    case refused(String)
    case badPacket(String)
    case sessionBroken
    case notInUpdateMode
    case differentCable(expected: String, found: String)
    case unknownBootloader(String)
    case addressOutsideScope(address: UInt32, count: Int, scope: String)
    case eraseNotBlank(UInt32)
    case verifyFailed(UInt32)
    case protectedAreaChanged(UInt32)
    case invalidVoltage(String)
    case voltageUnknown(String)
    case invalidEmark(String)
    case invalidFirmware(String)
    case unknownFirmware
    case backupFailed(String)

    public var errorDescription: String? {
        func hex(_ a: UInt32) -> String { String(format: "0x%08X", a) }
        switch self {
        case .noCable: return "No PDC005 found. Plug the cable's USB-C end into the Mac."
        case .severalCables(let n): return "\(n) PDC005 cables are connected. Connect only one."
        case .openFailed(let c): return "Couldn't open the cable (\(String(format: "0x%08X", UInt32(bitPattern: c)))). Is another program using it?"
        case .disconnected: return "The cable was disconnected."
        case .sendFailed(let c): return "Sending to the cable failed (\(String(format: "0x%08X", UInt32(bitPattern: c))))."
        case .timeout(let what): return "The cable didn't answer in time (\(what))."
        case .refused(let what): return "The cable refused: \(what)."
        case .badPacket(let what): return "Unexpected reply from the cable: \(what)."
        case .sessionBroken: return "The connection had an earlier error. Reconnect before doing anything else."
        case .notInUpdateMode: return "The cable isn't in PC mode yet. Unplug it, wait a second and plug it in again."
        case .differentCable(let e, let f): return "This is cable \(f), not \(e). Nothing was changed."
        case .unknownBootloader(let h): return "This cable has a bootloader version that hasn't been checked (\(h)). Writing is blocked; reading still works."
        case .addressOutsideScope(let a, let n, let s): return "Blocked a \(s) write outside its area (\(hex(a)), \(n) bytes)."
        case .eraseNotBlank(let a): return "Flash wasn't blank after erasing (\(hex(a)))."
        case .verifyFailed(let a): return "Data read back from the cable doesn't match (\(hex(a)))."
        case .protectedAreaChanged(let a): return "An area that should never change is different after the update (\(hex(a)))."
        case .invalidVoltage(let m): return m
        case .voltageUnknown(let why): return "\(why) The voltage setting on this cable is now unknown. Don't connect a device to it. Replug the cable, then write the setting again."
        case .invalidEmark(let m): return m
        case .invalidFirmware(let m): return "Not a usable PDC005 firmware file: \(m)."
        case .unknownFirmware: return "This isn't one of WITRN's firmware files that this program knows. Firmware that doesn't run can ruin the cable for good, so it needs your explicit permission."
        case .backupFailed(let m): return "Couldn't save the backup, so nothing was changed: \(m)."
        }
    }
}
