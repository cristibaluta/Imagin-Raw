//
//  PhotoIdentifiable.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 04.07.2026.
//

import Foundation

/// Adapts the async `PhotoCacheManager` to a PHCachingImageManager-style,
/// block-based API suitable for driving a UICollectionView with prefetching.
final class IRCachingImageManager: @unchecked Sendable {

    private let cacheManager: PhotoCacheManager
    /// Prefetches only. Display requests are kept out, so cancelling a prefetch can't drop them.
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let lock = NSLock()

    init(cacheManager: PhotoCacheManager) {
        self.cacheManager = cacheManager
    }

    /// Requests the image for a photo, calling `completion` on the main thread.
    /// Mirrors PHImageManager.requestImage(for:...completion:).
    /// Requests are never cancelled: cells ignore images of photos they no longer show,
    /// and requests for the same photo share one load inside PhotoCacheManager.
    @discardableResult
    func requestImage(for photo: PhotoItem, completion: @escaping @Sendable (IRImage?) -> Void) -> UUID {
        let cacheManager = self.cacheManager

        Task {
            let image = await cacheManager.getImage(for: photo)
            DispatchQueue.main.async {
                completion(image)
            }
        }

        return photo.id
    }

    /// Starts caching images for the given photos ahead of time.
    /// Mirrors PHCachingImageManager.startCachingImages(for:...).
    func startCachingImages(for photos: [PhotoItem]) {
        let cacheManager = self.cacheManager
        for photo in photos {
            let id = photo.id

            let alreadyRunning = lock.withLock {
                tasks[id] != nil
            }

            // Don't restart if already in flight from a previous prefetch.
            guard !alreadyRunning else {
                continue
            }

            let workTask = Task { [weak self] in

                _ = await cacheManager.getImage(for: photo)

                guard let self, !Task.isCancelled else {
                    return
                }
                // Only clear if this task is still the one registered for id.
                _ = self.lock.withLock {
                    self.tasks.removeValue(forKey: id)
                }
            }

            lock.withLock {
                tasks[id] = workTask
            }
        }
    }

    /// Stops caching (cancels) images for the given photos.
    /// Mirrors PHCachingImageManager.stopCachingImages(for:...).
    func stopCachingImages(for photos: [PhotoItem]) {
        let tasksToCancel = lock.withLock {
            photos.compactMap { tasks.removeValue(forKey: $0.id) }
        }
        tasksToCancel.forEach { $0.cancel() }
    }

    func stopCachingImagesForAllAssets() {
        lock.lock()
        let all = tasks
        tasks.removeAll()
        lock.unlock()
        all.values.forEach { $0.cancel() }
    }
}
