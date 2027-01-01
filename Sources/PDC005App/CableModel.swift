import Foundation
import Observation
import PDC005Core

struct Snapshot: Equatable, Sendable {
    var identity: CableIdentity
    var voltage: StoredVoltage?
    var emark: Emark?
    var caps: SourceCaps?
}

struct LogLine: Identifiable, Equatable {
    let id = UUID()
    let time = Date()
    let text: String
    let isError: Bool
}

@MainActor @Observable
final class CableModel {
    enum Connection: Equatable {
        case none
        case several(Int)
        case reading
        case ready(Snapshot)
        case failed(String)
    }

    private(set) var connection = Connection.none
    /// Set while the app is talking to the cable.
    private(set) var busy: String?
    private(set) var updateStep: UpdateStep?
    private(set) var updateProgress = 0.0
    private(set) var log: [LogLine] = []
    private(set) var batch: VoltageSetting?
    private(set) var batchDone: [String] = []

    private let queue = DispatchQueue(label: "pdc005.cable", qos: .userInitiated)
    private var seen: Set<UInt64> = []
    /// A batch was started, and the connected cable hasn't been handled for it yet.
    private var batchPending = false
    private var watcher: Task<Void, Never>?

    static let backupFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("witrn-pdc005/backup")

    var snapshot: Snapshot? { if case .ready(let s) = connection { return s } else { return nil } }

