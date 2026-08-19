import AppKit
import SwiftUI

/// Coordinates presenting sheets from outside SwiftUI — the status item's
/// right-click menu has no view to attach a sheet to, so it flips this flag
/// and MenuBarView presents while binding to it.
@MainActor
final class AppComms: ObservableObject {
    @Published var showSettings = false
}

/// The menu bar icon itself. Left-click toggles the popover (handled by the
/// status button); right-click pops a native menu with 设置 / 退出 APIMan.
struct MenuBarIconLabel: View {
    @ObservedObject var comms: AppComms

    var body: some View {
        Image(systemName: "key.fill")
            .background(StatusItemRightClickOverlay {
                comms.showSettings = true
            })
    }
}

struct StatusItemRightClickOverlay: NSViewRepresentable {
    var onSettings: () -> Void

    func makeNSView(context: Context) -> StatusItemRightClickView {
        let view = StatusItemRightClickView()
        view.onShowSettings = onSettings
        return view
    }

    func updateNSView(_ nsView: StatusItemRightClickView, context: Context) {
        nsView.onShowSettings = onSettings
    }
}

final class StatusItemRightClickView: NSView {
    var onShowSettings: (() -> Void)?
    // Strongly retained so the menu items' action targets outlive the menu.
    private var retainedTargets: [MenuActionTarget] = []

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        retainedTargets = []
        retainedTargets.append(add(title: "设置…", to: menu) { [weak self] in
            self?.onShowSettings?()
        })
        retainedTargets.append(add(title: "退出 APIMan", to: menu) {
            NSApplication.shared.terminate(nil)
        })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @discardableResult
    private func add(title: String, to menu: NSMenu, action: @escaping () -> Void) -> MenuActionTarget {
        let target = MenuActionTarget(action)
        let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.run),
                              keyEquivalent: title == "退出 APIMan" ? "q" : "")
        item.target = target
        menu.addItem(item)
        return target
    }
}

private final class MenuActionTarget: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}
