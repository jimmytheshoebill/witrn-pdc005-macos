import Foundation

public enum UpdateStep: String, CaseIterable, Sendable {
    case backup = "Backing up the cable"
    case erase = "Erasing the old firmware"
    case write = "Writing the new firmware"
    case verify = "Checking every byte of the cable"
    case activate = "Marking the firmware as valid"
    case finalCheck = "Checking every byte again"
}

public struct UpdateResult: Equatable, Sendable {
    public let backup: URL
    public let version: UInt8
}

extension CableSession {
    /// Saves a full copy of the flash and confirms that it's on disk.
    @discardableResult
    public func saveBackup(to folder: URL, progress: ((Double) -> Void)? = nil) throws -> (url: URL, flash: [UInt8]) {
        let id = try identity()
        let flash = try readEverything(progress: progress)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let serial = id.serial.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let url = folder.appendingPathComponent("pdc005_\(serial)_fw\(id.versionText)_\(f.string(from: Date())).bin")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(flash).write(to: url, options: .withoutOverwriting)
            guard try Data(contentsOf: url) == Data(flash) else { throw CableError.backupFailed("the saved file differs") }
        } catch let e as CableError { throw e } catch { throw CableError.backupFailed(error.localizedDescription) }
        return (url, flash)
    }

    /// Updates the firmware. If this stops at any point, the cable stays in PC mode
    /// and the update can be run again. The bootloader starts firmware only if its
    /// first word, its tag and its valid word are all present, so:
    /// 1. the old tag is destroyed before anything is erased. A page that loses power
    ///    halfway through an erase can look intact, and would otherwise be started;
    /// 2. the new valid word is written last, after the whole flash has been checked.
    public func updateFirmware(_ file: FirmwareFile, backupFolder: URL, allowUnknownFile: Bool = false,
                               progress: @escaping (UpdateStep, Double) -> Void) throws -> UpdateResult {
        guard file.knownAs != nil || allowUnknownFile else { throw CableError.unknownFirmware }
        let base = FlashMap.firmware.lowerBound
        let image = file.image
        let pageSize = Int(FlashMap.pageSize)
        let pages = (image.count + pageSize - 1) / pageSize

        try clearForWriting()
        progress(.backup, 0)
        let (backup, before) = try saveBackup(to: backupFolder) { progress(.backup, $0) }

        // What the whole flash must hold afterwards, before the valid word is set.
        var expected = before
        let start = Int(base - FlashMap.whole.lowerBound)
        for i in 0..<(pages * pageSize) { expected[start + i] = i < image.count ? image[i] : 0xFF }

        try withWriter(.firmware) { w in
            progress(.erase, 0)
            try w.destroyFirmwareTag()
            for p in 0..<pages {
                try w.erasePage(base + UInt32(p * pageSize))
                progress(.erase, Double(p + 1) / Double(pages))
            }
            // Same pattern as the vendor app: 1 KB blocks in pieces of 40 bytes.
            for p in 0..<pages {
                let from = p * pageSize, to = min(from + pageSize, image.count)
                try w.write(base + UInt32(from), Array(image[from..<to])) {
                    progress(.write, Double(from + $0) / Double(image.count))
                }
            }
            progress(.verify, 0)
            try compareFlash(with: expected) { progress(.verify, $0) }
            progress(.activate, 0)
            try w.write(FlashMap.firmwareValidWord, FirmwareFile.validWord.leBytes)
            try w.verify(FlashMap.firmwareValidWord, FirmwareFile.validWord.leBytes)
            progress(.activate, 1)
        }

        progress(.finalCheck, 0)
        let valid = start + FirmwareFile.validOffset
        expected.replaceSubrange(valid..<(valid + 4), with: FirmwareFile.validWord.leBytes)
        do { try compareFlash(with: expected) { progress(.finalCheck, $0) } } catch CableError.verifyFailed(let address) {
            // Don't leave bad firmware marked as good.
            try withWriter(.firmware) { try $0.destroyFirmwareTag() }
            throw CableError.verifyFailed(address)
        }
        return UpdateResult(backup: backup, version: file.version)
    }

    private func compareFlash(with expected: [UInt8], progress: @escaping (Double) -> Void) throws {
        let now = try readEverything(progress: progress)
        var elsewhere: UInt32?
        for i in 0..<expected.count where now[i] != expected[i] {
            let address = FlashMap.whole.lowerBound + UInt32(i)
            // The firmware comes first: that is what decides whether it may start.
            if FlashMap.firmware.contains(address) { throw CableError.verifyFailed(address) }
            // The bootloader updates its own boot flag shortly after plug-in.
            if elsewhere == nil, !FlashMap.bootFlag.contains(address) { elsewhere = address }
        }
        if let elsewhere { throw CableError.protectedAreaChanged(elsewhere) }
    }

    /// Checks on real hardware what an update relies on: erase, write, read back,
    /// and clearing bytes that are already written without disturbing their
    /// neighbours. Uses the voltage page, and puts the stored setting back.
    public func testFlash() throws {
        let page = FlashMap.voltage
        let stored = try read(page, VoltageSetting.recordSize)
        let area = page + 0x100   // a flash page the voltage record isn't in
        var pattern = (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
        try changeVoltagePage { w in
            try w.clearVoltageRecord()
            try w.write(area, pattern)
            try w.verify(area, pattern)
            try w.write(area + 16, [0, 0, 0, 0])
            pattern.replaceSubrange(16..<20, with: [0, 0, 0, 0])
            try w.verify(page, [UInt8](repeating: 0xFF, count: 0x100) + pattern + [UInt8](repeating: 0xFF, count: 0x300 - pattern.count))
            try w.erasePage(page)
            if StoredVoltage(record: stored) != nil {
                try w.writeVoltageRecord(stored)
            }
        }
    }
}

extension FlashWriter {
    /// Flash writes can only clear bits, so zeros work on a page that isn't erased.
    /// Until this succeeds the old firmware is untouched; afterwards it can't start.
    func destroyFirmwareTag() throws {
        try write(FlashMap.firmwareTag, [0, 0, 0, 0])
        try verify(FlashMap.firmwareTag, [0, 0, 0, 0])
    }
}
