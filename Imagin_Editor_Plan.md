# Imagin Editor: implementation plan

A small Adobe Camera Raw (ACR) style editor, shipped as a separate app inside Imagin Raw and selectable from the top-right "Open in" picker. It has basic sliders and filters with a preset library, reads and writes XMP, and applies the embedded LUT. macOS only, **RAW files only** in v1 (JPEG later, section 8.1).

**Built first:** the SwiftXMP package (`SwiftXMP_Plan.md`). It covers XMP, `.acr` and table parsing and writing (sections 4 and 5.1 here).

## Status

**SwiftXMP** (`../SwiftXMP`): XMP read and patch-in-place write, `crs:Table_<ID>` decode and encode, `.cube` import and export, `DevelopSettings` (the v1 sliders, parametric and point curves), `Look`, `Preset` (parse; `applyLook`, `setLookAmount`, `apply` with stubbed-look resolution), and an `.acr` reader. 141 tests pass. All 621 RNI presets parse and apply; all 189 look tables decode and every stubbed look resolves.

**Imagin Editor** (target in `Imagin Raw.xcodeproj`, folder `Imagin Editor/`):
- Embedded in `Imagin Raw.app/Contents/Helpers`, own bundle ID `ro.imagin.raw.editor`, own sandbox. Listed first in the "Open in" picker; with a mixed selection only RAW files go to it.
- Opens RAWs from Imagin Raw, Finder or File > Open; previous/next across the opened files.
- Reads the `.xmp` and `.acr` through related-item file presenters, and renders the user's sliders plus the look (values, curves and RGB table).
- Sliders: Temperature, Tint, Exposure, Contrast, Highlights, Shadows, Whites, Blacks, Vibrance, Saturation, and the four parametric curve regions. Double-click a label to reset; Reset All; `\` toggles the original.
- Saves only when **Done** is pressed (toolbar, ⌘↩), then closes. Closing the window or quitting discards the edits. Edits of each photo are kept in memory while switching photos, and Done writes all of them. Each sidecar is reread first, so ratings or labels changed meanwhile by Imagin Raw are kept. A sidecar that can't be parsed is never written.
- Lists the settings it doesn't render ("Not Rendered").
- Preset library (5.4, first version): File > Import Presets… (⇧⌘I) or the + in the Presets sidebar. Files and folders are copied to `Application Support/Presets` in the container, keeping subfolders; files that aren't presets are skipped and a re-import gets a " 2" suffix. The sidebar lists the folders; clicking a preset applies it, a checkmark marks the current look; Remove Look in the Look section. Show in Finder and Move to Trash in the context menu.
- The sidecar is edited in memory, so presets can set any `crs:` key; saving writes only the `crs:` keys that changed since the last read or save.
- Tested on `P6031048.ORF` with the Kodak Ultramax look: values, look and table load, and opening without edits leaves the `.xmp` byte-identical.

**Not done yet:** calibration (everything rendered is an uncalibrated Core Image approximation), look Amount slider, writing `.acr` (applied look tables go into the `.xmp` as `crs:Table_<MD5>`, the Camera Raw 14 layout, which Camera Raw still reads), `.cube` import, `index.json` (groups, favourites, rename, search), duplicate detection, hover preview, gamut "extend", histogram, zoom and pan, undo, export, thumbnails in Imagin Raw.

## 0. Read this first

**What "same effect as ACR" can mean.** Adobe does not publish the maths behind its sliders or its camera profiles. Highlights, Shadows and Clarity also adapt to the content of each image. A pixel-identical result is not a realistic target. The plan aims for a *measured, close match*: render the same photo in ACR and in our editor, compare them, and tune until the difference is below an agreed limit.

**The LUT part can be followed precisely.** Adobe's DNG SDK source contains the format of the tables embedded in XMP (section 5).

**Assumptions (correct any that are wrong)**
- "Filters" means look profiles like your `Polaroid_690_muted_profile.xmp` (section 5.0), plus presets and plain `.cube` files.
- The match target is the current ACR process version (`crs:ProcessVersion`, the "2012" slider set).
- You have an Adobe licence for producing reference renders.

## 1. What the current code gives us

| Area | Today | What changes |
|---|---|---|
| "Open in" menu (`MainView.primaryActionToolbarItems`) | Lists apps found by Spotlight in `ExternalAppManager` | Add the built-in editor as a fixed first entry |
| Opening (`ExternalAppManager.openPhotos`) | `NSWorkspace.open`; double-click in the grid uses it too | Works as is once the editor is an entry |
| XMP (`XmpParser`) | Rating, label, EXIF; reads only the first `rdf:Description`; rewrites that tag with regex | Add a separate, namespace-aware develop-settings reader/writer |
| Sidecar watching (`FileSystemMonitor`) | Already reacts to `.xmp` and `.acr` | Reuse it to refresh thumbnails |
| Edited badge (`xmp.hasEdits`) | True if the file contains `crs:` | Works for our output |
| RAW decode (`RawWrapper`) | LibRaw, 8-bit sRGB, half size | Not enough for editing; new decode path |
| Sandbox | User-selected files, app-scoped bookmarks | Helper app needs access to the photo **and** its `.xmp` and `.acr` |

## 2. Architecture

```
Imagin Raw.app
└── Contents/Helpers/Imagin Editor.app      (own bundle ID, own sandbox)

