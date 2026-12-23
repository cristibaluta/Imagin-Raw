//
//  PhotoCache.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 15.06.2026.
//

import Foundation
import CryptoKit
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private actor MemoryCache {
    private let cache = NSCache<NSString, NSData>()

    init(cacheLimit: Int = 0) {
        cache.countLimit = cacheLimit
    }

    func setImageData(_ data: Data, for key: String) {
        cache.setObject(NSData(data: data), forKey: NSString(string: key))
    }

    func getImageData(for key: String) -> Data? {
        cache.object(forKey: NSString(string: key)) as Data?
    }

    func purge() {
        cache.removeAllObjects()
    }
}

/// Where a returned image came from, used for logging.
enum ImageOrigin: String, Sendable {
    case precached = "PRECACHED (decoded in memory by prefetch)"
    case decodedMemory = "decoded memory cache"
    case encodedMemory = "encoded memory cache (JPEG decoded now)"
    case disk = "disk cache (JPEG decoded now)"
    case generated = "generated from original"
    case generatedHDR = "generated from original (HDR)"
    case failed = "failed"
}

struct ImageLoadResult: Sendable {
    let image: IRImage?
    let origin: ImageOrigin
    /// The request joined a load that was already in progress (started by a prefetch or another request)
    var joinedInFlight = false
    var joinedPrefetch = false
    /// Time spent inside the cache manager, in milliseconds
    var durationMs: Double = 0
}

/// Decoded, display-ready images with least-recently-used eviction (NSCache evicts in an
/// unpredictable order and was dropping the photos we had just prefetched).
/// Kept small: it holds the photo on screen and its prefetched neighbours.
private actor DecodedImageCache {
    private struct Entry {
        let image: IRImage
        let cost: Int
        var isPrefetched: Bool
    }

    private let countLimit: Int
    private let totalCostLimit: Int
    private var entries: [String: Entry] = [:]
    /// Keys from least to most recently used
    private var usageOrder: [String] = []
    private var totalCost = 0

    init(countLimit: Int, totalCostLimit: Int) {
        self.countLimit = countLimit
        self.totalCostLimit = totalCostLimit
    }

    /// Returns the image and whether it was put there by a prefetch and not yet used by a display request.
    func image(for key: String, consumingPrefetch: Bool) -> (image: IRImage, wasPrefetched: Bool)? {
        guard var entry = entries[key] else {
            return nil
        }
        let wasPrefetched = entry.isPrefetched
        if consumingPrefetch && wasPrefetched {
            entry.isPrefetched = false
            entries[key] = entry
        }
        markUsed(key)
        return (entry.image, wasPrefetched)
    }

    func setImage(_ image: IRImage, cost: Int, isPrefetched: Bool, for key: String) {
        removeImage(for: key)
        entries[key] = Entry(image: image, cost: cost, isPrefetched: isPrefetched)
        usageOrder.append(key)
        totalCost += cost
        // Evict the least recently used, but always keep the newest one
        while usageOrder.count > 1 && (usageOrder.count > countLimit || totalCost > totalCostLimit) {
            let oldest = usageOrder.removeFirst()
            if let evicted = entries.removeValue(forKey: oldest) {
                totalCost -= evicted.cost
            }
        }
    }

    func removeImage(for key: String) {
        guard let entry = entries.removeValue(forKey: key) else {
            return
        }
        totalCost -= entry.cost
        usageOrder.removeAll { $0 == key }
    }

    func purge() {
        entries.removeAll()
        usageOrder.removeAll()
        totalCost = 0
    }

    private func markUsed(_ key: String) {
        if let index = usageOrder.firstIndex(of: key) {
            usageOrder.remove(at: index)
        }
        usageOrder.append(key)
    }
}

/// Loads in progress, keyed by photo, so a prefetch and a display request for the same
/// photo share one decode instead of decoding it twice.
private actor InFlightLoads {
    private var tasks: [String: (task: Task<ImageLoadResult, Never>, isPrefetch: Bool)] = [:]

    func task(for key: String,
              isPrefetch: Bool,
              orCreate make: @Sendable () -> Task<ImageLoadResult, Never>)
    -> (task: Task<ImageLoadResult, Never>, joined: Bool, joinedPrefetch: Bool) {
        if let existing = tasks[key] {
            return (existing.task, true, existing.isPrefetch)
        }
        let task = make()
        tasks[key] = (task, isPrefetch)
        return (task, false, false)
    }

    func existingTask(for key: String) -> (task: Task<ImageLoadResult, Never>, isPrefetch: Bool)? {
        tasks[key]
    }

    func remove(_ key: String) {
        tasks.removeValue(forKey: key)
    }
}

