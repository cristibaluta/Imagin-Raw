# FileSystemMonitor – Bug Report

File: `Imagin Raw/app/model/FileSystemMonitor.swift`

> **Status: all issues below were fixed.** Summary of the fix:
> - Monitor is `@MainActor`; the FSEvents stream is scheduled on the main queue (no data races).
> - Static registry removed; the stream context holds a weak ref box retained/released by FSEvents
>   (no retain cycle, no leak if stream creation fails). Stream is owned by a holder that stops it on deinit.
> - Sidecar detection limited to `.xmp`/`.acr` files; sidecar changes are batched (`collect`) and
>   delivered as `[URL]` via `FileSystemModel.photoMetadataDidChangeSubject` (`onReceive` in `ThumbGridView`).
> - Path matching uses component boundaries and also matches the symlink-resolved root path.
> - `MustScanSubDirs` / dropped / `RootChanged` events trigger `folderNeedsRescan(at:)`; `WatchRoot` enabled.
> - In-place modifications of media files are now reported.
> - Stream restarts are coalesced when adding several folders.

---

## 1. Retain cycle: monitors are never deallocated (High)

```swift
nonisolated(unsafe) private static var monitors: [Int: FileSystemMonitor] = [:]
```

The static registry holds a **strong** reference to every monitor. Since `init()` registers `self`,
the reference count never drops to zero and `deinit` is never called. As a result:

- `stopAllMonitoring()` in `deinit` never runs → the FSEventStream keeps running forever.
- The Combine subscriptions are never cancelled.

**Fix:** store weak boxes in the registry (e.g. `struct WeakBox { weak var value: FileSystemMonitor? }`),
or explicitly unregister in a `invalidate()` method. Even better, drop the registry entirely and pass
`Unmanaged.passUnretained(self).toOpaque()` as the context `info`.

---

## 2. `deinit` mutates the registry without the lock (Medium)

```swift
deinit {
    stopAllMonitoring()
    FileSystemMonitor.monitors.removeValue(forKey: monitorId)
}
```

Every other access goes through `registryLock`, but `deinit` bypasses it. `getMonitor(id:)` is called
from the FSEvents dispatch queue (`.utility`), so this is a data race.

**Fix:** call `FileSystemMonitor.unregister(id: monitorId)`. Also unregister *before* stopping the stream
(or stop the stream first and then unregister – both happen synchronously, but the lock is required).

---

## 3. Data race on `monitoredPaths` (Medium)

The FSEvents callback runs on `DispatchQueue.global(qos: .utility)` and calls
`isRelevantChange` / `isSidecarChange`, which read `monitoredPaths`. Meanwhile
`startMonitoring` / `stopMonitoring` mutate the array from the main thread
(e.g. on volume mount/unmount). Swift arrays are not thread‑safe → possible crash / corrupted reads.

**Fix:** schedule the stream on `DispatchQueue.main`, or protect `monitoredPaths` with a lock, or
snapshot the paths into an immutable value captured per stream.

---

## 4. `isSidecarChange` does not filter by extension (High)

```swift
func isSidecarChange(at url: URL, flags: FSEventStreamEventFlags) -> Bool {
    ...
    return isFileCreated || isFileModified || isFileRemoved || isFileRenamed
}
```

Despite the name, **every** create/modify/remove/rename event (images, videos, `.DS_Store`,
directories, temp files, etc.) is sent to `sidecarChangeSubject`. Consequences:

- `photoMetadataDidChange` / `reloadMetadata(forSidecar:)` is called with non‑sidecar URLs.
- Because it matches photos by base name, editing `IMG_1.jpg` or even creating `IMG_1.tmp`
  forces an EXIF reload of `IMG_1.*`.
