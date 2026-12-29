import SwiftUI

/// The imported presets, as folders. Clicking a preset applies it to the current photo.
struct PresetsPanel: View {
    let model: EditorModel
    let library: PresetLibrary
    @State private var expanded: Set<URL> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                if library.isBusy {
                    ProgressView().controlSize(.small)
                }
                Button {
                    library.showImportPanel()
                } label: {
                    Label("Import Presets…", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Import Camera Raw or Lightroom presets (.xmp) or folders of presets")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()

            if library.root.isEmpty {
                empty
            } else {
                List {
                    contents(of: library.root)
                }
                .listStyle(.sidebar)
                .disabled(model.currentURL == nil)
            }

            if let message = library.message {
                Divider()
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Spacer()
            Text("No presets yet")
                .foregroundStyle(.secondary)
            Text("Import Camera Raw or Lightroom .xmp presets. Folders keep their subfolders.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Button("Import Presets…") { library.showImportPanel() }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
    }

    private func contents(of folder: PresetFolder) -> some View {
        Group {
            ForEach(folder.folders) { sub in
                PresetFolderRow(folder: sub, model: model, library: library, expanded: $expanded)
            }
            ForEach(folder.presets) { entry in
                PresetRow(entry: entry, model: model, library: library)
            }
        }
    }
}

private struct PresetFolderRow: View {
    let folder: PresetFolder
    let model: EditorModel
    let library: PresetLibrary
    @Binding var expanded: Set<URL>

    var body: some View {
        DisclosureGroup(isExpanded: Binding {
            expanded.contains(folder.url)
        } set: { isExpanded in
            if isExpanded { expanded.insert(folder.url) } else { expanded.remove(folder.url) }
        }) {
            ForEach(folder.folders) { sub in
                PresetFolderRow(folder: sub, model: model, library: library, expanded: $expanded)
            }
            ForEach(folder.presets) { entry in
                PresetRow(entry: entry, model: model, library: library)
            }
        } label: {
            Label(folder.name, systemImage: "folder")
                .lineLimit(1)
                .contextMenu { FileMenu(url: folder.url, library: library) }
        }
    }
}

private struct PresetRow: View {
    let entry: PresetEntry
    let model: EditorModel
    let library: PresetLibrary

    var body: some View {
        Button {
            model.apply(entry, from: library)
        } label: {
            HStack {
                Label(entry.name, systemImage: entry.isLook ? "camera.filters" : "slider.horizontal.3")
                    .lineLimit(1)
                Spacer()
                if isCurrentLook {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(entry.isLook ? "Look: applied under your sliders" : "Preset: sets its settings on the photo")
        .contextMenu { FileMenu(url: entry.url, library: library) }
    }

    private var isCurrentLook: Bool {
        guard entry.isLook, let uuid = entry.uuid else { return false }
        return model.look?.uuid == uuid
    }
}

private struct FileMenu: View {
    let url: URL
    let library: PresetLibrary

    var body: some View {
        Button("Show in Finder") { library.showInFinder(url) }
        Button("Move to Trash") { library.moveToTrash(url) }
    }
}
