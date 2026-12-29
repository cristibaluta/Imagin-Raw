//
//  ExternalAppManager.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 05.02.2026.
//

import Foundation

struct PhotoApp: Identifiable, Hashable, Sendable {
    let id = UUID()
    let name: String
    let bundleIdentifier: String
    let url: URL
}

#if os(macOS)
class ExternalAppManager: ObservableObject, @unchecked Sendable {

    @Published var discoveredPhotoApps: [PhotoApp] = []
    @Published var selectedApp: PhotoApp?

    /// Imagin Editor, embedded in `Contents/Helpers`. Always first in the list.
    static let builtInEditor: PhotoApp? = {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Imagin Editor.app")
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else {
            return nil
        }
        return PhotoApp(name: "Imagin Editor", bundleIdentifier: bundleID, url: url)
    }()

    init() {
        discoveredPhotoApps = Self.builtInEditor.map { [$0] } ?? []
        selectedApp = loadSelectedApp()
        loadPhotoApps()
    }

    private func loadPhotoApps() {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.predicate = NSPredicate(
            format: "kMDItemContentTypeTree == 'com.apple.application-bundle'"
        )
        query.start()

        NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering,
                                               object: query,
                                               queue: .main) { _ in
            query.stop()

            // Keywords to identify photo editing applications
            let photoKeywords = [
                "photo", "lightroom", "photoshop", "After-Effects", "Premiere-Pro",
                "com.dxo", "captureone", "photoraw", "darktable",
                ".luminar", "affinity", "pixelmator", "gimp", "sketch", "canva",
                ".on1.", "topaz", "nik", "hdr", "panorama", "preview"
            ]

            // Bundle IDs to ignore from the photo apps list
            let ignoredApps = [
                "com.apple.PreviewShell",
                "com.apple.PreviewShellMac",
                "com.apple.PhotoBooth"
            ]

            var apps: [PhotoApp] = []

            for item in query.results {
                guard let mdItem = item as? NSMetadataItem,
                      let path = mdItem.value(forAttribute: kMDItemPath as String) as? String,
                      let bundle = Bundle(path: path),
                      let bundleID = bundle.bundleIdentifier
                else {
                    continue
                }

                // Skip ignored apps
                if ignoredApps.contains(bundleID) {
                    continue
                }

                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? (path as NSString).lastPathComponent

                // Check if app name contains photo-related keywords
                let appNameLowercased = bundleID.lowercased()
                let isPhotoApp = photoKeywords.contains { keyword in
                    appNameLowercased.contains(keyword.lowercased())
                }

                if isPhotoApp {
                    let photoApp = PhotoApp(name: name,
                                            bundleIdentifier: bundleID,
                                            url: URL(fileURLWithPath: path))
                    apps.append(photoApp)
                }
            }

            // Sort apps by name and update the discovered apps list. Spotlight may also find copies
            // of the built-in editor, which is listed first instead.
            let builtIn = Self.builtInEditor
            let others = apps
                .filter { $0.bundleIdentifier != builtIn?.bundleIdentifier }
                .sorted { $0.name < $1.name }
            self.discoveredPhotoApps = (builtIn.map { [$0] } ?? []) + others

            self.selectedApp = self.loadSelectedApp()
        }
    }

    func saveSelectedApp(_ app: PhotoApp?) {
        appPrefs.set(app?.bundleIdentifier ?? "", forKey: .selectedExternalApp)
        selectedApp = loadSelectedApp()
    }

    private func loadSelectedApp() -> PhotoApp? {
        let savedBundleID = appPrefs.string(.selectedExternalApp)
        guard !savedBundleID.isEmpty else {
            return nil
        }
        return discoveredPhotoApps.first { $0.bundleIdentifier == savedBundleID }
    }

    /// Opens photos with a specific app (without changing the default selection)
    func openPhotos(_ photos: [PhotoItem], with app: PhotoApp) {
        var photos = photos
        if app.bundleIdentifier == Self.builtInEditor?.bundleIdentifier {
            // The editor works on RAW files only; the rest go to their default app.
            openPhotosWithDefaultApp(photos.filter { !$0.isRaw }.map(\.url))
            photos = photos.filter(\.isRaw)
        }
        let urls = photos.map { $0.url }
        guard !urls.isEmpty else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: app.url, configuration: configuration) { _, error in
            if error != nil {
                self.openPhotosWithDefaultApp(urls)
            }
        }
    }

    /// Opens multiple photos in an external app or the default system app
    func openPhotos(_ photos: [PhotoItem]) {
        if let app = selectedApp {
            // Use the selected PhotoApp
            openPhotos(photos, with: app)
        } else {
            let urls = photos.map { $0.url }
            openPhotosWithDefaultApp(urls)
        }
    }

    private func openPhotosWithDefaultApp(_ urls: [URL]) {
        guard let firstURL = urls.first else {
            return
        }
        // Find the default application for the first file
        if let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: firstURL) {
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(urls, withApplicationAt: defaultAppURL, configuration: configuration) { (app, error) in
            }
        } else {
            // Fallback - open each URL individually
            for url in urls {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
#endif