- Noise from unrelated files constantly resets the debounce (see #5), delaying or starving
  real sidecar updates.

**Fix:** only accept `xmp` / `acr` (case‑insensitive) files and ignore directory events.

---

## 5. `debounce` drops sidecar changes for other photos (High)

```swift
sidecarChangeSubject
    .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
```

`debounce` emits only the **last** value in the window. If Lightroom/Bridge/darktable writes
sidecars for 50 photos (e.g. batch rating), only the last photo's metadata gets reloaded;
the other 49 are silently lost. With constant activity in the folder (see #4) it may never fire.

**Fix:** use `collect(.byTime(...))` (like the file change pipeline) and deduplicate, then let the
delegate process a list of URLs (`photoMetadataDidChange(forPhotosAt: [URL])`).

---

## 6. Repeated changes to the same sidecar are ignored downstream (Medium)

The delegate stores the URL in `@Published var photoMetadataDidChangeURL` and `ThumbGridView`
reacts with `.onChange(of:)`. If the same `.xmp` changes twice in a row, the value is equal and
`onChange` does **not** fire, so the second edit is never reflected.

**Fix:** publish via a `PassthroughSubject` (like `photoFileDidChangeSubject`) or wrap the URL in a
value with a unique id/timestamp. Fixing #5 (sending arrays) is a good opportunity to change this.

---

## 7. Path prefix check matches sibling folders (Low)

```swift
let isInMonitoredPath = monitoredPaths.contains { pathString.hasPrefix($0) }
```

`/Users/me/Photos2/a.jpg` matches monitored path `/Users/me/Photos`. Also FSEvents may report
resolved paths (`/private/var/...` vs `/var/...`, firmlinks, different case on case‑insensitive
volumes), so legitimate events can fail the check.

**Fix:** compare `path == root || path.hasPrefix(root + "/")`, using standardized /
symlink‑resolved paths for both sides.

---

## 8. Dropped / coalesced event flags are not handled (Medium)

The flags `kFSEventStreamEventFlagMustScanSubDirs`, `kFSEventStreamEventFlagUserDropped`,
`kFSEventStreamEventFlagKernelDropped` and `kFSEventStreamEventFlagRootChanged` are ignored.
When the system drops events (heavy I/O, large copies from a card) the UI silently goes out of
sync, and if the monitored root is renamed/deleted nothing happens.

**Fix:** on these flags, send a "full rescan" signal for the affected path (e.g. send the folder URL,
which `folderContentsDidChange` already treats as a full reload). Consider adding
`kFSEventStreamCreateFlagWatchRoot`.

---

## 9. In-place modifications of media files are ignored (Low)

`isRelevantChange` only checks created/removed/renamed. An image overwritten in place
(e.g. edited and saved by an external editor) only emits `ItemModified`, so thumbnails / cache are
not refreshed (only the accidental sidecar path from #4 reloads EXIF, not the image).

**Fix:** include `kFSEventStreamEventFlagItemModified` for media files (or handle it separately to
invalidate the thumbnail cache).

---

## 10. Context pointer leaks if stream creation fails (Low)

`contextPtr` is allocated before `FSEventStreamCreate`. If that call returns `nil`, the `release`
callback is never invoked and the pointer leaks.

**Fix:** deallocate `contextPtr` when `eventStream == nil`, or use `Unmanaged` as suggested in #1.

---

## 11. Misleading comment on the throttling pipeline (Low)

The comment says *"fire immediately, then at most once per 0.3s per URL"* but
`collect(.byTime(..., 300ms))` buffers and emits batches **after** the window – nothing fires
immediately and there is no per‑URL throttling, only per‑batch deduplication. Combined with the
FSEvents latency of `1.0`s, the actual delay is ~1.3s. Either update the comment or the code.

---

## 12. Unnecessary stream restarts (Low)

`startMonitoring(url:)` stops and recreates the stream for each added path. At launch
`loadBookmarkedFoldersFromUserDefaults` calls it once per bookmark, so the stream is torn down and
recreated N times. `stopMonitoring` behaves the same. Consider a batch API
(`startMonitoring(urls:)`) or deferring the restart to the next run loop.

---

## 13. Swift concurrency isolation issues (Low)

- `FileSystemMonitorDelegate` is `@MainActor`, but `FileSystemMonitor` is non‑isolated and reads
  `self?.delegate` inside a Combine sink; this compiles only because the sink happens to run on the
  main queue. Marking the class `@MainActor` (with a `nonisolated` C callback) makes this explicit.
- `Task { @MainActor in ... }` inside a sink already running on `DispatchQueue.main` adds an extra
  hop and can reorder deliveries relative to other main-thread work; `MainActor.assumeIsolated`
  is sufficient.