private actor AccessLogs {
    private var accessLog: [String: Date] = [:]
    private let accessLogURL: URL

    init() {
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        accessLogURL = cachesDir.appendingPathComponent("ro.imagin.raw/cache_access_log.json")
        guard let data = try? Data(contentsOf: accessLogURL),
              let raw = try? JSONDecoder().decode([String: Date].self, from: data) else {
            return
        }
        accessLog = raw
    }

    func getSnapshot() -> [String: Date] {
        accessLog
    }

    func saveSnapshot(_ snapshot: [String: Date]) {
        guard let data = try? JSONEncoder().encode(snapshot) else {
            return
        }
        accessLog = snapshot
        try? data.write(to: accessLogURL, options: .atomic)
    }
}

enum ThumbSize: Int {
    case s256 = 256
    case s1024 = 1024
    case large = 2048 // Medium value; actual size is computed to fit the screen height
    case full = 0

    /// Value used for the preference storage
    var preferenceValue: String {
        switch self {
            case .s256: return "s256"
            case .s1024: return "s1024"
            case .large: return "large"
            case .full: return "full"
        }
    }

    init(preferenceValue: String) {
        switch preferenceValue {
            case "s256": self = .s256
            case "large": self = .large
            case "full": self = .full
            default: self = .s1024
        }
    }

    /// The preview size currently chosen by the user in settings
    static var selectedPreview: ThumbSize {
        ThumbSize(preferenceValue: appPrefs.string(.previewSize))
    }

    var cacheLimit: Int64 {
        switch self {
            case .s256: return 256 * 1024 * 1024 // 256Mb
            case .s1024: return 1 * 1024 * 1024 * 1024 // 1Gb
            case .large: return 2 * 1024 * 1024 * 1024 // 2Gb
            case .full: return 0
        }
    }

    /// Max number of decoded images kept in memory (0 = disabled)
    var decodedCountLimit: Int {
        switch self {
            case .s256: return 0 // The grid has its own prefetching; encoded data is enough
            case .s1024: return 16
            case .large: return 10 // HDR previews are ~50MB each (half-float RGBA), the cost limit applies first
            case .full: return 2
        }
    }

    /// Max bytes of decoded images kept in memory
    var decodedCostLimit: Int {
        switch self {
            case .s256: return 0
            case .s1024: return 256 * 1024 * 1024
            case .large: return 512 * 1024 * 1024
            case .full: return 768 * 1024 * 1024
        }
    }

    var inMemoryLimit: Int {
        switch self {
            case .s256: return 3000
            case .s1024: return 100
            case .large: return 100
            case .full: return 20
        }
    }
}

/// Screen height in pixels
private func screenHeightInPixels() -> CGFloat {
    #if os(macOS)
    let screen = NSScreen.main ?? NSScreen.screens.first
    guard let screen else {
        return 2048
    }
    return (screen.frame.height * screen.backingScaleFactor).rounded()
    #else
    return UIScreen.main.nativeBounds.height.rounded()
    #endif
}

final class PhotoCacheManager: Sendable {
    private let memoryCache: MemoryCache
    private let decodedCache: DecodedImageCache?
    private let inFlight = InFlightLoads()
    private let accessLogs = AccessLogs() // The access date of each folder. Older accesses are evicted first

    private let cacheDirectory: URL
    private let thumbSize: ThumbSize
    /// The actual max pixel size of the generated image, decided by this manager
    private let targetSize: CGFloat

    init(thumbSize: ThumbSize) {
        self.thumbSize = thumbSize
        switch thumbSize {
            case .large:
                targetSize = screenHeightInPixels()
            default:
                targetSize = CGFloat(thumbSize.rawValue)
        }
        memoryCache = MemoryCache(cacheLimit: thumbSize.inMemoryLimit)
        decodedCache = thumbSize.decodedCountLimit > 0
            ? DecodedImageCache(countLimit: thumbSize.decodedCountLimit, totalCostLimit: thumbSize.decodedCostLimit)
            : nil
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dirName = thumbSize == .large ? "large_\(Int(targetSize))" : "\(thumbSize.rawValue)"
        cacheDirectory = cachesDir.appendingPathComponent("ro.imagin.raw/\(dirName)")
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        Task {
            await evictDiskCacheIfNeeded()
        }
    }