Swift packages
  SwiftXMP      XMP and .acr read/write, settings model, Adobe tables, .cube   (macOS + iOS)
  EditRender    Core Image / Metal pipeline                  (depends on SwiftXMP; from M7)

Imagin Raw      links both (to show edits in thumbnails and previews)
Imagin Editor   links both + SwiftUI interface
```

One render code path for both apps, so a thumbnail never disagrees with the editor. **For now** the render code lives in the editor target (`Imagin Editor/render/`); it moves to `EditRender` when Imagin Raw needs it for thumbnails (M7).

`DevelopSettings` is the single source of truth: a `Codable` struct with one optional field per supported `crs:` key, plus the selected look. UI, XMP and renderer all use it.

## 3. Phase 0: prove the risky parts (do before building UI)

0. **Upload the first samples (you).** At the start of the work, export `P9061006.ORF` from Camera Raw twice: as saved, and with the look removed. 1500 px on the long edge, maximum-quality JPEG in sRGB, no output sharpening, otherwise identical settings. Upload both. They give the first check of the look (table and curves) and of the base render.
1. **Collect test material**: 20–30 RAWs across your cameras (include Lumix, Olympus, Sony, Canon), plus high-key, low-key, mixed light and skin tones.
2. **Collect real XMP files**: sidecars saved by ACR/Lightroom and the filter files you want to support.
3. **Render references**: in ACR, export 16-bit TIFF for (a) all sliders at zero, (b) each slider alone at several values, such as -100, -50, +50, +100 (adjusted to the slider's range), (c) some combinations. Keep the XMP for each.
4. **Build a command-line harness** that renders RAW + XMP and reports ΔE2000 (median and 95th percentile) against the reference, with a difference image.
5. **Choose the RAW decoder** by testing both against the zero-slider references:

| Option | For | Against |
|---|---|---|
| `CIRAWFilter` (Apple) | GPU, fast, built-in white balance and exposure, `linearSpaceFilter` hook | Apple's own look and camera support; results can change with decoder version |
| LibRaw 16-bit linear (already in the app) | Full control, stable | You write colour conversion, white balance and denoise; slower |

Start with `CIRAWFilter` with `boostAmount = 0`, pin `decoderVersion`, and keep it behind a `RawSource` protocol so LibRaw can replace it.

6. **Decode one embedded table** and compare the result with ACR (section 5).

**Exit gate:** a written decision on the decoder, and a baseline ΔE you consider close enough to continue. If the zero-slider image is far off, no slider tuning will fix it.

## 4. Phase 1: XMP read and write

**Keys for v1**

| Slider | RAW key | ACR range |
|---|---|---|
| Temperature | `crs:Temperature` | 2000 to 50000 K |
| Tint | `crs:Tint` | -150 to 150 |
| Exposure | `crs:Exposure2012` | -5.00 to 5.00 |
| Contrast | `crs:Contrast2012` | -100 to 100 |
| Highlights | `crs:Highlights2012` | -100 to 100 |
| Shadows | `crs:Shadows2012` | -100 to 100 |
| Whites | `crs:Whites2012` | -100 to 100 |
| Blacks | `crs:Blacks2012` | -100 to 100 |
| Vibrance | `crs:Vibrance` | -100 to 100 |
| Saturation | `crs:Saturation` | -100 to 100 |

**Steps**
1. Parse with SwiftXMP (not `XMLDocument`, which is macOS only), by namespace URI, not regex. Accept values written as attributes or as child elements. Handle nested structures (`crs:Look`, its parameters, `rdf:Seq` curves).
2. A missing key means "default". Read `crs:WhiteBalance` (`As Shot` or `Custom`) and `crs:ProcessVersion`.
3. Write by **changing only our keys** in the existing document. Preserve everything else: masks, crop, curves, unknown namespaces.
4. Match ACR's value formatting (for example `+0.50`, `+25`). Set `HasSettings`, `ProcessVersion`, and `WhiteBalance="Custom"` when temperature or tint changes.
5. Write atomically, debounced, and coordinated with `NSFileCoordinator`.
6. Make rating and label updates use the same writer. The current formatter rebuilds the description tag with regex, which is risky on ACR files containing develop data.
7. Tests: open → save without edits changes nothing meaningful; our files open correctly in ACR; ACR files survive a rating change.

**Curves:** read `crs:Parametric*` and `crs:ToneCurvePV2012*` and render them in v1, because looks use them. No curve editor yet.

**Out of scope for v1:** `.acr` content other than look tables (see 5.0.1), masks, crop, curve editing, HSL, sharpening, noise reduction. Show a badge when a photo has settings we do not render.

## 5. Phase 2: LUT tables and filters

### 5.0 Your example: Polaroid 690 muted

It is a **look profile** (`crs:PresetType="Look"`, process version 11.0), not a slider preset. A table alone will not reproduce it. It needs all of these:

| Part | Values in the file | Needed |
|---|---|---|
| Tone | Highlights -20, Shadows +10 | Yes |
| Colour | Saturation -5, Vibrance -10 | Yes |
| Parametric curve | Darks -5, Lights -20, Highlights -15; splits 11 / 37 / 76 | Yes, **new in v1** |
| Point curve | (0,0), (128,128), (255,251); R, G, B are straight | Yes, **new in v1** |
| RGB table | 3D, 32 points per side, Adobe RGB, gamma 2.2, gamut "extend", amount 0 to 2 | Yes |
| HSL, split toning, calibration, Clarity, Texture | All zero | Parse; label as unsupported if another look uses them |

**Decoding was tested on this file** with a Python script following section 5.1: 236,183 characters became a 196,652-byte record, the decompressed size matched, no bytes were left over, and the colours are plausible (black lifts to a blue-green grey; mid-grey turns cool). It has not been compared with an ACR render, or run through SwiftCube.

**The table ID:** the preset declares `C722AAB8…`, but the MD5 of its data is `35E60E09…`, and Camera Raw writes `35E60E09…` into the sidecar. So identify tables by the MD5 of their content, and do not reject a preset whose declared ID differs.

### 5.0.1 What Camera Raw saved for P9061006.ORF

**Sidecar `.xmp`**
- The user's sliders stay at zero. The look sits in `crs:Look`, with `crs:Name`, `crs:Amount="1"`, and its values and curves under `crs:Parameters`. This confirms the two layers.
- `crs:Look/.../crs:RGBTable` holds only the ID. The table data is **not** in the XMP.
- A `crs:Preset` block is also written. Preserve it.
- The base rendering is `crs:CameraProfile="Adobe Standard"`, process version 15.4, white balance As Shot (5350 K, tint +20).
- Also active: lens profile (embedded in the camera file, with distortion parameters), sharpening 40, colour noise reduction 25.

**Companion `.acr`** holds the table. Layout read from this one file (offsets in bytes, little-endian):

| Offset | Content |
|---|---|
| 0 | `ACR\0` |
| 4 | uint32 = 1 (probably a version) |
| 8 | `ORF\0` |
| 12 | uint32 = 1 (possibly the entry count), then uint32 = 0 |
| 20 | 16-byte MD5 of the decompressed table |
| 36 | uint32 block length (188,946), then uint32 = 0 |
| 44 | uint32 block offset (52), then uint32 = 0 |
| 52 | the block: uncompressed size + zlib stream, then 2 bytes of padding |

**This file contains only the look table.** The 52-byte header, the 188,946-byte table block and 2 padding bytes make up all 189,000 bytes. It has no slider values or masks; those settings are in the `.xmp`. It was created because a look with a table was applied. Adobe also uses `.acr` for other large data, such as AI masks, so other files may hold more. Moving basic sliders alone should not need one (confirm with a slider-only save).

The block is byte for byte what the preset's base85 text decodes to.

**Verified on more files** from `~/Pictures` (read by `ACRFile` in SwiftXMP):
- The bytes at 8 are the RAW type (`ORF\0`); they are zero in Adobe's own `Previous.acr`.
- The uint32 at 12 is the **entry count**. From offset 20 there is one 32-byte record per entry: MD5 (16 bytes), uint64 length, uint64 offset. The first block starts after the records (`P9030502.acr` has 4 entries, first block at 0x94 = 20 + 4 × 32).
- Each block is a uint32 uncompressed size and a zlib stream, followed by padding.
- Most files have one entry, the look table. The extra entries are probably masks; they are not decoded yet.
- Camera Raw 14 still kept tables in the XMP as `crs:Table_<ID>`; newer versions put them in the `.acr`. The editor looks in the XMP first, then the `.acr`.

Therefore v1 must **read `.acr`** (done) to show a look from a sidecar, and **write it** (not done) when applying one. Keep any entries it does not understand, and check that Camera Raw opens what we write. Imagin Raw already moves, renames and trashes `.acr` with its photo.

**How a look behaves:** its values apply underneath the user's sliders, which stay where they are, and one Amount control sets its strength. So the renderer keeps two layers, user settings and look settings. Measure in ACR how the layers combine and what Amount scales.

**Current assumption in the editor** (to measure): the look's slider values are added to the user's, scaled by Amount; the look's curves run after the user's, blended by Amount; the table's amount is Amount × `crs:RGBTableAmount`, clamped to the table's range.

### 5.1 Adobe table inside XMP

The look references a table by fingerprint (`crs:RGBTable="<id>"`); the data is in `crs:Table_<id>`. Decoding, per `dng_big_table.cpp` in the DNG SDK:

1. **Text to bytes.** A custom base85 alphabet (similar to Z85, not identical; copy the 96-entry table). Five characters give four bytes; the first character is the least significant digit; output is little-endian. Handle a shorter final group.
2. **Decompress.** The first 4 bytes are the uncompressed size (little-endian); the rest is a zlib stream. Apple's `COMPRESSION_ZLIB` expects raw deflate, so skip the 2-byte zlib header or link `libz`.
3. **Read the record**, little-endian:

| Field | Type | Notes |
|---|---|---|
| table type | uint32 | 1 = RGB table (0 = Look table) |
| version | uint32 | 1 |
| dimensions | uint32 | 1 or 3 |
| divisions | uint32 | up to 32 for 3D |
| samples | uint16 × 3 per node | stored as **difference from identity**; add back with 16-bit wraparound. Loop order: R outer, G, B inner |
| primaries | uint32 | 0 sRGB, 1 Adobe RGB, 2 ProPhoto, 3 P3, 4 Rec.2020 |
| gamma | uint32 | 0 linear, 1 sRGB, 2 1.8, 3 2.2, 4 Rec.2020 |
| gamut | uint32 | 0 clip, 1 extend |
| min, max amount | float64 × 2 | limits for the look's amount |

Index the table by the MD5 of the record (see 5.0), and cap the decompressed size. Use the SDK under Adobe's licence file that ships with it.

### 5.2 Conversion to Core Image

**SwiftCube is not needed.** SwiftXMP already parses and writes `.cube` (`RGBTable(cube:)`, `cubeData(title:)`), so both Adobe tables and `.cube` files become an `RGBTable`. The editor builds the `CIColorCubeWithColorSpace` data from it directly (`LookCube.swift`).

Things to get right:
- **Order:** Core Image varies **red fastest**; Adobe's loop varies **blue fastest**. Transposed when building the cube. Done.
- **Colour space:** the space matching the table's primaries and gamma. Named spaces where they exist (sRGB, Adobe RGB, ROMM, Display P3, Rec. 2020 and the linear variants); otherwise a calibrated space with a pure gamma, which is approximate for sRGB and Rec. 2020 curves. Done.
- **Gamut "extend"** (used by your file): a cube filter clamps its input. Use `out = lut(clip(x)) + (x - clip(x))`, which needs a small custom kernel. **Not done**: values are clipped.
- **Amount:** `out = input + amount × (lut - input)`, clamped to the table's min/max (`crs:RGBTableAmount`, 1.0 if absent as in your file; also the look's `crs:Amount`). Done, baked into the cube data.
- **Cache** the built cube by table ID and amount. Done.

### 5.3 Filters in the UI

- Filters are imported and managed in the preset library (5.4).
- A `.cube` file does not say which colour space it expects. Default to sRGB and let the user change it.
- Applying a **preset** sets only the sliders it contains. Applying a **look** leaves the sliders alone (5.0).
- Saving a look: write the `crs:Look` block to the sidecar, using the content MD5 as the ID, and the table to the `.acr` (5.0.1).
- `crs:LookTable` (hue/saturation/value table) is a different format, and some Adobe profiles may only be referenced by name. Show "not supported" rather than rendering something wrong. Add LookTable after v1.
- Do not bundle Adobe's profiles or presets in your app.

### 5.4 Preset library: import and manage

**Where it lives.** A `Presets/` folder in the editor's own container, holding an unchanged copy of each imported file plus an `index.json` (ID, name, group, type, favourite, hidden, order, support status). Imagin Raw does not need the library: thumbnails render from the photo's `.xmp` and `.acr`.

**Import**
- "Import Presets…" button that opens a file picker (single files, multiple files or whole folders, `.xmp` and `.cube`); drag and drop as a shortcut.
- Each file is copied into the app's internal storage, so the original can be moved or deleted afterwards. Users import their own filters; we ship none.
- Read name and group from `crs:Name` and `crs:Group`; for `.cube`, use the title or file name, and ask for the colour space (default sRGB).
- Recognise the type: look (`crs:PresetType="Look"`) or slider preset.
- Duplicates: same UUID or identical content. Offer replace, keep both or skip.
- Validate on import: decode the table and list unsupported settings. Mark each file as supported, partial or not supported.
- Finish with a summary: imported, skipped, failed and why.

**Manage**
- Panel grouped by `crs:Group`, with search and favourites.
- Create, rename and delete groups; move presets between them; reorder.
- Rename, hide, delete (with confirmation), show in Finder, export a copy. Renames and moves change only `index.json`, never the imported file.
- Preview on hover, applied to the current photo; click to apply; Amount slider; "None" to remove.

**Safety**
- Deleting a preset does not change photos already edited with it, because the look is saved in their `.xmp` and `.acr`.
- A photo whose look is not in the library still renders, with an option to add that look to the library.

**Later:** save the current sliders as a new preset.

**Done when:** you can import `Polaroid_690_muted_profile.xmp`, see it under its group, preview and apply it, restart the app and find it still there, then delete it without changing an edited photo.

## 6. Phase 3: render pipeline

The example sidecar adds three requirements for matching: an equivalent of the **Adobe Standard** profile as the base render, **lens distortion correction** (test `CIRAWFilter.isLensCorrectionEnabled` on this ORF), and ACR's default **sharpening and colour noise reduction**. For slider calibration, set sharpening and noise reduction to zero in the reference exports.

Order to start with (confirm against references):

1. Decode RAW to scene-linear, wide gamut, 16-bit float
2. White balance
3. Exposure (gain of 2^EV, with highlight roll-off)
4. Highlights and Shadows (local: blurred or guided-filter luminance mask)
5. Base tone curve, fitted to the zero-slider references, per camera if needed
6. Whites, Blacks, Contrast, then the parametric and point curves
7. Vibrance, Saturation
8. Look table (RGB table)
9. Convert to display colour space

Implementation:
- Custom Metal `CIKernel`s for steps 4–7. Stock Core Image filters will not follow ACR's curves.
- One shared `CIContext`; draw into an `MTKView`.
- Render a screen-sized proxy while dragging, full resolution when idle or zoomed. Scale blur radii with image size so proxy and export match.
- Aim for under 33 ms per frame while dragging.

**What the editor does today** (`Imagin Editor/render/`), stock Core Image only, uncalibrated:

| Step | Filter |
|---|---|
| Decode, Exposure, WB | `CIRAWFilter` (`exposure`; `neutralTemperature`/`neutralTint` only when WB is not As Shot, using ACR's numbers as-is although the scales differ) |
| Shadows, negative Highlights | `CIHighlightShadowAdjust`, radius 1% of the long edge |
| Blacks, Whites, Contrast, positive Highlights, parametric and point curves, look curves | One 1024-sample curve per channel, built on the CPU (`ToneCurves.swift`), applied with `CIColorCurves` in sRGB |
| Vibrance, Saturation | `CIVibrance`, `CIColorControls` |
| Look table | `CIColorCubeWithColorSpace` |
| Output | `CGImage` in Display P3, long edge = preview size rounded up to 512 px |

Rendering runs on an actor; while a frame renders, further changes collapse into one more frame. Point curves use a monotone cubic, which may differ slightly from ACR's spline. The curve shapes are placeholders to replace with fitted ones in Phase 4.

## 7. Phase 4: calibration (the "same effect" work)

**Needed for colour matching.** The first two samples are step 0 of Phase 0. Without Camera Raw exports we cannot tell how close our colours are.

- For final calibration, use 16-bit TIFF in ProPhoto RGB (1500 px is enough). The harness runs on your Mac, so these need no upload. Keep the `.xmp` (and `.acr`) used for each.
- For slider calibration, the wider reference set from section 3, with sharpening and noise reduction at zero.

Until then, the editor can be built, but colour match is **unverified**.

For each slider, in this order: zero-slider baseline → Temperature/Tint → Exposure → Whites/Blacks → Contrast → Saturation/Vibrance → Highlights/Shadows → parametric and point curves → your filters at 50%, 100% and 150%.

1. Render the reference set with the harness.
2. Model the slider as a curve or a few parameters that depend on its value.
3. Fit the parameters by minimising ΔE across all test photos.
4. Check photos kept out of the fitting.
5. Lock the result with regression tests.

Proposed acceptance limits (adjust after Phase 0):

| Group | Median ΔE2000 | 95th percentile |
|---|---|---|
| Baseline, WB, Exposure, Saturation | ≤ 2 | ≤ 5 |
| Contrast, Whites, Blacks, Vibrance | ≤ 3 | ≤ 7 |
| Highlights, Shadows | ≤ 4 | ≤ 10 |

Also check by eye, side by side. Low numbers can still hide halos or banding.

## 8. Phase 5: the editor app

**Layout:** image with zoom and pan in the centre, filmstrip below, right panel with histogram, Basic sliders and the preset library (5.4).

**Behaviour:** double-click a slider to reset; hold `\` for before/after; undo/redo; reset all; copy/paste settings; previous/next photo; autosave to XMP; export JPEG with quality and size options.

Reuse Imagin Raw's zoom views and `ExportService` where they fit, by moving them into a shared package.

### 8.1 Later: JPEG editing

Not in v1. When added, it needs:
- Relative white balance (`crs:IncrementalTemperature`, `crs:IncrementalTint`).
- Reading and writing settings inside the file, where ACR normally stores them for JPEG and TIFF, rather than in a sidecar (confirm with ACR files).
- A pipeline path that skips the RAW steps, plus its own reference renders.
- A decision on HDR gain-map photos.

Keep `DevelopSettings` and the render input independent of RAW so this can be added without a rewrite.

## 9. Phase 6: integration with Imagin Raw

1. **Bundle it.** Add the editor target, then a "Copy Files" phase into `Contents/Helpers`. Sign the helper with its own entitlements before the main app is signed.
2. **Declare file types.** The editor's `Info.plist` lists RAW document types, and `.xmp` and `.acr` with `NSIsRelatedItemType`.
3. **Sidecar access.** Opening a photo grants the helper that file, not its `.xmp`. Use an `NSFilePresenter` with `primaryPresentedItemURL` set to the photo ([Apple: related files](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)). Do the same for the `.acr`. Test creating new files, not only reading them. If the filmstrip needs the whole folder, pass a bookmark for it from the main app.
4. **Add it to the picker.** In `ExternalAppManager`:
   - Build a `PhotoApp` from `Bundle.main.bundleURL` + `Contents/Helpers/Imagin Editor.app`.
   - Insert it first, before the asynchronous Spotlight results, and remove duplicates by bundle ID.
   - `loadSelectedApp()` then restores it through the existing `.selectedExternalApp` preference.
   - For non-RAW files, open with the system default app, because the editor handles RAW only. In a mixed selection, the RAW files go to the editor and the rest to the default app.
   - In `MainView`, show a divider after it. The "Open with" context menu picks it up automatically.
5. **Show edits in Imagin Raw.** When a sidecar changes, invalidate that photo in the thumbnail, preview and full-resolution caches, and render through `EditRender`. Include a settings hash in the cache key. Unedited photos keep the fast embedded-JPEG path.
6. **Keep iOS building** by guarding the new code with `#if os(macOS)`.