    func start() {
        guard watcher == nil else { return }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkConnection()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func checkConnection() async {
        guard busy == nil, !quitting else { return }
        let now = IOKitTransport.connectedIDs()
        guard now != seen || batchPending else { return }
        seen = now
        switch now.count {
        case 0:
            connection = .none
            batchPending = false
        case 1:
            connection = .reading
            // On plug-in the firmware appears first and then hands over to the
            // bootloader, which connects again. Wait until that has settled.
            try? await Task.sleep(for: .milliseconds(900))
            while busy != nil { try? await Task.sleep(for: .milliseconds(50)) }
            guard !quitting else { return }
            guard IOKitTransport.connectedIDs() == now else { seen = []; return }
            batchPending = false
            if let batch { await writeBatch(batch) } else { await refresh() }
        default:
            connection = .several(now.count)
            batchPending = false
        }
    }

    // MARK: Talking to the cable

    private func talk<T: Sendable>(_ label: String, _ work: @escaping @Sendable (CableSession) throws -> T) async throws -> T {
        guard busy == nil, !quitting else { throw CableError.sessionBroken }
        busy = label
        defer { busy = nil }
        return try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try CableSession.withCable(work) }) }
        }
    }

    nonisolated private static func read(_ s: CableSession) throws -> Snapshot {
        Snapshot(identity: try s.identity(), voltage: try s.storedVoltage(), emark: try s.storedEmark(), caps: try s.sourceCaps())
    }

    func refresh() async {
        guard !quitting else { return }
        do { connection = .ready(try await talk("Reading the cable") { try Self.read($0) }) } catch {
            connection = .failed(error.localizedDescription)
        }
    }

    /// Runs a change on the confirmed cable, then shows what the cable holds. That last
    /// read is separate, so its failure can't be mistaken for a failed change.
    private func change(_ serial: String, _ label: String, done: String, _ work: @escaping @Sendable (CableSession) throws -> Void) async -> Bool {
        var ok = true
        do {
            try await talk(label) { s in
                try s.requireCable(serial: serial)
                try work(s)
            }
            note("Cable \(serial): \(done)")
        } catch {
            note("Cable \(serial): \(error.localizedDescription)", isError: true)
            ok = false
        }
        await refresh()
        return ok
    }

    func write(_ v: VoltageSetting, to serial: String) async -> Bool {
        await change(serial, "Writing the voltage", done: "set to \(v.summary), read back") { try $0.setVoltage(v) }
    }
    func write(_ e: Emark, to serial: String) async -> Bool {
        await change(serial, "Writing the e-marker", done: "e-marker \"\(e.name)\" written, read back") { try $0.writeEmark(e) }
    }
    func eraseEmark(on serial: String) async -> Bool {
        await change(serial, "Erasing the e-marker", done: "e-marker erased") { try $0.eraseEmark() }
    }

    func saveBackup() async {
        let folder = Self.backupFolder
        do {
            let url = try await talk("Backing up the cable") { try $0.saveBackup(to: folder).url }
            note("Backup saved: \(url.path)")
        } catch { note("Backup failed: \(error.localizedDescription)", isError: true) }
    }

    func update(_ file: FirmwareFile, allowUnknownFile: Bool, on serial: String) async -> Bool {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Updating cable firmware")
        defer { ProcessInfo.processInfo.endActivity(activity); updateStep = nil }
        // Set right away, so quitting is refused from the first moment.
        updateStep = .backup
        updateProgress = 0
        note(UpdateStep.backup.rawValue)
        let folder = Self.backupFolder
        let report: @Sendable (UpdateStep, Double) -> Void = { [weak self] step, part in
            Task { @MainActor in self?.show(step, part) }
        }
        var ok = true
        do {
            let result = try await talk("Updating the firmware") { s in
                try s.requireCable(serial: serial)
                return try s.updateFirmware(file, backupFolder: folder, allowUnknownFile: allowUnknownFile, progress: report)
            }
            note("Cable \(serial): firmware \(CableIdentity.text(result.version)) installed, every byte verified. Replug the cable to start it. Backup: \(result.backup.path)")
        } catch {
            note("Cable \(serial): update stopped. \(error.localizedDescription) Don't unplug the cable. Run the update again; replug only if that fails too.", isError: true)
            ok = false
        }
        updateStep = nil
        await refresh()
        return ok
    }

    private func show(_ step: UpdateStep, _ part: Double) {
        guard busy != nil else { return }
        if step != updateStep { note(step.rawValue) }
        updateStep = step
        updateProgress = part
    }

    // MARK: Batch

    /// Only the connection watcher writes, so a cable can't be handled twice.
    func startBatch(_ v: VoltageSetting) {
        batch = v
        batchDone = []
        batchPending = true
        note("Batch started: \(v.summary)")
    }

    func stopBatch() {
        guard batch != nil else { return }
        batch = nil
        batchPending = false
        note("Batch stopped after \(batchDone.count) cable\(batchDone.count == 1 ? "" : "s")")
    }

    private func writeBatch(_ v: VoltageSetting) async {
        var name = "the connected cable"
        do {
            let serial = try await talk("Reading the cable") { try $0.identity().serial }
            name = "cable \(serial)"
            guard batch == v else { await refresh(); return }   // stopped in the meantime
            try await talk("Writing the voltage") { s in
                try s.requireCable(serial: serial)
                try s.setVoltage(v)
            }
            if !batchDone.contains(serial) { batchDone.append(serial) }
            note("Cable \(serial): set to \(v.summary). Unplug it and plug in the next one.")
        } catch {
            batch = nil
            note("Batch stopped at \(name): \(error.localizedDescription)", isError: true)
        }
        await refresh()
    }

    // MARK: Quitting

    private var quitting = false

    /// Ends the batch and takes no new work. Calls back when the cable is idle.
    func prepareToQuit(_ ready: @escaping @MainActor () -> Void) {
        stopBatch()
        quitting = true
        Task {
            while busy != nil { try? await Task.sleep(for: .milliseconds(50)) }
            ready()
        }
    }

    func note(_ text: String, isError: Bool = false) { log.append(LogLine(text: text, isError: isError)) }

    #if DEBUG
    /// Sample content for checking the layout without a cable.
    func showSample(_ s: Snapshot, step: UpdateStep? = nil, progress: Double = 0, batch: VoltageSetting? = nil) {
        self.batch = batch
        if batch != nil { batchDone = [s.identity.serial] }
        connection = .ready(s)
        updateStep = step
        updateProgress = progress
        if step != nil { busy = "Updating the firmware"; note("Backing up the cable"); note(step!.rawValue) }
    }
    #endif
}
