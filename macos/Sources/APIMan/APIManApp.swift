import AppKit
import SwiftUI

@main
struct APIManApp: App {
    @StateObject private var vault = VaultModel()
    @StateObject private var comms = AppComms()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(vault)
                .environmentObject(comms)
        } label: {
            MenuBarIconLabel(comms: comms)
        }
        .menuBarExtraStyle(.window)
        // LSUIElement apps have no menu bar, so add an explicit Quit (⌘Q); a
        // power button in the popover footer is the discoverable exit point.
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("退出 APIMan") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        }
    }
}
