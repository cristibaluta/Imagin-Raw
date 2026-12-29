import Foundation

/// Access to a photo's `.xmp` and `.acr` sidecars from the sandbox.
///
/// The user grants access to the RAW only. A file presenter whose `primaryPresentedItemURL` is the
/// RAW makes the sidecar a related item, which the sandbox allows because the app's Info.plist
/// declares `xmp` and `acr` with `NSIsRelatedItemType`. Every access goes through a coordinator.
final class Sidecars {
    let photoURL: URL
    let xmpURL: URL
    let acrURL: URL
    private let xmpPresenter: RelatedItemPresenter
    private let acrPresenter: RelatedItemPresenter

    init(photoURL: URL) {
        self.photoURL = photoURL
        let base = photoURL.deletingPathExtension()
        xmpURL = base.appendingPathExtension("xmp")
        acrURL = base.appendingPathExtension("acr")
        xmpPresenter = RelatedItemPresenter(primary: photoURL, related: xmpURL)
        acrPresenter = RelatedItemPresenter(primary: photoURL, related: acrURL)
        NSFileCoordinator.addFilePresenter(xmpPresenter)
        NSFileCoordinator.addFilePresenter(acrPresenter)
    }

    deinit {
        NSFileCoordinator.removeFilePresenter(xmpPresenter)
        NSFileCoordinator.removeFilePresenter(acrPresenter)
    }

    /// `nil` when the sidecar doesn't exist.
    func readXMP() throws -> Data? {
        try read(xmpURL, presenter: xmpPresenter)
    }

    func readACR() throws -> Data? {
        try read(acrURL, presenter: acrPresenter)
    }

    func writeXMP(_ data: Data) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: xmpPresenter)
            .coordinate(writingItemAt: xmpURL, options: .forReplacing, error: &coordinationError) { url in
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    // An atomic write needs a temporary file next to the sidecar, which the sandbox
                    // may refuse; write in place instead.
                    do { try data.write(to: url) } catch { writeError = error }
                }
            }
        if let error = coordinationError ?? writeError { throw error }
    }

    private func read(_ url: URL, presenter: NSFilePresenter) throws -> Data? {
        var coordinationError: NSError?
        var result: Result<Data?, Error> = .success(nil)
        NSFileCoordinator(filePresenter: presenter)
            .coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
                guard FileManager.default.fileExists(atPath: url.path) else { return }
                result = Result { try Data(contentsOf: url) }
            }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}

private final class RelatedItemPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let primaryPresentedItemURL: URL?
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()

    init(primary: URL, related: URL) {
        primaryPresentedItemURL = primary
        presentedItemURL = related
    }
}
