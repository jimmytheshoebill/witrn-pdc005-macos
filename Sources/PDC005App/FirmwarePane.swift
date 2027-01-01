import PDC005Core
import SwiftUI
import UniformTypeIdentifiers

struct FirmwarePane: View {
    let model: CableModel
    @State var file: FirmwareFile?
    @State var fileName = ""
    @State private var problem: String?
    /// The file and the cable the update was asked for.
    @State private var confirming: (file: FirmwareFile, serial: String)?
    @State private var trusted = false

    var body: some View {
        Form {
            Section {
                LabeledContent("On the cable", value: model.snapshot?.identity.versionText ?? "No cable")
                LabeledContent("File") {
                    HStack {
                        Text(file == nil ? "None" : fileName).lineLimit(1).truncationMode(.middle)
                        Button("Choose") { choose() }.disabled(model.busy != nil)
                    }
                }
                if let file {
                    LabeledContent("Version", value: "\(file.versionText), \(file.date)")
                    LabeledContent("Source") {
                        Text(file.knownAs ?? "Not one of WITRN's files that this app knows")
                            .foregroundStyle(file.knownAs == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    }
                    if file.knownAs == nil {
                        Toggle("I trust this file. Firmware that doesn't run can ruin the cable for good.", isOn: $trusted)
                    }
                }
                HStack {
                    Button("Save a backup") { Task { await model.saveBackup() } }.disabled(model.snapshot == nil || model.busy != nil)
                    Spacer()
                    Button("Update") { if let file, let serial = model.snapshot?.identity.serial { confirming = (file, serial) } }.buttonStyle(.borderedProminent)
                        .disabled(file == nil || (file?.knownAs == nil && !trusted) || model.snapshot == nil || model.busy != nil)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Firmware files end in .dc5. A full backup is saved before anything is erased.")
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                .footerStyle()
            }
            if let step = model.updateStep {
                Section("Keep the cable plugged in") {
                    ProgressView(value: model.updateProgress) { Text(step.rawValue) } currentValueLabel: {
                        Text("Step \(UpdateStep.allCases.firstIndex(of: step)! + 1) of \(UpdateStep.allCases.count)")
                    }
                }
            }
            LogView(model: model)
        }
        .formStyle(.grouped)
        .dropDestination(for: URL.self) { urls, _ in
            guard model.busy == nil, let u = urls.first else { return false }
            load(u)
            return true
        }
        .confirmationDialog(confirming.map { "Update cable \($0.serial) to \($0.file.versionText)?" } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { c in
            Button("Update") { Task { await model.update(c.file, allowUnknownFile: c.file.knownAs == nil && trusted, on: c.serial) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Keep the cable plugged in until it's done. If it stops partway, don't unplug it: run the update again, and replug only if that fails too.")
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "dc5") ?? .data]
        if p.runModal() == .OK, let u = p.url { load(u) }
    }
    private func load(_ url: URL) {
        trusted = false
        do { file = try FirmwareFile(contentsOf: url); fileName = url.lastPathComponent; problem = nil } catch {
            file = nil
            problem = error.localizedDescription
        }
    }
}
