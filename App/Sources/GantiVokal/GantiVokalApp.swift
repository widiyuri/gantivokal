import AppKit
import SwiftUI

@main
enum Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--selftest") {
            exit(SelfTest.run() ? 0 : 1)
        }
        GantiVokalApp.main()
    }
}

struct GantiVokalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var studio = Studio()

    var body: some Scene {
        WindowGroup("Ganti Vokal") {
            ContentView()
                .environmentObject(studio)
                .onAppear { studio.handleLaunchArguments() }
        }
        .defaultSize(width: 1240, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Buka Lagu…") { studio.openSongPanel() }.keyboardShortcut("o")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