**Done when:** choosing "Imagin Editor" in the picker and double-clicking a RAW opens it, moving a slider writes the sidecar, the grid thumbnail updates, and ACR opens the same file with the same slider values.

**Status:** steps 1–4 are done (Copy Files phase "Embed Helpers" with `CodeSignOnCopy`, target dependency and embed filtered to macOS). Writing a **new** `.xmp` through the related-item presenter still needs a test in a sandboxed build. Step 5 is not started.

## 10. Order and milestones

| # | Milestone | Depends on | Status |
|---|---|---|---|
| X0–X7 | SwiftXMP package (see its plan) | — | X0–X3, X5 done; X4 develop settings and looks done; X6 `.acr` reading done |
| M0 | Harness, references, decoder decision, one decoded table | — | Table decoded; harness and references not started |
| M1 | Editor settings wired to SwiftXMP | X0–X7, M0 | Done |
| M2 | Editor app opens from the picker and shows a RAW | — | Done |
| M3 | Exposure, WB, Saturation live, saved to XMP | M1, M2 | Done (uncalibrated) |
| M4 | Remaining sliders | M3 | Done (uncalibrated) |
| M5 | Filters: look profiles (tables and curves) and `.cube` | M1, M3 | Rendering and applying looks done; `.cube` not started |
| M5b | Preset library: import and manage | M5, M2 | Import (folders kept), list and apply done; manage (index.json, groups, search) not started |
| M6 | Calibration to agreed limits | M4, M5 | Not started |
| M7 | Thumbnails reflect edits, export, release checks | M6 | Not started |