    func getImage(for photo: PhotoItem) async -> IRImage? {
        await getImageWithInfo(for: photo).image
    }

    /// Same as `getImage` but also reports where the image came from and how long it took.
    func getImageWithInfo(for photo: PhotoItem, isPrefetch: Bool = false) async -> ImageLoadResult {
        let start = CFAbsoluteTimeGetCurrent()
        // Gain map (HDR) images can't go through the JPEG memory/disk caches (re-encoding drops the
        // HDR data), but the decoded image itself keeps it, so they use the decoded cache only.
        // The key includes the HDR switch so toggling it doesn't return images decoded the other way.
        let (key, isHDR) = cacheKey(for: photo)

        // 1. Decoded, display-ready image (current photo or a prefetched neighbour)
        if let decodedCache, let hit = await decodedCache.image(for: key, consumingPrefetch: !isPrefetch) {
            return ImageLoadResult(image: hit.image,
                                   origin: hit.wasPrefetched && !isPrefetch ? .precached : .decodedMemory,
                                   durationMs: Self.elapsedMs(since: start))
        }

        // 2. Load it, sharing the work with any load already in progress for this photo
        let entry = await inFlight.task(for: key, isPrefetch: isPrefetch) {
            Task { [self] in
                let result = await self.loadImage(for: photo, key: key, isHDR: isHDR, isPrefetch: isPrefetch)
                await self.inFlight.remove(key)
                return result
            }
        }
        var result = await entry.task.value
        result.joinedInFlight = entry.joined
        result.joinedPrefetch = entry.joinedPrefetch
        result.durationMs = Self.elapsedMs(since: start)
        return result
    }

    /// Returns the image only if it can be had without generating it from the original:
    /// the decoded memory cache, a load already in progress (awaited), and optionally the
    /// encoded memory/disk caches. Returns nil otherwise, without starting any work.
    /// - Parameter waitForInFlight: when false, a load in progress is not awaited (returns nil instead)
    func readyImageWithInfo(for photo: PhotoItem,
                            includeEncodedCaches: Bool,
                            waitForInFlight: Bool = true) async -> ImageLoadResult? {
        let start = CFAbsoluteTimeGetCurrent()
        let (key, isHDR) = cacheKey(for: photo)

        if let decodedCache, let hit = await decodedCache.image(for: key, consumingPrefetch: true) {
            return ImageLoadResult(image: hit.image,
                                   origin: hit.wasPrefetched ? .precached : .decodedMemory,
                                   durationMs: Self.elapsedMs(since: start))
        }
        if let existing = await inFlight.existingTask(for: key) {
            guard waitForInFlight else {
                return nil
            }
            var result = await existing.task.value
            result.joinedInFlight = true
            result.joinedPrefetch = existing.isPrefetch
            result.durationMs = Self.elapsedMs(since: start)
            return result
        }
        guard includeEncodedCaches, !isHDR else {
            return nil
        }
        let data: Data
        let origin: ImageOrigin
        if let memoryData = await memoryCache.getImageData(for: photo.path) {
            data = memoryData
            origin = .encodedMemory
        } else if photo.makeSource() is DiskPhotoSource, thumbSize.cacheLimit > 0, let diskData = loadFromDisk(for: photo.url) {
            await memoryCache.setImageData(diskData, for: photo.path)
            data = diskData
            origin = .disk
        } else {
            return nil
        }
        guard let image = Self.decodeImage(from: data) else {
            return nil
        }
        await storeDecoded(image, for: key, isPrefetch: false)
        return ImageLoadResult(image: image, origin: origin, durationMs: Self.elapsedMs(since: start))
    }

    /// Cache key of a photo. HDR (gain map) images include the HDR switch so toggling it
    /// doesn't return images decoded the other way.
    private func cacheKey(for photo: PhotoItem) -> (key: String, isHDR: Bool) {
        let isHDR = photo.hasGainMap && thumbSize != .s256
        let key = isHDR ? "hdr\(HDRSettings.shared.isEnabled ? 1 : 0):\(photo.path)" : photo.path
        return (key, isHDR)
    }

