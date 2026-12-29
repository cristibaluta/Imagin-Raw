import SwiftUI
import UniformTypeIdentifiers

@main
struct ImaginEditorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Imagin Editor", id: "editor") {
            EditorView(model: appDelegate.model, library: appDelegate.presets)
                .frame(minWidth: 900, minHeight: 600)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { appDelegate.showOpenPanel() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Button("Import Presets…") { appDelegate.presets.showImportPanel() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = EditorModel()
    let presets = PresetLibrary()

    /// Files sent by Imagin Raw (or Finder) through `NSWorkspace.open(_:withApplicationAt:)`.
    func application(_ application: NSApplication, open urls: [URL]) {
        model.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.close()
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.rawImage]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        model.open(panel.urls)
    }
}
