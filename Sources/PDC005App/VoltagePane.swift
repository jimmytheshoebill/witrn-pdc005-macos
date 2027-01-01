import PDC005Core
import SwiftUI

struct VoltagePane: View {
    let model: CableModel
    @State var form = VoltageForm()
    @State private var loadedFrom: String?
    /// The setting and the cable it was confirmed for.
    @State private var confirming: (setting: VoltageSetting, serial: String)?
    @State private var confirmingBatch: VoltageSetting?

    private var setting: VoltageSetting? { try? form.setting.get() }
    private var problem: String? { if case .failure(let e) = form.setting { return e.localizedDescription } else { return nil } }
    private var locked: Bool { model.batch != nil || model.busy != nil }

    var body: some View {
        Form {
            Section {
                Picker("Mode", selection: $form.mode) {
                    Text("Fixed voltage").tag(VoltageSetting.Mode.fixed)
                    Text("Fixed voltage and current").tag(VoltageSetting.Mode.fixedWithCurrent)
                    Text("Any voltage").tag(VoltageSetting.Mode.custom)
                    Text("Any voltage and current").tag(VoltageSetting.Mode.customWithCurrent)
                }
                if form.mode.isFixed {
                    Picker("Voltage", selection: $form.fixedMV) {
                        ForEach(VoltageSetting.fixedChoices, id: \.self) { Text(VoltageSetting.volts($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } else {
                    amount("Voltage", $form.voltText, form.voltUnit, ["V", "mV"]) { form.setVoltUnit($0) }
                }
                if form.mode.hasCurrent { amount("Current", $form.ampText, form.ampUnit, ["A", "mA"]) { form.setAmpUnit($0) } }
                if form.eprForced { LabeledContent("EPR", value: "On, needed above 20 V") } else { Toggle("EPR", isOn: $form.epr) }
                if form.emarkForced { LabeledContent("Virtual e-marker", value: form.eprOn ? "On, needed for EPR" : "On, needed above 3 A") } else {
                    Toggle("Virtual e-marker", isOn: $form.emark)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(form.mode.isFixed
                         ? "Uses only the charger's fixed modes."
                         : "Uses the most powerful fixed, PPS or AVS mode that can give this voltage.")
                    Text("If the charger has no match, you get 5 V." + (form.mode.hasCurrent ? " Modes that offer less than this current don't count as a match." : "")
                         + (form.mode.isFixed ? "" : " Some modes round down to 0.1 V."))
                    Text("Keep the cable's other end empty while it's connected to this Mac.")
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                .footerStyle()
            }
            .disabled(locked)

            Section {
                HStack {
                    Button("Load from cable") { if let v = model.snapshot?.voltage { form = VoltageForm(v) } }
                        .disabled(model.snapshot?.voltage == nil || locked)
                    Spacer()
                    Button("Write to cable") {
                        guard let s = setting, let serial = model.snapshot?.identity.serial else { return }
                        if s.needsConfirmation { confirming = (s, serial) } else { Task { await model.write(s, to: serial) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(setting == nil || model.snapshot == nil || locked)
                }
            }

            if model.batch == nil {
                Section("Batch") {
                    HStack {
                        Text("Write this setting to each cable as you plug it in.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Start batch") { confirmingBatch = setting }.disabled(setting == nil || locked)
                    }
                }
            }
            LogView(model: model)
        }
        .formStyle(.grouped)
        .onChange(of: model.snapshot, initial: true) { _, s in
            // Show a newly connected cable's own setting once; never overwrite typing later.
            guard let s, s.identity.serial != loadedFrom else { return }
            loadedFrom = s.identity.serial
            if model.batch == nil { form = s.voltage.map(VoltageForm.init) ?? VoltageForm() }
        }
        .confirmationDialog(confirming.map { "Set cable \($0.serial) to \(VoltageSetting.volts($0.setting.millivolts))?" } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { c in
            Button("Set to \(VoltageSetting.volts(c.setting.millivolts))", role: .destructive) { Task { await model.write(c.setting, to: c.serial) } }
            Button("Cancel", role: .cancel) {}
        } message: { c in Text(c.setting.warning ?? "") }
        .confirmationDialog(confirmingBatch.map { "Set every cable you plug in to \(VoltageSetting.volts($0.millivolts))?" } ?? "",
                            isPresented: Binding(get: { confirmingBatch != nil }, set: { if !$0 { confirmingBatch = nil } }), presenting: confirmingBatch) { s in
            Button("Start batch at \(VoltageSetting.volts(s.millivolts))", role: .destructive) { model.startBatch(s) }
            Button("Cancel", role: .cancel) {}
        } message: { s in
            Text((s.warning.map { $0 + " " } ?? "") + (model.snapshot.map { "Cable \($0.identity.serial), connected now, is changed first. " } ?? "")
                 + "Each cable is changed without asking again, until you stop the batch or close the window.")
        }
    }

    private func amount(_ title: String, _ text: Binding<String>, _ unit: VoltageForm.Unit, _ names: [String],
                        set: @escaping (VoltageForm.Unit) -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                TextField(title, text: text).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                Picker("Unit", selection: Binding(get: { unit }, set: set)) {
                    Text(names[0]).tag(VoltageForm.Unit.whole)
                    Text(names[1]).tag(VoltageForm.Unit.milli)
                }
                .labelsHidden().fixedSize()
            }
        }
    }
}

struct ChargerPane: View {
    let model: CableModel
    var body: some View {
        Form {
            if let caps = model.snapshot?.caps {
                Section("Standard range, up to 20 V") { rows(caps.spr, from: 1) }
                if !caps.epr.isEmpty { Section("EPR, above 20 V") { rows(caps.epr, from: caps.spr.count + 1) } }
                Section {} footer: {
                    Text("Recorded the last time this cable was plugged into a charger. To read another charger, plug the cable into it, then back into this Mac.")
                        .footerStyle()
                }
            } else {
                Section {
                    Text(model.snapshot == nil ? "Connect a cable to see the last charger it was plugged into."
                         : "This cable hasn't recorded a charger yet. Plug it into one, then back into this Mac.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
    private func rows(_ modes: [PowerMode], from start: Int) -> some View {
        ForEach(Array(modes.enumerated()), id: \.offset) { i, m in
            LabeledContent { Text(m.detail).monospacedDigit().foregroundStyle(.primary).textSelection(.enabled) } label: {
                HStack(spacing: 10) { Text("\(start + i)").foregroundStyle(.secondary).monospacedDigit(); Text(m.name) }
            }
        }
    }
}