    /// Loads the photos ahead of time so they are ready in memory when displayed.
    /// Runs sequentially in the given order and stops as soon as the calling task is cancelled.
    func prefetch(_ photos: [PhotoItem]) async {
        for photo in photos {
            guard !Task.isCancelled else {
                RCLog("⏩ [Prefetch] cancelled")
                return
            }
            let result = await getImageWithInfo(for: photo, isPrefetch: true)
            RCLog("⏩ [Prefetch] \(photo.url.lastPathComponent): \(result.origin.rawValue), \(Self.format(result.durationMs))\(result.joinedInFlight ? " (joined in-flight load)" : "")")
        }
    }

    private func loadImage(for photo: PhotoItem, key: String, isHDR: Bool, isPrefetch: Bool) async -> ImageLoadResult {
        let source = photo.makeSource()

        if isHDR {
            let image: IRImage?
            switch thumbSize {
                case .s256:
                    image = await source.loadThumbnail(targetSize: targetSize)
                case .s1024, .large:
                    image = await source.loadPreview(targetSize: targetSize)
                case .full:
                    image = source.loadFullRes()
            }
            guard let image else {
                return ImageLoadResult(image: nil, origin: .failed)
            }
            await storeDecoded(image, for: key, isPrefetch: isPrefetch)
            return ImageLoadResult(image: image, origin: .generatedHDR)
        }

        let data: Data
        let origin: ImageOrigin

        if let memoryData = await memoryCache.getImageData(for: photo.path) {
            // 1. Encoded image in memory
            data = memoryData
            origin = .encodedMemory
        } else if source is DiskPhotoSource, thumbSize.cacheLimit > 0, let diskData = loadFromDisk(for: photo.url) {
            // 2. Encoded image in the disk cache
            await memoryCache.setImageData(diskData, for: photo.path)
            data = diskData
            origin = .disk
        } else {
            // 3. Generate the image
            let image: IRImage?
            switch thumbSize {
                case .s256:
                    image = await source.loadThumbnail(targetSize: targetSize)
                case .s1024, .large:
                    image = await source.loadPreview(targetSize: targetSize)
                case .full:
                    image = source.loadFullRes()
            }
            guard let image else {
                return ImageLoadResult(image: nil, origin: .failed)
            }
            guard let jpegData = image.bitmapRepresentation() else {
                // Encoding not available (iOS): keep the generated image as is
                await storeDecoded(image, for: key, isPrefetch: isPrefetch)
                return ImageLoadResult(image: image, origin: .generated)
            }
            // 4. Save it to disk (file-based sources only) and memory
            if source is DiskPhotoSource, thumbSize.cacheLimit > 0 {
                saveToDisk(jpegData, for: photo.url)
            }
            await memoryCache.setImageData(jpegData, for: photo.path)
            data = jpegData
            origin = .generated
        }

        guard let image = Self.decodeImage(from: data) else {
            return ImageLoadResult(image: nil, origin: .failed)
        }
        await storeDecoded(image, for: key, isPrefetch: isPrefetch)
        return ImageLoadResult(image: image, origin: origin)
    }

    private func storeDecoded(_ image: IRImage, for key: String, isPrefetch: Bool) async {
        guard let decodedCache else {
            return
        }
        await decodedCache.setImage(image, cost: Self.estimatedByteCost(of: image), isPrefetched: isPrefetch, for: key)
    }

    private static func elapsedMs(since start: CFAbsoluteTime) -> Double {
        (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    static func format(_ ms: Double) -> String {
        String(format: "%.0f ms", ms)
    }

    /// Decodes the JPEG data into a bitmap right away (instead of lazily at first draw),
    /// so displaying the image doesn't stall the main thread.
    private static func decodeImage(from data: Data) -> IRImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            return IRImage(data: data)
        }
        #if os(macOS)
        // Same point size NSImage(data:) would use (pixels scaled by the DPI)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpiWidth = (properties?[kCGImagePropertyDPIWidth] as? Double) ?? 72
        let dpiHeight = (properties?[kCGImagePropertyDPIHeight] as? Double) ?? 72
        let size = NSSize(width: Double(cgImage.width) * 72 / (dpiWidth > 0 ? dpiWidth : 72),
                          height: Double(cgImage.height) * 72 / (dpiHeight > 0 ? dpiHeight : 72))
        return IRImage(cgImage: cgImage, size: size)
        #else
        return IRImage(cgImage: cgImage)
        #endif
    }

