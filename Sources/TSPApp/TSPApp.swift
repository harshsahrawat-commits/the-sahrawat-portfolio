import SwiftUI
import TSPCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        // Stop the private database cleanly.
        state?.engine.server.stop()
    }
}

@main
struct TSPApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState()

    init() {
        ModelCheckCommand.runIfAsked()
        TSPFont.register()
    }

    var body: some Scene {
        WindowGroup("The Sahrawat Portfolio") {
            RootView()
                .environmentObject(state)
                .frame(minWidth: 1100, minHeight: 720)
                .preferredColorScheme(.light)
                .task {
                    delegate.state = state
                    await state.start()
                    state.unlock()
                    #if DEBUG
                    Snapshots.runIfRequested(state)
                    #endif
                }
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Portfolio") {
                Button("Lock") { state.lock() }.keyboardShortcut("l", modifiers: [.command, .control])
                Button("Check prices and mail now") { Task { await state.runDaily(force: true) } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("History") { state.sheet = .history }.keyboardShortcut("y", modifiers: .command)
            }
        }
        Settings {
            SettingsView().environmentObject(state).frame(width: 720, height: 640).preferredColorScheme(.light)
        }
    }
}
