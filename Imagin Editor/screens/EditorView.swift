import SwiftUI

struct EditorView: View {
    @Bindable var model: EditorModel
    let library: PresetLibrary
    @AppStorage("showsPresets") private var showsPresets = true
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HStack(spacing: 0) {
            if showsPresets {
                PresetsPanel(model: model, library: library)
                    .frame(width: 250)
                Divider()
            }
            PreviewView(model: model)
            Divider()
            AdjustmentsPanel(model: model)
                .frame(width: 300)
        }
        .navigationTitle(model.title)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Toggle(isOn: $showsPresets) {
                    Label("Presets", systemImage: "sidebar.left")
                }
                .help("Show or hide presets")

                Button {
                    model.showPhoto(offset: -1)
                } label: {
                    Label("Previous", systemImage: "chevron.left")
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(model.index == 0)

                Button {
                    model.showPhoto(offset: 1)
                } label: {
                    Label("Next", systemImage: "chevron.right")
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(model.index >= model.photos.count - 1)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $model.showsOriginal) {
                    Label("Original", systemImage: "square.split.2x1")
                }
                .keyboardShortcut("\\", modifiers: [])
                .help("Show the photo without edits (\\)")

                Button("Reset All") { model.resetAll() }
                    .disabled(model.currentURL == nil)

                Button("Done") {
                    if model.saveAll() { dismissWindow(id: "editor") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Save the edits to the photos' XMP sidecars and close (⌘↩). Closing the window discards them.")
            }
        }
    }
}

private struct PreviewView: View {
    let model: EditorModel
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let image = model.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(12)
                } else if model.currentURL == nil {
                    Text("Open a RAW photo from Imagin Raw, or choose File > Open…")
                        .foregroundStyle(.secondary)
                }
                if model.isLoading {
                    ProgressView()
                }
                if let message = model.errorMessage {
                    VStack {
                        Spacer()
                        Text(message)
                            .padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            .padding()
                    }
                }
            }
            .onChange(of: geometry.size, initial: true) { _, size in
                model.previewSizeChanged(CGSize(width: size.width * displayScale, height: size.height * displayScale))
            }
        }
    }
}
