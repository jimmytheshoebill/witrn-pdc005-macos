import PDC005Core
import SwiftUI
import UniformTypeIdentifiers

struct EmarkPane: View {
    let model: CableModel
    @State var emark = Emark()
    @State private var loadedFrom: String?
    /// What was asked, with the exact e-marker and cable it was asked for.
    @State private var asking: (action: Action, emark: Emark, serial: String)?
    @State private var problem: String?

    enum Action { case write, erase }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $emark.name, prompt: Text("Up to 16 characters"))
                Picker("PD version", selection: $emark.isPD3) { Text("PD 2.0").tag(false); Text("PD 3.0 / 3.1").tag(true) }
                HStack {
                    Button("Open file") { open() }
                    Button("Save file") { save() }.disabled(emark.name.isEmpty)
                    Button("Reset") { emark = Emark() }
                    Spacer()
                    Button("Load from cable") { if let e = model.snapshot?.emark { emark = e } }.disabled(model.snapshot?.emark == nil)
                }
                HStack {
                    Button("Erase from cable", role: .destructive) { ask(.erase) }.disabled(model.snapshot?.emark == nil || model.busy != nil)
                    Spacer()
                    Button("Write to cable") { ask(.write) }.buttonStyle(.borderedProminent)
                        .disabled(model.snapshot == nil || model.busy != nil || emark.name.isEmpty)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The e-marker tells a charger what the cable can carry. Don't claim more than the cable is built for: the 140 W version is rated 5 A, the 170 W version 7 A.")
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                .footerStyle()
            }

            Section("Cable") {
                choice("Current", Emark.current, [1: "3 A", 2: "5 A"])
                choice("Maximum voltage", Emark.maxVoltage, [0: "20 V", 1: "30 V", 2: "40 V", 3: "50 V"])
                choice("EPR", Emark.eprCapable, [0: "Not supported", 1: "Supported"])
                choice("USB speed", Emark.usbSpeed, [0: "USB 2.0", 1: "USB 3.2 Gen 1", 2: "USB 3.2 or USB4 Gen 2", 3: "USB4 Gen 3", 4: "USB4 Gen 4"])
                choice("Length", Emark.latency, [1: "Up to 1 m", 2: "1 to 2 m", 3: "2 to 3 m", 4: "3 to 4 m", 5: "4 to 5 m", 6: "5 to 6 m", 7: "6 to 7 m", 8: "Over 7 m"])
                choice("Plug", Emark.plugType, [2: "USB-C", 3: "Captive"])
                choice("VCONN", Emark.termination, [0: "Not required", 1: "Required"])
                choice("VDO version", Emark.vdoVersion, [0: "1.0"])
                HexField("Firmware version", value: field(Emark.firmwareVersion), digits: 1)
                HexField("Hardware version", value: field(Emark.hardwareVersion), digits: 1)
            }
            Section("Identity") {
                HexField("Vendor ID", value: field(Emark.vendorID), digits: 4)
                HexField("Product ID", value: field(Emark.productID), digits: 4)
                HexField("Device version", value: field(Emark.deviceVersion), digits: 4)
                HexField("Certification ID (XID)", value: $emark.certStat, digits: 8)
                choice("Product type", Emark.productType, [0: "Not a cable", 3: "Passive cable", 4: "Active cable", 6: "VCONN-powered device"])
                choice("Connector", Emark.connectorType, [0: "Not stated (older PD)", 2: "USB-C receptacle", 3: "USB-C plug"])
                choice("Modal operation", Emark.modalOperation, [0: "Not supported", 1: "Supported"])
                choice("Can act as a USB device", Emark.asDevice, [0: "No", 1: "Yes"])
                choice("Can act as a USB host", Emark.asHost, [0: "No", 1: "Yes"])
            }
            Section("Raw values") {
                HexField("ID header", value: $emark.idHeader, digits: 8)
                HexField("Cert stat", value: $emark.certStat, digits: 8)
                HexField("Product", value: $emark.productVDO, digits: 8)
                HexField("Cable", value: $emark.cableVDO, digits: 8)
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.snapshot, initial: true) { _, s in
            guard let s, s.identity.serial != loadedFrom else { return }
            loadedFrom = s.identity.serial
            if let e = s.emark { emark = e }
        }
        .confirmationDialog(asking.map { $0.action == .erase ? "Erase the e-marker from cable \($0.serial)?" : "Write \"\($0.emark.name)\" to cable \($0.serial)?" } ?? "",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
            if a.action == .erase { Button("Erase", role: .destructive) { Task { await model.eraseEmark(on: a.serial) } } } else {
                Button("Write") { Task { await model.write(a.emark, to: a.serial) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { a in
            Text(a.action == .erase ? "The cable goes back to its built-in e-marker." : "This replaces the e-marker stored on the cable with: \(a.emark.summary).")
        }
    }

    private func ask(_ a: Action) { if let serial = model.snapshot?.identity.serial { asking = (a, emark, serial) } }

    private func field(_ f: Emark.Field) -> Binding<UInt32> { Binding(get: { emark[f] }, set: { emark[f] = $0 }) }

    /// Reserved values stay visible if a cable or file contains them.
    private func choice(_ title: String, _ f: Emark.Field, _ names: [UInt32: String]) -> some View {
        let now = emark[f]
        let values = Set(names.keys).union([now]).sorted()
        return Picker(title, selection: field(f)) { ForEach(values, id: \.self) { Text(names[$0] ?? "Reserved (\($0))").tag($0) } }
    }

    private static let type = UTType(filenameExtension: "wtemark") ?? .data

    private func open() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [Self.type]
        guard p.runModal() == .OK, let url = p.url else { return }
        do { emark = try Emark(record: [UInt8](Data(contentsOf: url))); problem = nil } catch { problem = error.localizedDescription }
    }
    private func save() {
        let p = NSSavePanel()
        p.allowedContentTypes = [Self.type]
        p.nameFieldStringValue = emark.name
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try Data(emark.record).write(to: url, options: .atomic); problem = nil } catch { problem = error.localizedDescription }
    }
}

/// Edits a number as hexadecimal. Only complete, valid input changes the value.
struct HexField: View {
    let title: String
    @Binding var value: UInt32
    let digits: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    init(_ title: String, value: Binding<UInt32>, digits: Int) { self.title = title; _value = value; self.digits = digits }

    private var shown: String { String(format: "%0\(digits)X", value) }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 3) {
                Text("0x").foregroundStyle(.secondary)
                TextField(title, text: $text).labelsHidden().textFieldStyle(.roundedBorder).focused($focused)
                    .frame(width: CGFloat(digits) * 9 + 20)
            }
            .monospaced()
        }
        .onAppear { text = shown }
        .onChange(of: value) { if !focused || UInt32(text, radix: 16) != value { text = shown } }
        .onChange(of: text) { _, t in
            let clean = String(t.uppercased().filter { $0.isASCII && $0.isHexDigit }.prefix(digits))
            if clean != t { text = clean }
            if let v = UInt32(clean, radix: 16), v != value { value = v }
        }
        .onChange(of: focused) { _, f in if !f { text = shown } }
    }
}
