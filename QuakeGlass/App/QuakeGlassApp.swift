import SwiftUI
import AppKit

/// 程序入口。带 --selftest 参数启动时只运行自检（不显示界面），否则正常启动应用。
@main
enum Launcher {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.runAndExit()
        }
        QuakeGlassApp.main()
    }
}

/// 应用本体：主窗口、菜单栏图标和设置窗口。
struct QuakeGlassApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = QuakeStore()
    @State private var assistant = AssistantStore()
    @AppStorage(PrefKey.showMenuBarExtra) private var showMenuBarExtra: Bool = PrefDefault.showMenuBarExtra

    init() {
        PrefDefault.register()
    }

    var body: some Scene {
        WindowGroup("震迹", id: AppWindow.mainID) {
            ContentView()
                .environment(store)
                .environment(assistant)
                .frame(minWidth: 980, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("刷新数据") {
                    Task { await store.refresh(force: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent()
                .environment(store)
        } label: {
            // 有未确认的重要警告时，菜单栏图标换成警告标志。
            Image(systemName: store.pendingAlerts.isEmpty ? "waveform.path.ecg" : "exclamationmark.triangle.fill")
                .accessibilityLabel("震迹")
        }

        Settings {
            SettingsView()
                .environment(store)
        }
    }
}

/// 应用代理：安装通知代理；关闭最后一个窗口后继续在菜单栏运行，以便持续监测并发出提醒。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.shared.install()
        // 提前在后台载入地名库，第一次查找时就不用等。
        Task.detached(priority: .utility) {
            await PlaceDirectory.shared.loadIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
