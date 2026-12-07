//
//  ShortcutsHelpView.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 02.02.2026.
//

import SwiftUI

struct ShortcutsHelpView: View {

    private enum InputKind {
        case keyboard, controller
    }

    @State private var inputKind: InputKind = .keyboard

    var body: some View {
        VStack(spacing: 20) {
            // Header
            VStack(spacing: 10) {
                HStack(spacing: 24) {
                    inputButton(.keyboard, systemImage: "keyboard")
                    inputButton(.controller, systemImage: "gamecontroller")
                }

                VStack(spacing: 4) {
                    Text(inputKind == .keyboard ? "Keyboard Shortcuts" : "Controller Shortcuts")
                        .font(.title2)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                }
            }

            if inputKind == .controller {
                ControllerShortcutsView()
            } else {
                keyboardShortcuts
            }
        }
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func inputButton(_ kind: InputKind, systemImage: String) -> some View {
        Button {
            inputKind = kind
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .foregroundColor(inputKind == kind ? .accentColor : .secondary)
        }
        .buttonStyle(.plain)
    }

    private var keyboardShortcuts: some View {
        VStack(spacing: 30) {

            HStack(alignment: .top, spacing: 30) {
                // col 1
                VStack(alignment: .leading) {
                    Text("1 - 5   Rating")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("6 - 0   Labels")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("-       Remove Label")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text(" ")
                    Text("A       Approve")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("X       Reject")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                }
                .frame(width: 200)

                // col 2
                VStack(alignment: .leading) {
                    Text("⌥ 1 - 5 Filter by Rating")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("⌥ 6 - 0 Filter by Label")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("⌥ X     Filter by Rejected")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("⌘ Del   Move to Trash")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("⌘ Z     Undo Move to Trash")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("Z       Zoom in/out")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("Space/F Review mode")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("S       Toggle Sidebar")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("G       Toggle Grid type")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                }
                .frame(width: 260)
            }
            Text("Note: In Review Mode you can label & rate photos while you hover and press the keys.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}
