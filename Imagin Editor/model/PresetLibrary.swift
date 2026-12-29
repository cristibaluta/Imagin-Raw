import AppKit
import Observation
import SwiftXMP
import UniformTypeIdentifiers

/// A preset in the library. The preset itself is read from disk when applied: look presets carry
/// tables of a few hundred KB, too much to keep hundreds of them in memory.
struct PresetEntry: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let isLook: Bool
    let uuid: String?
    var id: URL { url }
}

struct PresetFolder: Identifiable, Sendable {
    let url: URL
    let name: String
    var folders: [PresetFolder] = []
    var presets: [PresetEntry] = []
    var id: URL { url }
    var isEmpty: Bool { folders.isEmpty && presets.isEmpty }
}

/// Camera Raw presets imported by the user, copied to `Application Support/Presets` in the editor's
/// container with their folder structure.
@MainActor
@Observable
final class PresetLibrary {
    private(set) var root: PresetFolder
    private(set) var isBusy = false
    private(set) var message: String?
    @ObservationIgnored let rootURL: URL
    /// Look presets by UUID, to resolve the stubbed looks of normal presets.
    @ObservationIgnored private var lookURLs: [String: URL] = [:]

    init() {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        rootURL = support.appendingPathComponent("Presets", isDirectory: true)
        root = PresetFolder(url: rootURL, name: "Presets")
        reload()
    }

    func reload() {
        run { root in
            (try Self.scan(root), nil)
        }
    }

    func showImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Presets"
        panel.message = "Choose Camera Raw or Lightroom presets (.xmp), or folders of presets. Subfolders are kept."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType("com.adobe.xmp") ?? .xml]
        guard panel.runModal() == .OK else { return }
        importItems(panel.urls)
    }

    func importItems(_ urls: [URL]) {
        run { root in
            let (copied, skipped) = try Self.copy(urls, into: root)
            let note = switch (copied, skipped) {
            case (0, _): "No presets found in the selection."
            case (_, 0): "Imported \(copied) preset\(copied == 1 ? "" : "s")."
            default: "Imported \(copied) preset\(copied == 1 ? "" : "s"), skipped \(skipped) file\(skipped == 1 ? "" : "s") that aren't presets."
            }
            return (try Self.scan(root), note)
        }
    }

    func preset(_ entry: PresetEntry) throws -> Preset {
        try Preset(data: Data(contentsOf: entry.url))
    }

    func lookPreset(uuid: String) -> Preset? {
        lookURLs[uuid].flatMap { try? Preset(data: Data(contentsOf: $0)) }
    }

    func showInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func moveToTrash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            message = "Couldn't move \(url.lastPathComponent) to the Trash: \(error.localizedDescription)"
        }
        reload()
    }

    // MARK: - Background work

    private struct ScanResult: Sendable {
        var folder: PresetFolder
        var lookURLs: [String: URL]
    }

    /// Runs `work` off the main thread, then shows its result.
    private func run(_ work: @escaping @Sendable (URL) throws -> (ScanResult, String?)) {
        isBusy = true
        let rootURL = rootURL
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try work(rootURL) }
            }.value
            isBusy = false
            switch result {
            case .success(let (scan, note)):
                root = scan.folder
                lookURLs = scan.lookURLs
                if let note { message = note }
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }

    /// Copies the presets in `sources` to `root`. Folders keep their subfolders; files that aren't
    /// presets (sidecars, `.dat` indexes, `.DS_Store`) are skipped. A name already in the library
    /// gets a number, so importing again never overwrites.
    private nonisolated static func copy(_ sources: [URL], into root: URL) throws -> (copied: Int, skipped: Int) {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var copied = 0
        var skipped = 0

        func copyFile(_ file: URL, to destination: URL) throws {
            guard file.pathExtension.lowercased() == "xmp",
                  let data = try? Data(contentsOf: file),
                  (try? Preset(data: data)) != nil else {
                skipped += 1
                return
            }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .withoutOverwriting)
            copied += 1
        }

        for source in sources {
            let accessing = source.startAccessingSecurityScopedResource()
            defer { if accessing { source.stopAccessingSecurityScopedResource() } }
            let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let destination = uniqueURL(root.appendingPathComponent(source.lastPathComponent, isDirectory: isDirectory))
            guard isDirectory else {
                try copyFile(source, to: destination)
                continue
            }
            let base = source.resolvingSymlinksInPath().pathComponents
            let files = fileManager.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let file = files?.nextObject() as? URL {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let components = file.resolvingSymlinksInPath().pathComponents
                guard components.starts(with: base) else { continue }
                let relative = components.dropFirst(base.count).joined(separator: "/")
                try copyFile(file, to: destination.appendingPathComponent(relative))
            }
        }
        return (copied, skipped)
    }

    /// `name`, `name 2`, `name 3`… whichever doesn't exist yet.
    private nonisolated static func uniqueURL(_ url: URL) -> URL {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var number = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            let candidate = directory.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    private nonisolated static func scan(_ root: URL) throws -> ScanResult {
        var lookURLs: [String: URL] = [:]

        func scanFolder(_ url: URL, name: String) -> PresetFolder {
            var folder = PresetFolder(url: url, name: name)
            let children = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for child in children {
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let sub = scanFolder(child, name: child.lastPathComponent)
                    if !sub.isEmpty { folder.folders.append(sub) }
                } else if child.pathExtension.lowercased() == "xmp",
                          let data = try? Data(contentsOf: child),
                          let preset = try? Preset(data: data) {
                    let isLook = preset.kind == .look
                    if isLook, let uuid = preset.uuid { lookURLs[uuid] = child }
                    folder.presets.append(PresetEntry(
                        url: child,
                        name: preset.name ?? child.deletingPathExtension().lastPathComponent,
                        isLook: isLook,
                        uuid: preset.uuid
                    ))
                }
            }
            folder.folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            folder.presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return folder
        }

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return ScanResult(folder: scanFolder(root, name: "Presets"), lookURLs: lookURLs)
    }
}
