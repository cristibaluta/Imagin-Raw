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
                KeyboardShortcutsView()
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
}
