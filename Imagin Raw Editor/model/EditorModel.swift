import AppKit
import Observation
import SwiftXMP
import UniformTypeIdentifiers

/// The photos sent to the editor, the current photo's settings, rendering and saving.
@MainActor
@Observable
final class EditorModel {
    private(set) var photos: [URL] = []
    private(set) var index = 0
    /// The user's develop settings; change them with `update(_:)`.
    private(set) var settings = DevelopSettings()
    private(set) var look: Look?
    /// The look references a table that is in neither the XMP nor the `.acr` file.
    private(set) var isLookTableMissing = false
    /// Settings in the sidecar that change the image but aren't rendered.
    private(set) var unsupportedKeys: [String] = []
    private(set) var image: CGImage?
    /// The photo's size at full resolution; `image` is smaller unless zoomed in.
    private(set) var fullSize = CGSize.zero
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// A JPEG's edits are kept in memory only: nothing is read from or written to disk for it.
    private(set) var isJPEG = false
    private(set) var jpegWhiteBalance = RelativeWhiteBalance()
    /// White balance shown while it is As Shot: Camera Raw's value from the XMP when there is one,
    /// otherwise Core Image's.
    private(set) var asShotTemperature = 5000
    private(set) var asShotTint = 0

    /// Shows the photo without edits or look.
    var showsOriginal = false {
        didSet { if showsOriginal != oldValue { scheduleRender() } }
    }

    /// Tints the areas the Highlights or Shadows slider affects.
    var masks: ToneMasks = [] {
        didSet { if masks != oldValue { scheduleRender() } }
    }

    @ObservationIgnored private let engine = RenderEngine()
    @ObservationIgnored private var sidecars: Sidecars?
    @ObservationIgnored private var lookTable: RGBTable?
    /// False when the sidecar exists but couldn't be read: saving would overwrite it.
    @ObservationIgnored private var canSave = false
    /// The sidecar with the edits made here. Presets can set any `crs:` key, not only the sliders.
    @ObservationIgnored private var working = XMPDocument.empty()
    /// `crs:` properties as last read or saved; saving writes only the keys that differ.
    @ObservationIgnored private var savedCRS: [String: XMPValue] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isPhotoLoaded = false
    /// The photo that `working` belongs to.
    @ObservationIgnored private var loadedURL: URL?
    @ObservationIgnored private var isAsShotFromXMP = false
    @ObservationIgnored private var isRendering = false
    @ObservationIgnored private var needsRender = false
    /// The pending change is a slider move, so a quick draft comes first.
    @ObservationIgnored private var wantsDraft = false
    private static let draftLongEdge: CGFloat = 1280
    @ObservationIgnored private var renderLongEdge: CGFloat = 2048
    @ObservationIgnored private var displayedLongEdge: CGFloat = 0

    var currentURL: URL? {
        photos.indices.contains(index) ? photos[index] : nil
    }

    var title: String {
        guard let currentURL else { return "Imagin Editor" }
        return photos.count > 1
            ? "\(currentURL.lastPathComponent) (\(index + 1) of \(photos.count))"
            : currentURL.lastPathComponent
    }

    var isCustomWhiteBalance: Bool {
        if isJPEG { return jpegWhiteBalance != RelativeWhiteBalance() }
        guard let mode = settings.whiteBalance else { return false }
        return mode != "As Shot"
    }

    var temperature: Int {
        if isJPEG { return jpegWhiteBalance.temperature }
        return isCustomWhiteBalance ? settings.temperature ?? asShotTemperature : asShotTemperature
    }

    var tint: Int {
        if isJPEG { return jpegWhiteBalance.tint }
        return isCustomWhiteBalance ? settings.tint ?? asShotTint : asShotTint
    }

    // MARK: - Opening

    func open(_ urls: [URL]) {
        let supported = urls.filter { $0.isRAW || $0.isJPEG }
        guard !supported.isEmpty else {
            errorMessage = "Imagin Editor opens RAW and JPEG photos only."
            return
        }
        stashCurrent()
        photos = supported
        index = 0
        loadCurrent()
    }

    func showPhoto(offset: Int) {
        let next = index + offset
        guard photos.indices.contains(next) else { return }
        stashCurrent()
        index = next
        loadCurrent()
    }

