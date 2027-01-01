import AppKit
import PDC005Core
import SwiftUI

@main
struct PDC005App: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--snapshots"), i + 1 < CommandLine.arguments.count {
            Snapshots.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            exit(0)
        }
        #endif
    }

    var body: some Scene {
        Window("PDC005", id: "main") {
            MainView(model: delegate.model)
                .onAppear { delegate.model.start() }
                .onDisappear { delegate.model.stopBatch() }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 660, height: 720)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor let model = CableModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Closing the window or quitting always ends a batch: it must never run unseen.
    /// A write in progress is allowed to finish first. Don't call NSApp.terminate from a
    /// Task or a main-queue block: with .terminateLater that would hang while busy.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let step = model.updateStep {
            let a = NSAlert()
            a.messageText = "The firmware update isn't finished"
            a.informativeText = "\(step.rawValue). Keep the cable plugged in and quit when it's done. It takes about half a minute."
            a.runModal()
            return .terminateCancel
        }
        let wasBusy = model.busy != nil
        model.prepareToQuit { if wasBusy { sender.reply(toApplicationShouldTerminate: true) } }
        return wasBusy ? .terminateLater : .terminateNow
    }
}
