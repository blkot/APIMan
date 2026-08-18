import SwiftUI

@main
struct APIManApp: App {
    @StateObject private var vault = VaultModel()

    var body: some Scene {
        MenuBarExtra("APIMan", systemImage: "key.fill") {
            MenuBarView()
                .environmentObject(vault)
        }
        .menuBarExtraStyle(.window)
    }
}
