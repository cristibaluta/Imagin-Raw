//
//  FileSystemMonitor.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 13.03.2026.
//
import Foundation
import Combine
#if os(macOS)
import AppKit

@MainActor
protocol FileSystemMonitorDelegate: AnyObject, Sendable {
    /// Media files or directories were created, removed, renamed or modified.
    func folderContentsDidChange(at urls: [URL])
    /// XMP/ACR sidecar files were created, removed, renamed or modified.
    func photoMetadataDidChange(forSidecarsAt urls: [URL])
    /// The system dropped or coalesced events for these paths; their content must be rescanned.
    func folderNeedsRescan(at urls: [URL])
}

// MARK: - FSEvents C callbacks

/// Object passed as the FSEvents context `info`. It is retained by the stream and holds the
/// monitor weakly, so the stream never keeps the monitor alive and late callbacks are no-ops.
private final class FileSystemMonitorRef: @unchecked Sendable {
    weak var monitor: FileSystemMonitor?
    init(_ monitor: FileSystemMonitor) { self.monitor = monitor }
}

private func fsEventsRetain(_ info: UnsafeRawPointer?) -> UnsafeRawPointer? {
    guard let info else { return nil }
    _ = Unmanaged<FileSystemMonitorRef>.fromOpaque(info).retain()
    return info
}

private func fsEventsRelease(_ info: UnsafeRawPointer?) {
    guard let info else { return }
    Unmanaged<FileSystemMonitorRef>.fromOpaque(info).release()
}

private func fsEventsCallback(streamRef: ConstFSEventStreamRef,
                              clientCallBackInfo: UnsafeMutableRawPointer?,
                              numEvents: Int,
                              eventPaths: UnsafeMutableRawPointer,
                              eventFlags: UnsafePointer<FSEventStreamEventFlags>,
                              eventIds: UnsafePointer<FSEventStreamEventId>) {
    guard let info = clientCallBackInfo else {
        return
    }
    let ref = Unmanaged<FileSystemMonitorRef>.fromOpaque(info).takeUnretainedValue()

    // Copy the event data out of the C buffers (kFSEventStreamCreateFlagUseCFTypes → CFArray of CFString)
    let cfArray = unsafeBitCast(eventPaths, to: CFArray.self)
    var events: [FileSystemMonitor.Event] = []
    events.reserveCapacity(numEvents)
    for i in 0..<numEvents {
        guard let value = CFArrayGetValueAtIndex(cfArray, i) else { continue }
        let path = unsafeBitCast(value, to: CFString.self) as String
        events.append(FileSystemMonitor.Event(path: path, flags: eventFlags[i]))
    }

    // The stream is scheduled on the main queue, so we are already on the main actor.
    MainActor.assumeIsolated {
        ref.monitor?.handle(events: events)
    }
}

// MARK: - FileSystemMonitor

/// Watches folders with FSEvents. All state is main-actor isolated and the stream delivers its
/// events on the main queue, so no mutable state is shared across threads.
@MainActor
final class FileSystemMonitor {

    struct Event: Sendable {
        let path: String
        let flags: FSEventStreamEventFlags
    }

    /// A monitored root. FSEvents reports canonical paths (symlinks resolved, e.g. `/private/var`),
    /// so we keep both and translate event paths back to the path the app knows about.
    private struct Root {
        let path: String
        let realPath: String
    }

    /// Owns the FSEventStream so it is torn down when the monitor is deallocated.
    private final class StreamHolder: @unchecked Sendable {
        var stream: FSEventStreamRef?

        func stop() {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }

        deinit {
            stop()
        }
    }

    weak var delegate: FileSystemMonitorDelegate?

    private var roots: [Root] = []
    private let streamHolder = StreamHolder()
    private var isRestartScheduled = false

    private let fileChangeSubject = PassthroughSubject<URL, Never>()
    private let sidecarChangeSubject = PassthroughSubject<URL, Never>()
    private let rescanSubject = PassthroughSubject<URL, Never>()
    private var cancellables = Set<AnyCancellable>()

    /// FSEvents coalescing latency, in seconds.
    private let latency: CFTimeInterval = 0.5

    init() {
        // Media/directory changes: buffer events for 300ms, then deliver one deduplicated batch.
        fileChangeSubject
            .collect(.byTime(DispatchQueue.main, .milliseconds(300)))
            .sink { [weak self] urls in
                guard let self, !urls.isEmpty else { return }
                self.delegate?.folderContentsDidChange(at: FileSystemMonitor.unique(urls))
            }
            .store(in: &cancellables)

        // Sidecars: external apps often write many sidecars in a burst (batch rating),
        // so collect all of them instead of keeping only the last one.
        sidecarChangeSubject
            .collect(.byTime(DispatchQueue.main, .seconds(1)))
            .sink { [weak self] urls in
                guard let self, !urls.isEmpty else { return }
                self.delegate?.photoMetadataDidChange(forSidecarsAt: FileSystemMonitor.unique(urls))
            }
            .store(in: &cancellables)

        rescanSubject
            .collect(.byTime(DispatchQueue.main, .milliseconds(300)))
            .sink { [weak self] urls in
                guard let self, !urls.isEmpty else { return }
                self.delegate?.folderNeedsRescan(at: FileSystemMonitor.unique(urls))
            }
            .store(in: &cancellables)
    }

    // MARK: Public API

    func startMonitoring(url: URL) {
        let path = FileSystemMonitor.normalized(url.path)
        guard !roots.contains(where: { $0.path == path }) else {
            return
        }
        roots.append(Root(path: path, realPath: FileSystemMonitor.realPath(path)))
        // Coalesce restarts: adding N folders in a row (e.g. at launch) recreates the stream once.
        scheduleRestart()
    }

