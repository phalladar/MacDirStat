import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Set before the Dock tile appears so it never flashes the generic executable icon.
        if let icon = Self.appIcon() {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
    }

    // Same lookup as SPM's Bundle.module, which calls fatalError when the resource bundle
    // isn't beside the binary (e.g. the binary was copied elsewhere). A missing icon shouldn't crash.
    private static func appIcon() -> NSImage? {
        [Bundle.main.resourceURL, Bundle.main.bundleURL]
            .lazy
            .compactMap { $0.flatMap { Bundle(url: $0.appendingPathComponent("MacDirStat_MacDirStat.bundle")) } }
            .first?
            .image(forResource: "AppIcon")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct MacDirStatApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
                .frame(minWidth: 800, minHeight: 500)
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            OpenFolderCommands()
            TreemapCommands(appState: appState)
        }
    }
}

/// Menu commands read focused values from the key window, so ⌘O acts on the window in front.
struct OpenFolderCommands: Commands {
    @FocusedValue(\.openFolderAction) private var openFolder

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Folder...") {
                openFolder?()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(openFolder == nil)
        }
    }
}

/// The treemap's View menu items, which act on the shared `AppState`.
struct TreemapCommands: Commands {
    let appState: AppState

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button("More Detail") { appState.moreDetail() }
                .disabled(!appState.canMoreDetail)
            Button("Less Detail") { appState.lessDetail() }
                .disabled(!appState.canLessDetail)
            Button("Collapse All") { appState.collapseAll() }
                .disabled(!appState.canCollapseAll)
            Toggle("Show Folders", isOn: Bindable(appState).showsFolders)
                .disabled(!appState.hasTree)

            Divider()

            Picker("Color", selection: Bindable(appState).colorMode) {
                Text("Color by Type").tag(TreemapColorMode.type)
                Text("Color by Folder").tag(TreemapColorMode.folder)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(!appState.hasTree)

            Divider()
        }
    }
}