    private func loadCurrent() {
        guard let url = currentURL else { return }
        generation += 1
        let generation = generation
        image = nil
        errorMessage = nil
        isLoading = true
        isPhotoLoaded = false
        showsOriginal = false
        masks = []

        loadedURL = url
        isJPEG = url.isJPEG
        jpegWhiteBalance = RelativeWhiteBalance()
        // A JPEG gets no sidecar access: `name.xmp` belongs to the RAW of a RAW + JPEG pair.
        let sidecars = isJPEG ? nil : Sidecars(photoURL: url)
        self.sidecars = sidecars
        if let edit = pendingEdits[url] {
            // Back to a photo edited earlier in this session: continue from the unsaved edits.
            canSave = sidecars != nil
            working = edit.document
            savedCRS = edit.savedCRS
            jpegWhiteBalance = edit.jpegWhiteBalance
        } else {
            var document: XMPDocument?
            canSave = false
            if let sidecars {
                do {
                    document = try sidecars.readXMP().map { try XMPDocument(data: $0) }
                    canSave = true
                } catch {
                    errorMessage = "Can't read \(sidecars.xmpURL.lastPathComponent), edits won't be saved: \(error.localizedDescription)"
                }
            }
            working = document ?? .empty()
            savedCRS = working.properties(in: .crs)
        }
        look = nil
        lookTable = nil
        refreshFromWorking()

        Task {
            do {
                let info = try await engine.load(url)
                guard generation == self.generation else { return }
                isAsShotFromXMP = !isJPEG && !isCustomWhiteBalance && settings.temperature != nil
                asShotTemperature = isAsShotFromXMP ? settings.temperature ?? 0 : Int(info.temperature.rounded())
                asShotTint = isAsShotFromXMP ? settings.tint ?? 0 : Int(info.tint.rounded())
                isPhotoLoaded = true
                scheduleRender()
            } catch {
                guard generation == self.generation else { return }
                isLoading = false
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Settings, look and table from `working`.
    private func refreshFromWorking() {
        settings = working.develop
        let oldTableID = look?.rgbTableID
        look = working.look
        unsupportedKeys = working.unsupportedDevelopKeys
            + (look?.unsupportedParameters.map { "Look: \($0)" } ?? [])
        guard let id = look?.rgbTableID else {
            lookTable = nil
            isLookTableMissing = false
            return
        }
        if id != oldTableID || lookTable == nil {
            lookTable = findTable(id: id, in: working, sidecars: sidecars)
        }
        isLookTableMissing = lookTable == nil
    }

    /// Camera Raw 14 keeps tables in the XMP (`crs:Table_<ID>`), newer versions in the `.acr` file.
    private func findTable(id: String, in document: XMPDocument, sidecars: Sidecars?) -> RGBTable? {
        if let table = try? document.rgbTable(id: id) { return table }
        guard let data = try? sidecars?.readACR(), let acr = try? ACRFile(data: data) else { return nil }
        return try? acr.rgbTable(id: id)
    }

    // MARK: - Editing

    func update(_ change: (inout DevelopSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        settings = new
        working.develop = new
        scheduleRender(draft: true)
    }

    // MARK: - Presets

    /// Applies a preset like Camera Raw: a look preset replaces the look, a normal preset sets its
    /// settings and, if it has one, its look.
    func apply(_ entry: PresetEntry, from library: PresetLibrary) {
        guard currentURL != nil else { return }
        errorMessage = nil
        do {
            let preset = try library.preset(entry)
            let missing = try working.apply(preset) { library.lookPreset(uuid: $0) }
            if let missing {
                errorMessage = "The look “\(missing.name ?? "Unnamed")” used by “\(entry.name)” isn't in your presets. Import its profiles folder too."
            }
        } catch {
            errorMessage = "Couldn't apply “\(entry.name)”: \(error.localizedDescription)"
        }
        refreshFromWorking()
        scheduleRender()
    }

    func removeLook() {
        guard look != nil else { return }
        try? working.applyLook(nil)
        refreshFromWorking()
        scheduleRender()
    }

    func setWhiteBalance(temperature: Int, tint: Int) {
        if isJPEG {
            setJPEGWhiteBalance(RelativeWhiteBalance(temperature: temperature, tint: tint))
            return
        }
        update {
            $0.whiteBalance = "Custom"
            $0.temperature = temperature
            $0.tint = tint
        }
    }

    private func setJPEGWhiteBalance(_ new: RelativeWhiteBalance) {
        guard new != jpegWhiteBalance else { return }
        jpegWhiteBalance = new
        scheduleRender(draft: true)
    }

    func resetWhiteBalance() {
        if isJPEG {
            setJPEGWhiteBalance(RelativeWhiteBalance())
            return
        }
        update {
            $0.whiteBalance = "As Shot"
            // Core Image's numbers are on another scale; leave them out and let Camera Raw fill them.
            $0.temperature = isAsShotFromXMP ? asShotTemperature : nil
            $0.tint = isAsShotFromXMP ? asShotTint : nil
        }
    }

    /// Sliders back to zero and curves to linear. Keys absent from the file stay absent.
    func resetAll() {
        resetWhiteBalance()
        update {
            if $0.exposure != nil { $0.exposure = 0 }
            let ints: [WritableKeyPath<DevelopSettings, Int?>] = [
                \.contrast, \.highlights, \.shadows, \.whites, \.blacks, \.vibrance, \.saturation,
                \.parametricShadows, \.parametricDarks, \.parametricLights, \.parametricHighlights
            ]
            for path in ints where $0[keyPath: path] != nil {
                $0[keyPath: path] = 0
            }
            let curves: [WritableKeyPath<DevelopSettings, ToneCurve?>] = [
                \.toneCurve, \.toneCurveRed, \.toneCurveGreen, \.toneCurveBlue
            ]
            for path in curves where $0[keyPath: path] != nil {
                $0[keyPath: path] = .linear
            }
        }
    }

    // MARK: - Rendering

    /// Called with the preview's size in pixels. Renders at that size, in steps of 512 so a window
    /// resize doesn't decode the RAW again for every pixel.
    func previewSizeChanged(_ size: CGSize) {
        let edge = max(1024, (max(size.width, size.height) / 512).rounded(.up) * 512)
        guard edge != renderLongEdge else { return }
        renderLongEdge = edge
        scheduleRender()
    }

    /// Zoomed in beyond what the preview-sized render can show sharply.
    private var needsFullResolution: Bool {
        displayedLongEdge > renderLongEdge * 1.01 && max(fullSize.width, fullSize.height) > renderLongEdge
    }

    func zoomChanged(displayedLongEdge: CGFloat) {
        let neededBefore = needsFullResolution
        self.displayedLongEdge = displayedLongEdge
        if needsFullResolution, !neededBefore { scheduleRender() }
    }

    private var recipe: RenderRecipe {
        guard !showsOriginal else { return .original }
        return RenderRecipe(develop: settings, look: look, lookTable: lookTable, lookTableID: look?.rgbTableID,
                            jpegWhiteBalance: jpegWhiteBalance)
    }

    /// Latest wins: while a frame renders, further changes collapse into one more frame.
    /// While a slider moves, frames are small drafts. The preview-sized frame follows when it pauses,
    /// and, zoomed in, a full-resolution one after that.
    private func scheduleRender(draft: Bool = false) {
        guard isPhotoLoaded else { return }
        needsRender = true
        wantsDraft = draft
        guard !isRendering else { return }
        isRendering = true
        Task {
            while needsRender {
                needsRender = false
                let generation = generation
                if wantsDraft, renderLongEdge > Self.draftLongEdge {
                    await renderFrame(longEdge: Self.draftLongEdge, generation: generation)
                    guard await isPaused(milliseconds: 150) else { continue }
                }
                await renderFrame(longEdge: renderLongEdge, generation: generation)
                guard needsFullResolution, await isPaused(milliseconds: 400) else { continue }
                await renderFrame(longEdge: .greatestFiniteMagnitude, generation: generation)
            }
            isRendering = false
        }
    }

    private func renderFrame(longEdge: CGFloat, generation: Int) async {
        guard generation == self.generation else { return }
        let rendered = await engine.render(recipe, longEdge: longEdge, masks: showsOriginal ? [] : masks)
        guard generation == self.generation else { return }
        if let rendered { show(rendered) }
        isLoading = false
    }

    /// Waits, returning false as soon as another change comes in.
    private func isPaused(milliseconds: Int) async -> Bool {
        for _ in 0..<milliseconds / 10 where !needsRender {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return !needsRender
    }

    private func show(_ rendered: RenderedImage) {
        image = rendered.cgImage
        fullSize = rendered.fullSize
    }

    // MARK: - Saving

    /// Unsaved edits of photos other than the current one. Nothing is written until Done.
    private struct PendingEdit {
        var document: XMPDocument
        var savedCRS: [String: XMPValue]
        var jpegWhiteBalance: RelativeWhiteBalance
    }

    @ObservationIgnored private var pendingEdits: [URL: PendingEdit] = [:]

    /// Keeps the current photo's edits in memory while another photo is shown.
    private func stashCurrent() {
        guard let url = currentURL, loadedURL == url else { return }
        let isChanged = working.properties(in: .crs) != savedCRS || jpegWhiteBalance != RelativeWhiteBalance()
        // JPEG edits are kept too, so they survive switching photos.
        let keeps = isChanged && (canSave || isJPEG)
        pendingEdits[url] = keeps
            ? PendingEdit(document: working, savedCRS: savedCRS, jpegWhiteBalance: jpegWhiteBalance)
            : nil
    }

    /// Writes the edits of every RAW opened in this session; JPEG edits aren't written yet. Returns false if any failed; those
    /// stay pending so Done can be tried again.
    func saveAll() -> Bool {
        stashCurrent()
        var failures: [String] = []
        for (url, edit) in pendingEdits where !url.isJPEG {
            let files = sidecars?.photoURL == url ? sidecars! : Sidecars(photoURL: url)
            do {
                try Self.write(edit, to: files)
                pendingEdits[url] = nil
            } catch {
                failures.append("\(files.xmpURL.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if let url = currentURL, pendingEdits[url] == nil {
            savedCRS = working.properties(in: .crs)
        }
        guard failures.isEmpty else {
            errorMessage = "Couldn't save \(failures.joined(separator: "; "))"
            return false
        }
        return true
    }

    /// Rereads the sidecar so changes made meanwhile by other apps (rating, labels) are kept, then
    /// writes the `crs:` properties changed here.
    private static func write(_ edit: PendingEdit, to sidecars: Sidecars) throws {
        let crs = edit.document.properties(in: .crs)
        guard crs != edit.savedCRS else { return }
        var document = try sidecars.readXMP().map { try XMPDocument(data: $0) } ?? .empty()
        for key in Set(crs.keys).union(edit.savedCRS.keys) where crs[key] != edit.savedCRS[key] {
            document[.crs, key] = crs[key]
        }
        if document.hasChanges {
            try sidecars.writeXMP(document.serialized())
        }
    }
}
