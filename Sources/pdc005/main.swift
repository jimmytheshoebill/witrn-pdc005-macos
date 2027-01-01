import Foundation
import PDC005Core

let usage = """
pdc005: set up WITRN PDC005 cables. Connect the cable's USB-C end to this Mac
first, and keep its other end empty.

  pdc005 info                     serial, firmware, voltage, e-marker, last charger
  pdc005 voltage                  show the stored voltage setting
  pdc005 voltage set <volts> [--amps <A>] [--fixed] [--epr] [--emark]
                                  e.g. voltage set 8.4    voltage set 20 --fixed --epr --emark
                                  --amps skips charger modes that offer less current
  pdc005 emark                    show the virtual e-marker
  pdc005 emark save <file>        save it as a .wtemark file
  pdc005 emark write <file>       write a .wtemark file to the cable
  pdc005 emark erase              go back to the built-in e-marker
  pdc005 backup [folder]          save the whole flash
  pdc005 firmware check <file>    check a .dc5 file without touching the cable
  pdc005 firmware update <file>   back up, update and verify
                                  (--allow-unknown-file for files WITRN didn't publish)
  pdc005 flash-test               check erasing and writing on this cable; keeps its settings
  pdc005 reboot                   restart the cable and check that its firmware starts

With no matching charger mode the cable gives 5 V. Some modes round down to 0.1 V.
Changes ask for confirmation. --yes skips the question, except that any voltage
other than 5 V needs --volts-confirmed <volts> instead.
"""

struct Stop: Error { let message: String }

var args = Array(CommandLine.arguments.dropFirst())

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) throws -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { throw Stop(message: "\(name) needs a value") }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
func noMoreArguments() throws {
    if let extra = args.first { throw Stop(message: "Unknown argument: \(extra)") }
}
func argument(_ what: String) throws -> String {
    guard !args.isEmpty, !args[0].hasPrefix("--") else { throw Stop(message: "Missing \(what)") }
    return args.removeFirst()
}

func milli(_ text: String, _ what: String) throws -> Int {
    guard let m = UserInput.milli(fromUnits: text) else { throw Stop(message: "Not a valid \(what): \(text). Use a number such as 8.4.") }
    return m
}

func ask(_ question: String, expecting answer: String) throws {
    print("\(question) Type \(answer) to go on: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == answer.lowercased() else {
        throw Stop(message: "Cancelled. Nothing was changed.")
    }
}

/// A write must finish and report, even if someone presses Ctrl-C.
func ignoreSignals() { for s in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { signal(s, SIG_IGN) } }

let supportFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("witrn-pdc005/backup")

