//
//  SettingsView.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 30.05.2026.
//

import SwiftUI

#if os(macOS)
struct SettingsView: View {
    @State private var showResetConfirmation = false
    @State private var showCacheConfirmation = false
    @State private var cacheSize: String = "Calculating..."
    @State private var selectedTheme: String = appPrefs.string(.theme)
    @State private var selectedPreview: String = appPrefs.string(.previewSize)
    @State private var reviewNavigatePhotos: Bool = appPrefs.bool(.reviewNavigatePhotos)

    var body: some View {
        VStack(spacing: 16) {
            themeSectionView
            Divider()
            resetSectionView
            Divider()
            previewsSectionView
            Divider()
            navigationSectionView
            Divider()
            cacheSectionView
            Divider()
            ShortcutsHelpView()
                .scaleEffect(0.7)
                .frame(width: 600, height: 340)
        }
        .padding(16)
        .frame(width: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(selectedColorScheme)
        .onAppear {
            calculateCacheSize()
        }
    }

    /// The Settings scene isn't covered by the main window's modifier, so apply the theme here too.
    private var selectedColorScheme: ColorScheme? {
        switch selectedTheme {
            case "light": return .light
            case "dark":  return .dark
            default:      return nil
        }
    }

    private var themeSectionView: some View {
        HStack {
            Text("Appearance")
                .font(.headline)
            Spacer()
            Picker("", selection: $selectedTheme) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
            .onChange(of: selectedTheme) { _, value in
                appPrefs.set(value, forKey: .theme)
                NotificationCenter.default.post(name: .colorSchemeDidChange, object: nil)
            }
        }
    }

    private var resetSectionView: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reset All Preferences")
                    .font(.headline)
                Text("Little customizations you made in the app will be reset to default.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Reset") {
                showResetConfirmation = true
            }
            .alert("Reset Preferences", isPresented: $showResetConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Reset", role: .destructive) {
                    resetAllPreferences()
                }
            } message: {
                Text("Are you sure? This will reset all settings to defaults.")
            }
        }
    }

    private var previewsSectionView: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Preview Size")
                    .font(.headline)
                Text(previewDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Restart the app to apply.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Picker("", selection: $selectedPreview) {
                Text("1024 px").tag("s1024")
                Text("Large").tag("large")
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
            .onChange(of: selectedPreview) { _, value in
                appPrefs.set(value, forKey: .previewSize)
            }
        }
    }

    private var navigationSectionView: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review: Navigate Photo by Photo")
                    .font(.headline)
                Text("With several photos in review mode, the arrow keys move a blue highlight from photo to photo. When off, they jump between pages.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: $reviewNavigatePhotos)
                .labelsHidden()
                .toggleStyle(.switch)
                .onChange(of: reviewNavigatePhotos) { _, value in
                    appPrefs.set(value, forKey: .reviewNavigatePhotos)
                }
        }
    }

    private var cacheSectionView: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Delete Cache")
                    .font(.headline)
                Text("Current size: \(cacheSize). Deletes all thumbnails and previews. New cache will be regenerated as needed.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Delete") {
                showCacheConfirmation = true
            }
            .alert("Delete Cache", isPresented: $showCacheConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    deleteAllCache()
                }
            } message: {
                Text("Are you sure? All cached thumbnails and previews will be deleted.")
            }
        }
    }

    private var previewDescription: String {
        switch selectedPreview {
            case "large":
                return "Creates an image sized to fit this screen's height. The image is extracted from the RAW file; if the embedded preview is smaller than the screen, the smaller size is used."
            default:
                return "Creates an image of 1024px on the largest side. The image will not look the best but will be faster to load."
        }
    }

    // MARK: - Actions

    private func resetAllPreferences() {
        let preserved: Set<AppPreference> = [.userFolderBookmarks, .photoLibraryEnabled, .theme]
        for pref in AppPreference.allCases where !preserved.contains(pref) {
            appPrefs.reset(pref)
        }
        RCLog("All preferences reset to defaults (folders preserved)")
        NotificationCenter.default.post(name: .preferencesDidReset, object: nil)
    }

    private func deleteAllCache() {
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let cacheRoot = cachesDir.appendingPathComponent("ro.imagin.raw")
        try? FileManager.default.removeItem(at: cacheRoot)
        try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        cacheSize = "0 MB"
        RCLog("All cache deleted")
    }

    private func calculateCacheSize() {
        DispatchQueue.global(qos: .utility).async {
            let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            let cacheRoot = cachesDir.appendingPathComponent("ro.imagin.raw")
            let size = directorySize(at: cacheRoot)
            let formatted = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            DispatchQueue.main.async {
                cacheSize = formatted
            }
        }
    }

    nonisolated private func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
#endif
