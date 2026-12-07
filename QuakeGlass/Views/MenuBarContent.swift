import SwiftUI
import AppKit

/// 主窗口的标识。
enum AppWindow {
    static let mainID = "main"
}

/// 菜单栏图标点开后的菜单：最新的几次地震和常用操作。
struct MenuBarContent: View {
    @Environment(QuakeStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(store.statusLine)

        if !store.pendingAlerts.isEmpty {
            Divider()
            ForEach(store.pendingAlerts.prefix(3)) { quake in
                Button("【重要】\(title(for: quake))") {
                    store.selectedID = quake.id
                    store.acknowledgeAllAlerts()
                    showMainWindow()
                }
            }
        }

        Divider()

        if store.quakes.isEmpty {
            Text("暂无数据")
        } else {
            ForEach(store.quakes.prefix(8)) { quake in
                Button(title(for: quake)) {
                    store.selectedID = quake.id
                    showMainWindow()
                }
            }
        }

        Divider()

        Button("打开主窗口") {
            showMainWindow()
        }
        Button("立即刷新") {
            Task { await store.refresh(force: true) }
        }
        Button("设置…") {
            NSApplication.shared.activate()
            openSettings()
        }

        Divider()

        Button("退出震迹") {
            NSApplication.shared.terminate(nil)
        }
    }

    private func title(for quake: Earthquake) -> String {
        "\(Fmt.magnitude(quake.magnitude)) 级  \(quake.place)  ·  \(Fmt.shortTime.string(from: quake.time))"
    }

    /// 把主窗口带到最前；如果已经被关掉了，就重新打开一个。
    private func showMainWindow() {
        NSApplication.shared.activate()
        let existing = NSApplication.shared.windows.first { window in
            let identifier = window.identifier?.rawValue ?? ""
            return identifier.hasPrefix(AppWindow.mainID) && window.canBecomeMain
        }
        if let existing {
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: AppWindow.mainID)
        }
    }
}
