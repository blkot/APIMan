import AppKit
import SwiftUI

/// Bridges opening the main window from places outside the SwiftUI view tree
/// (the status item's AppKit right-click menu). The action is captured from
/// the menu bar icon's label view, which is instantiated at launch.
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    var openWindow: OpenWindowAction?
    func openMain() { openWindow?(id: "main") }
}

/// The menu bar icon itself. Left-click toggles the popover (handled by the
/// status button); right-click pops a native menu with 设置 / 退出 APIMan.
/// On first launch it also opens the main window so the user can connect.
struct MenuBarIconLabel: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: "key.fill")
            .background(StatusItemRightClickOverlay {
                WindowOpener.shared.openMain()
            })
            .onAppear {
                WindowOpener.shared.openWindow = openWindow
                if UserDefaults.standard.bool(forKey: "didShowMain") == false {
                    UserDefaults.standard.set(true, forKey: "didShowMain")
                    DispatchQueue.main.async {
                        openWindow(id: "main")
                    }
                }
            }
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
