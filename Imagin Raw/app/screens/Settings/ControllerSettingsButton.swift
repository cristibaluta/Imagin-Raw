//
//  ControllerSettingsButton.swift
//  Imagin Raw
//
//  A small joystick icon shown while a game controller is connected.
//  Opens the settings window on the controller shortcuts.
//

#if os(macOS)
import SwiftUI

extension Notification.Name {
    /// Asks an already open settings window to show the controller shortcuts.
    static let showControllerShortcuts = Notification.Name("ro.imagin.raw.showControllerShortcuts")
}

/// Pending request for the controller tab, consumed when the shortcuts help appears.
enum ControllerShortcutsRequest {
    private static let key = "ro.imagin.raw.openControllerShortcuts"

    static func request() {
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Returns true once after a request was made.
    static func consume() -> Bool {
        let requested = UserDefaults.standard.bool(forKey: key)
        if requested {
            UserDefaults.standard.set(false, forKey: key)
        }
        return requested
    }
}

struct ControllerSettingsButton: View {

    @ObservedObject var store: GameControllerStore
    var bordered = false

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if !store.controllers.isEmpty {
            Button {
                ControllerShortcutsRequest.request()
                // Reaches the settings window when it's already open
                NotificationCenter.default.post(name: .showControllerShortcuts, object: nil)
                openSettings()
            } label: {
                Image(systemName: "gamecontroller")
                    .font(.system(size: 12))
                    .padding(.horizontal, bordered ? 10 : 0)
                    .padding(.vertical, bordered ? 6 : 0)
                    .background {
                        if bordered {
                            Capsule().fill(.ultraThinMaterial)
                        }
                    }
                    .overlay {
                        if bordered {
                            Capsule().stroke(Color.secondary.opacity(0.25))
                        }
                    }
            }
            .buttonStyle(.plain)
            .help("Controller shortcuts")
        }
    }
}
#endif