func run() throws {
    let yes = flag("--yes")
    guard !args.isEmpty, !flag("--help"), !flag("-h") else { print(usage); return }
    switch args.removeFirst() {
    case "info":
        try noMoreArguments()
        try CableSession.withCable { s in
            let id = try s.identity()
            print("Cable      PDC005, serial \(id.serial)")
            print("Firmware   \(id.versionText)\(id.firmwareValid ? "" : " (incomplete: run a firmware update)")")
            if id.lockedByVendor { print("Warning    WITRN's lock marker is set on this cable") }
            print("Voltage    \(try s.storedVoltage()?.summary ?? "not set (uses 5 V)")")
            print("E-marker   \(try s.storedEmark()?.summary ?? "not set (uses the built-in one)")")
            printCaps(try s.sourceCaps())
        }

    case "voltage":
        if args.first == "set" {
            args.removeFirst()
            let fixed = flag("--fixed"), epr = flag("--epr"), emark = flag("--emark")
            let amps = try option("--amps").map { try milli($0, "current") }
            let confirmed = try option("--volts-confirmed").map { try milli($0, "voltage") }
            let mv = try milli(try argument("voltage"), "voltage")
            try noMoreArguments()
            let mode: VoltageSetting.Mode = fixed ? (amps == nil ? .fixed : .fixedWithCurrent) : (amps == nil ? .custom : .customWithCurrent)
            let s = try VoltageSetting(mode: mode, millivolts: mv, milliamps: amps ?? 0, epr: epr, emark: emark)
            let serial = try CableSession.withCable { c in
                let serial = try c.identity().serial
                print("Cable      serial \(serial)")
                print("Now        \(try c.storedVoltage()?.summary ?? "not set (uses 5 V)")")
                print("New        \(s.summary)")
                return serial
            }
            if let warning = s.warning {
                print("Warning    \(warning)")
                if confirmed != mv { try ask("Write this setting?", expecting: VoltageSetting.volts(mv).replacingOccurrences(of: " ", with: "")) }
            } else if !yes { try ask("Write this setting?", expecting: "yes") }
            ignoreSignals()
            let stored = try CableSession.withCable { try $0.requireCable(serial: serial); return try $0.setVoltage(s) }
            print("Written and read back: \(stored.summary)")
        } else {
            try noMoreArguments()
            print(try CableSession.withCable { try $0.storedVoltage() }?.summary ?? "Not set. The cable uses 5 V.")
        }

    case "emark":
        let action = args.isEmpty ? "show" : args.removeFirst()
        switch action {
        case "show":
            try noMoreArguments()
            print(try CableSession.withCable { try $0.storedEmark() }?.summary ?? "Not set. The cable uses its built-in e-marker.")
        case "save":
            let url = URL(fileURLWithPath: try argument("file"))
            try noMoreArguments()
            guard let e = try CableSession.withCable({ try $0.storedEmark() }) else { throw Stop(message: "No e-marker is stored on the cable.") }
            try Data(e.record).write(to: url, options: .withoutOverwriting)
            print("Saved \(url.path)")
        case "write":
            let url = URL(fileURLWithPath: try argument("file"))
            try noMoreArguments()
            let e = try Emark(record: [UInt8](Data(contentsOf: url)))
            let serial = try CableSession.withCable { try $0.identity().serial }
            print("Cable      serial \(serial)\nNew        \(e.summary)\nNote       Chargers will trust this rating. Don't claim more than the cable can carry.")
            if !yes { try ask("Write this e-marker?", expecting: "yes") }
            ignoreSignals()
            try CableSession.withCable { try $0.requireCable(serial: serial); try $0.writeEmark(e) }
            print("Written and read back.")
        case "erase":
            try noMoreArguments()
            let serial = try CableSession.withCable { try $0.identity().serial }
            if !yes { try ask("Erase the e-marker stored on cable \(serial)?", expecting: "yes") }
            ignoreSignals()
            try CableSession.withCable { try $0.requireCable(serial: serial); try $0.eraseEmark() }
            print("Erased. The cable uses its built-in e-marker.")
        default: throw Stop(message: "Unknown e-marker command: \(action)")
        }

    case "backup":
        let folder = args.isEmpty ? supportFolder : URL(fileURLWithPath: args.removeFirst())
        try noMoreArguments()
        print("Saved \(try CableSession.withCable { try $0.saveBackup(to: folder) }.url.path)")

    case "firmware":
        let allowUnknown = flag("--allow-unknown-file")
        let action = try argument("check or update")
        let file = try FirmwareFile(contentsOf: URL(fileURLWithPath: try argument("file")))
        try noMoreArguments()
        print("File       firmware \(file.versionText), \(file.date), \(file.image.count) bytes")
        print("Source     \(file.knownAs ?? "not one of WITRN's published files that this program knows")")
        if action == "check" { return }
        guard action == "update" else { throw Stop(message: "Unknown firmware command: \(action)") }
        if file.knownAs == nil, !allowUnknown { throw CableError.unknownFirmware }
        let id = try CableSession.withCable { try $0.identity() }
        print("Cable      serial \(id.serial), firmware \(id.versionText)")
        if !yes { try ask("Update this cable? Keep it plugged in until it's done.", expecting: "yes") }
        ignoreSignals()
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Updating cable firmware")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var shown = ""
        do {
            let r = try CableSession.withCable { s in
                try s.requireCable(serial: id.serial)
                return try s.updateFirmware(file, backupFolder: supportFolder, allowUnknownFile: allowUnknown) { step, part in
                    let line = "\(step.rawValue)... \(Int(part * 100))%"
                    if line != shown, part == 0 || part == 1 { print(line) }
                    shown = line
                }
            }
            print("Done: firmware \(CableIdentity.text(r.version)), every byte verified.\nBackup: \(r.backup.path)\nTo start the new firmware, run pdc005 reboot or replug the cable.")
        } catch {
            print("The update stopped. Don't unplug the cable. Run the same command again; replug only if that fails too.")
            throw error
        }

    case "flash-test":
        try noMoreArguments()
        ignoreSignals()
        try CableSession.withCable { try $0.testFlash() }
        print("Passed: erase, write, read back and overwrite all work on this cable.")

    case "reboot":
        try noMoreArguments()
        let before = IOKitTransport.connectedIDs()
        let serial = try CableSession.withCable { s in
            let serial = try s.identity().serial
            for _ in 0..<30 where try !s.firmwareStartsNext() { usleep(100_000) }
            guard try s.firmwareStartsNext() else { throw Stop(message: "The cable isn't ready to start its firmware. Replug it and try again.") }
            try s.reboot()
            return serial
        }
        print("Restarting cable \(serial).")
        switch RestartOutcome.watch(before: before) {
        case .firmwareStarted: break
        case .bootloaderOnly:
            throw Stop(message: "Only the cable's USB update mode came back, so its firmware may not be starting. Don't unplug the cable. Install the firmware again, then repeat this check.")
        case .notBack: throw Stop(message: "The cable didn't come back. Replug it, then run pdc005 info.")
        case .neverLeft: throw Stop(message: "The cable didn't restart. Replug it, then run pdc005 info.")
        }
        // The bootloader needs a moment after connecting, and the app may be reading the cable.
        var id: CableIdentity?
        for attempt in 1...10 where id == nil {
            usleep(300_000)
            do { id = try CableSession.withCable { s in try s.requireCable(serial: serial); return try s.identity() } } catch { if attempt == 10 { throw error } }
        }
        print("Cable \(serial) is back. Firmware \(id!.versionText) started.")

    default: throw Stop(message: "Unknown command.\n\n" + usage)
    }
}

func printCaps(_ caps: SourceCaps?) {
    guard let caps else { print("Charger    none recorded yet"); return }
    print("Charger    last one plugged in offered:")
    for (i, m) in (caps.spr + caps.epr).enumerated() {
        print("           \(i + 1). \(m.name.padding(toLength: 9, withPad: " ", startingAt: 0))\(m.detail)\(i >= caps.spr.count ? "  (EPR)" : "")")
    }
}

do { try run() } catch let s as Stop {
    FileHandle.standardError.write(Data((s.message + "\n").utf8)); exit(2)
} catch {
    FileHandle.standardError.write(Data(("Error: " + error.localizedDescription + "\n").utf8)); exit(1)
}
