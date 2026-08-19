import AppKit
import SwiftUI

@main
struct APIManApp: App {
    @StateObject private var vault = VaultModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(vault)
        } label: {
            MenuBarIconLabel()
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

        // Conventional window for connection & settings (server, token,
        // master password, backup). The menu bar only shows keys after this
        // has been completed once.
        Window("APIMan", id: "main") {
            MainWindowView()
                .environmentObject(vault)
        }
        .defaultSize(width: 440, height: 560)
    }
}
