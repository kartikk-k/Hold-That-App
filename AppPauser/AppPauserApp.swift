import AppKit
import SwiftUI

@main
struct AppPauserApp: App {
    @StateObject private var appStore = AppStore()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            AppPauserView()
                .environmentObject(appStore)
        } label: {
            Image(systemName: appStore.pausedCount > 0 ? "pause.circle.fill" : "pause.circle")
                .accessibilityLabel("Hold That App")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

