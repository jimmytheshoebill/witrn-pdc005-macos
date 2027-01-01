#if DEBUG
import AppKit
import PDC005Core
import SwiftUI

/// Draws each pane to a PNG with sample data. Never touches a cable.
@MainActor enum Snapshots {
    static func render(to folder: URL) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func bytes(_ s: String) -> [UInt8] { stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! } }
        let caps = SourceCaps(record: bytes("785634122c91810a2cd102002cb10400f4410600f4d107e06421a4c100000000f4c108008c9630d2000000000000000006029b"))
        let id = CableIdentity(serial: "123456", firmwareVersion: 0x11, firmwareValid: true, lockedByVendor: false)
        let set = StoredVoltage(record: try! VoltageSetting(mode: .customWithCurrent, millivolts: 24000, milliamps: 5000, epr: true, emark: true).record)
        let full = Snapshot(identity: id, voltage: set, emark: Emark(), caps: caps)

        func shot(_ name: String, dark: Bool = false, _ model: CableModel, _ pane: Pane) {
            let v = NSHostingView(rootView: MainView(model: model, pane: pane).frame(width: 660, height: 760))
            let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 660, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.contentView = v
            w.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
            w.orderOut(nil)
        }
        let a = CableModel(); a.showSample(full)
        shot("voltage", a, .voltage); shot("charger", a, .charger); shot("emark", dark: true, a, .emark)
        let b = CableModel(); b.showSample(Snapshot(identity: id, voltage: nil, emark: nil, caps: nil), step: .write, progress: 0.6)
        shot("firmware", b, .firmware)
        let c = CableModel(); c.showSample(full, batch: try! VoltageSetting(mode: .custom, millivolts: 24000, epr: true, emark: true))
        shot("batch", c, .charger); shot("batch-voltage", c, .voltage)
        shot("empty", CableModel(), .voltage)
    }
}
#endif