    func stopMonitoring(url: URL) {
        let path = FileSystemMonitor.normalized(url.path)
        guard let index = roots.firstIndex(where: { $0.path == path }) else {
            return
        }
        roots.remove(at: index)
        // Restart immediately so we stop watching right away (e.g. a volume about to unmount).
        restartStream()
    }

    func stopAllMonitoring() {
        roots.removeAll()
        isRestartScheduled = false
        streamHolder.stop()
    }

    // MARK: Stream lifecycle

    private func scheduleRestart() {
        guard !isRestartScheduled else { return }
        isRestartScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRestartScheduled else { return }
            self.restartStream()
        }
    }

    private func restartStream() {
        isRestartScheduled = false
        streamHolder.stop()
        guard !roots.isEmpty else { return }

        let pathsArray = roots.map(\.path) as CFArray
        let info = Unmanaged.passRetained(FileSystemMonitorRef(self)).toOpaque()
        // The stream takes its own reference through `fsEventsRetain`; drop ours when done,
        // whether or not the stream could be created (no leak on failure).
        defer { Unmanaged<FileSystemMonitorRef>.fromOpaque(info).release() }

        var context = FSEventStreamContext(
            version: 0,
            info: info,
            retain: fsEventsRetain,
            release: fsEventsRelease,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagWatchRoot
        )

        guard let stream = FSEventStreamCreate(
            nil,
            fsEventsCallback,
            &context,
            pathsArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            RCLog("⚠️ FileSystemMonitor: FSEventStreamCreate failed for \(roots.map(\.path))")
            return
        }

        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        guard FSEventStreamStart(stream) else {
            RCLog("⚠️ FileSystemMonitor: FSEventStreamStart failed")
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        streamHolder.stream = stream
    }

    // MARK: Event handling

    fileprivate func handle(events: [Event]) {
        for event in events {
            guard let path = monitoredPath(for: event.path) else { continue }
            let url = URL(fileURLWithPath: path)
            let flags = event.flags

            if FileSystemMonitor.needsRescan(flags) {
                rescanSubject.send(url)
                continue
            }
            if FileSystemMonitor.isRelevantChange(at: url, flags: flags) {
                fileChangeSubject.send(url)
            }
            if FileSystemMonitor.isSidecarChange(at: url, flags: flags) {
                sidecarChangeSubject.send(url)
            }
        }
    }

    /// Returns the event path expressed with the monitored root path the app uses,
    /// or nil if the event is outside every monitored root.
    private func monitoredPath(for eventPath: String) -> String? {
        let eventPath = FileSystemMonitor.normalized(eventPath)
        for root in roots {
            if FileSystemMonitor.isPath(eventPath, inside: root.path) {
                return eventPath
            }
            if root.realPath != root.path, FileSystemMonitor.isPath(eventPath, inside: root.realPath) {
                return root.path + String(eventPath.dropFirst(root.realPath.count))
            }
        }
        return nil
    }

    // MARK: Event classification

    nonisolated private static func needsRescan(_ flags: FSEventStreamEventFlags) -> Bool {
        has(flags, kFSEventStreamEventFlagMustScanSubDirs)
            || has(flags, kFSEventStreamEventFlagUserDropped)
            || has(flags, kFSEventStreamEventFlagKernelDropped)
            || has(flags, kFSEventStreamEventFlagRootChanged)
    }

    nonisolated private static func isRelevantChange(at url: URL, flags: FSEventStreamEventFlags) -> Bool {
        // Sidecars are handled by isSidecarChange — never trigger a content reload
        if isSidecar(url) {
            return false
        }

        let isCreated  = has(flags, kFSEventStreamEventFlagItemCreated)
        let isRemoved  = has(flags, kFSEventStreamEventFlagItemRemoved)
        let isRenamed  = has(flags, kFSEventStreamEventFlagItemRenamed)
        let isModified = has(flags, kFSEventStreamEventFlagItemModified)

        if has(flags, kFSEventStreamEventFlagItemIsDir) {
            return isCreated || isRemoved || isRenamed
        }
        let isMediaFile = FilesExtensions.isImageFile(url) || FilesExtensions.isMovieFile(url)
        // Modified: media overwritten in place by an external editor
        return isMediaFile && (isCreated || isRemoved || isRenamed || isModified)
    }

    nonisolated private static func isSidecarChange(at url: URL, flags: FSEventStreamEventFlags) -> Bool {
        guard isSidecar(url), !has(flags, kFSEventStreamEventFlagItemIsDir) else {
            return false
        }
        return has(flags, kFSEventStreamEventFlagItemCreated)
            || has(flags, kFSEventStreamEventFlagItemRemoved)
            || has(flags, kFSEventStreamEventFlagItemRenamed)
            || has(flags, kFSEventStreamEventFlagItemModified)
    }

    // MARK: Helpers

    nonisolated private static func has(_ flags: FSEventStreamEventFlags, _ flag: Int) -> Bool {
        flags & FSEventStreamEventFlags(flag) != 0
    }

    nonisolated private static func isSidecar(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "xmp" || ext == "acr"
    }

    /// True if `path` is `root` or lies inside it (path-component boundary, so `/a/bc` is not inside `/a/b`).
    nonisolated private static func isPath(_ path: String, inside root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    nonisolated private static func normalized(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    nonisolated private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return normalized(String(cString: resolved))
    }

    nonisolated private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }
}

#elseif os(iOS)
class FileSystemMonitor {
    func startMonitoring(url: URL) {
    }
    func stopMonitoring(url: URL) {
    }
    func stopAllMonitoring() {
    }
}
#endif
