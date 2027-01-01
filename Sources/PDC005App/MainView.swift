import PDC005Core
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case voltage = "Voltage", charger = "Charger", emark = "E-marker", firmware = "Firmware"
    var id: Self { self }
}

struct MainView: View {
    let model: CableModel
    @State var pane = Pane.voltage

    var body: some View {
        VStack(spacing: 0) {
            CableHeader(model: model)
            if let b = model.batch { BatchBanner(model: model, setting: b) }
            Picker("Section", selection: $pane) { ForEach(Pane.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.vertical, 14)
            // All panes stay alive, so switching doesn't lose what was typed.
            ZStack(alignment: .top) {
                VoltagePane(model: model).shown(pane == .voltage)
                ChargerPane(model: model).shown(pane == .charger)
                EmarkPane(model: model).shown(pane == .emark)
                FirmwarePane(model: model).shown(pane == .firmware)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minWidth: 600, minHeight: 640)
        .background(.windowBackground)
        .background(CloseButton(enabled: model.updateStep == nil))
    }
}

/// Keeps the window open during a firmware update, so its progress stays visible.
struct CloseButton: NSViewRepresentable {
    let enabled: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        if enabled { v.window?.styleMask.insert(.closable) } else { v.window?.styleMask.remove(.closable) }
    }
}

private extension View {
    func shown(_ yes: Bool) -> some View { disabled(!yes).opacity(yes ? 1 : 0).allowsHitTesting(yes).accessibilityHidden(!yes) }
}

extension View {
    func footerStyle() -> some View {
        font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the connected cable is and which voltage it will ask for.
struct CableHeader: View {
    let model: CableModel

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            content
            Spacer(minLength: 0)
            if model.busy != nil { ProgressView().controlSize(.small) }
            Button("Read again", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                .labelStyle(.iconOnly).help("Read the cable again")
                .disabled(model.busy != nil || model.connection == .none)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(minHeight: 92)
        .background(.quaternary.opacity(0.5))
    }

    @ViewBuilder private var content: some View {
        switch model.connection {
        case .none:
            message("cable.connector", "Plug in a PDC005", "Connect the cable's USB-C end to this Mac.")
        case .several(let n):
            message("exclamationmark.triangle", "\(n) cables connected", "Connect only one, so the right one gets changed.")
        case .reading:
            message("cable.connector", "Reading the cable", "This takes a second.")
        case .failed(let why):
            message("exclamationmark.triangle", "Couldn't read the cable", why)
        case .ready(let s):
            Text(VoltageSetting.volts(s.voltage?.millivolts ?? 5000))
                .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle((s.voltage?.millivolts ?? 5000) > VoltageSetting.fallback ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            VStack(alignment: .leading, spacing: 2) {
                Text("Cable \(s.identity.serial)").font(.headline)
                Text(s.voltage?.summary ?? "No voltage set, so it uses 5 V").foregroundStyle(.secondary)
                Text("Firmware \(s.identity.versionText)" + (s.identity.firmwareValid ? "" : ", incomplete: run an update"))
                    .foregroundStyle(s.identity.firmwareValid ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                if s.identity.lockedByVendor { Text("WITRN's lock marker is set on this cable").foregroundStyle(.red) }
            }
            .font(.callout)
        }
    }

    private func message(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Visible on every pane, because replugging a cable changes it while a batch is on.
struct BatchBanner: View {
    let model: CableModel
    let setting: VoltageSetting
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Batch is on: every cable you plug in is set to \(VoltageSetting.volts(setting.millivolts))").fontWeight(.medium)
                Text("\(model.batchDone.count) done" + (model.batchDone.isEmpty ? "" : ": " + model.batchDone.joined(separator: ", ")))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Stop batch") { model.stopBatch() }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.orange.opacity(0.15))
    }
}

struct LogView: View {
    let model: CableModel
    var body: some View {
        if !model.log.isEmpty {
            Section("Log") {
                ForEach(model.log.suffix(40).reversed()) { l in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(l.time, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                        Text(l.text).foregroundStyle(l.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.primary)).textSelection(.enabled)
                    }
                    .font(.callout)
                }
            }
        }
    }
}