    private static func estimatedByteCost(of image: IRImage) -> Int {
        #if os(macOS)
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(image.size.width * image.size.height * 4)
        #else
        if let cgImage = image.cgImage {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        #endif
    }

    func deleteThumbnail(for photo: PhotoItem) {
        let cacheUrl = cachedPhotoUrl(for: photo.url)
        try? FileManager.default.removeItem(at: cacheUrl)
        if let decodedCache {
            let path = photo.path
            Task {
                await decodedCache.removeImage(for: path)
                await decodedCache.removeImage(for: "hdr0:\(path)")
                await decodedCache.removeImage(for: "hdr1:\(path)")
            }
        }
    }

    func purgeCache(folderURL: URL) async {
        let cachedFolderUrl = cacheDir(folderUrl: folderURL)
        let cacheSubdirName = cachedFolderUrl.lastPathComponent
        // 1. delete the folder
        try? FileManager.default.removeItem(at: cachedFolderUrl)
        // 2. delete memory cache
        await memoryCache.purge()
        await decodedCache?.purge()
        // 3. delete access logs date
        var snapshot = await accessLogs.getSnapshot()
        snapshot.removeValue(forKey: cacheSubdirName)
        await accessLogs.saveSnapshot(snapshot)
    }

    private func loadFromDisk(for photoUrl: URL) -> Data? {
        let cacheUrl = cachedPhotoUrl(for: photoUrl)
        if let data = try? Data(contentsOf: cacheUrl) {
            return data
        }
        return nil
    }

    private func saveToDisk(_ jpegData: Data, for url: URL) {
        let cacheDir = cacheDir(photoUrl: url)
        let isNew = !FileManager.default.fileExists(atPath: cacheDir.path)
        if isNew {
            guard (try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)) != nil else {
                RCLog("Couldn't create cache folder for \(cacheDir.path)")
                return
            }
            registerCacheSubdirectory(cacheDir.lastPathComponent)
        }
        // Add jpg extension to the original file name
        let cachedPhotoUrl = cacheDir.appendingPathComponent("\(url.lastPathComponent).jpg")
        try? jpegData.write(to: cachedPhotoUrl)
    }

    private func registerCacheSubdirectory(_ subdirName: String) {
        Task {
            var snapshot = await accessLogs.getSnapshot()
            guard snapshot[subdirName] == nil else {
                return
            }
            snapshot[subdirName] = Date()
            await accessLogs.saveSnapshot(snapshot)
        }
    }

    /// Returns a cache folder of the form <album name>_<album path hash>
    func cachedPhotoUrl(for photoUrl: URL) -> URL {
        let cacheDir = cacheDir(photoUrl: photoUrl)
        return cacheDir.appendingPathComponent("\(photoUrl.lastPathComponent).jpg")
    }

    private func cacheDir(photoUrl: URL) -> URL {
        let folderUrl = photoUrl.deletingLastPathComponent()
        return cacheDir(folderUrl: folderUrl)
    }

    func cacheDir(folderUrl: URL) -> URL {
        let folderName = folderUrl.lastPathComponent
        let folderUrlHash = persistentHash(for: folderUrl.absoluteString)
        let dir = cacheDirectory.appendingPathComponent("\(folderName)_\(folderUrlHash)")
        return dir
    }

    private func persistentHash(for string: String) -> String {
        let hash = SHA256.hash(data: Data(string.utf8))
        return hash.compactMap {
            String(format: "%02x", $0)
        }.joined().prefix(8).description
    }

    private func totalDiskCacheSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func evictDiskCacheIfNeeded() async {
        let totalSize = totalDiskCacheSize()
        guard totalSize > thumbSize.cacheLimit else {
            return
        }

        var snapshot = await accessLogs.getSnapshot()
        let sorted = snapshot.sorted { $0.value < $1.value }
        let deleteCount = max(1, sorted.count / 3)// Delete one third of the old albums cache
        for (subdirName, _) in sorted.prefix(deleteCount) {
            snapshot.removeValue(forKey: subdirName)
        }

        for (subdirName, _) in sorted.prefix(deleteCount) {
            let subdirURL = cacheDirectory.appendingPathComponent(subdirName)
            try? FileManager.default.removeItem(at: subdirURL)
        }
        await accessLogs.saveSnapshot(snapshot)
    }
}