Test sandbox and signing early (M2), with a notarized or App Store style build, not only from Xcode.

## 11. Main risks

| Risk | Response |
|---|---|
| Colour differs before any slider is touched | Decide at the M0 gate; per-camera base curves |
| Highlights/Shadows never match closely | Accept the looser limit and say so to users |
| New cameras or an OS update changes decoding | Pin decoder version; regression tests |
| Writing damages a user's ACR edits | Preserve unknown data; keep a backup on first write |
| A look uses an unsupported feature | Detect and label it |

## 12. Open question

1. Can you send a few more filters, especially ones that look different in kind (black and white, strong colour)? They show whether HSL or split toning are needed.

## 13. Decisions so far

- **Distribution:** both Mac App Store and notarized download. Handled outside this feature; sandbox and signing tests still apply.
- **Filters:** users import their own through a file picker; copies are saved in the app's internal storage.
- **File types:** RAW only in v1. JPEG comes later (8.1).
- **Colour matching:** you upload the first Camera Raw samples when work starts (Phase 0, step 0).

## Sources

- [DNG SDK `dng_big_table` (mirror)](https://github.com/Fimagena/raw2dng/blob/master/libdng/dng-sdk/source/dng_big_table.h)
- [Adobe XMP `crs` namespace](https://github.com/adobe/xmp-docs/blob/master/XMPNamespaces/crs.md) (ranges for Temperature, Tint and Saturation; it does not list the 2012 sliders, so verify those ranges in ACR)
- [Apple `CIRAWFilter`](https://developer.apple.com/documentation/coreimage/cirawfilter)
