# SwiftXMP: implementation plan

A Swift package that reads, edits and creates XMP files for Imagin Raw and Imagin Editor, including Adobe's embedded colour tables. It runs on macOS and iOS with no `#if os(...)`. **This is built first**, before the editor.

## 1. Is there a library already?

None found that covers what we need.

| Option | What it offers | Why not |
|---|---|---|
| [Adobe XMP Toolkit SDK](https://github.com/adobe/XMP-Toolkit-SDK) | Complete XMP, BSD licence, builds for iOS and macOS | C++ to build and bridge; no model of Camera Raw settings |
| Apple ImageIO (`CGImageMetadata`) | Built in on both platforms, reads and writes XMP data | No Camera Raw model; we don't control how it rewrites a file |
| [XMPSidecarKit](https://github.com/rsyncOSX/XMPSidecarKit) | MIT, careful byte-preserving rating edits | Ratings only; macOS 26 only |
| [SwiftMediaMetadata](https://github.com/aagedal/SwiftMediaMetadata) | Broad metadata read and write | GPL-3.0, a problem for a closed or App Store app |
| [spfk-metadata-xmp](https://github.com/ryanfrancesconi/spfk-metadata-xmp) | MIT wrapper around Adobe's toolkit | Aimed at audio and video metadata |

This was a web search, not an exhaustive survey. None of these was built or tested here.

**Decision:** write SwiftXMP, keeping the behaviour of our current code but replacing its parsing.

## 2. What is wrong with moving the code as it is

Found by reading `XmpParser.swift` and `PhotoMetadataService.swift`. Each should get a test that reproduces it.

| Problem | Effect |
|---|---|
| Uses `XMLDocument` (macOS only); iOS methods are stubs returning `nil` or `""` | Cannot meet the iOS requirement |
| Reads only the first `rdf:Description` | Misses values in files with several blocks |
| Reads attributes only for rating and label | Misses `<xmp:Rating>3</xmp:Rating>` |
| Regex ranges use `String.count`, not UTF-16 length | Can miss matches with non-ASCII text or Windows line endings |
| Rewrites the description tag and ends it with `>` | A self-closing `<rdf:Description .../>` would become invalid XML |
| Forces `rdf:about=""` and re-sorts attributes | Changes parts of the file nobody edited |
| Label is inserted without XML escaping | A label containing `&` or `"` breaks the file |
| `hasEdits` is `contains("crs:")` | A file with only default Camera Raw settings shows as edited |

## 3. Design

### 3.1 Platform rules
- Only `Foundation`, `Compression` (zlib) and `CryptoKit` (MD5). All exist on both platforms.
- No AppKit, UIKit, `XMLDocument` or file system access in the core: input and output are `Data`. The apps handle files, sandbox and coordination.
- Minimum OS versions match the app's targets.

### 3.2 Lossless XML layer
A small tokenizer of our own that records where each element and attribute sits in the source. Editing a value replaces only those bytes; everything else is written back unchanged.

- `XMLParser` exists on both platforms but loses attribute order and formatting, so it can't do this. Use it in tests as an independent check that our output is well-formed.
- Handle namespaces by URI (not prefix), attribute and element forms, several `rdf:Description` blocks, `rdf:Seq` / `Alt` / `Bag`, nested structures, comments, the `xpacket` wrapper, BOM, CRLF, UTF-8 and UTF-16.
- Reject DTDs and cap input size and nesting depth.

### 3.3 Package layout

```
SwiftXMP/
  Sources/SwiftXMP/
    XML/        tokenizer, node tree, patching writer
    XMP/        XMPDocument, namespaces, value formatting, dates
    Metadata/   rating, label, creator, rights, EXIF fields
    CameraRaw/  DevelopSettings, defaults, Look, Preset, curves
    Tables/     base85, zlib, RGBTable, .cube conversion
    ACR/        .acr container
  Tests/SwiftXMPTests/
    Fixtures/
```

### 3.4 Public API (sketch)

```swift
public struct XMPDocument: Sendable {
    public init(data: Data) throws
    public static func empty(now: Date) -> XMPDocument
    public func serialized() -> Data

    public var rating: Int? { get set }          // -1 rejected, 0...5
    public var label: String? { get set }
    public var metadata: XmpMetadata { get }     // what the app uses today
    public var develop: DevelopSettings { get set }
    public var look: Look? { get set }
}

public struct DevelopSettings: Equatable, Codable, Sendable {
    public var exposure: Double?                 // nil = key not present
    public var contrast: Int?
    // ... all supported crs: keys, curves included
}

extension XMPDocument {
    public func nonDefaultSettings(for kind: FileKind) -> [String]
    public func isDefault(for kind: FileKind) -> Bool   // .raw or .rendered
}

public struct RGBTable: Sendable {
    public init(adobeEncoded: String) throws
    public func adobeEncoded() throws -> String
    public var fingerprint: String { get }       // MD5 of the record
    public init(cube: Data, primaries: Primaries, gamma: Gamma) throws
    public func cubeData() -> Data               // input for SwiftCube
}

public struct ACRFile: Sendable {
    public init(data: Data) throws
    public var tables: [String: RGBTable] { get set }
    public func serialized() throws -> Data
}
```

SwiftXMP does not depend on SwiftCube. It produces `.cube` data, and the render package passes it to SwiftCube.

## 4. "Are all values default?"

Defaults are not all zero. Values seen in your untouched settings include sharpening 40, radius +1.0, detail 25, colour noise reduction 25, curve splits 25 / 50 / 75, grading blend 50 and perspective scale 100.

Rules:
1. A missing key counts as default.
2. Compare numbers as numbers (`0`, `+0` and `0.00` are equal).
3. White balance is default when `As Shot` or absent; the stored Kelvin value is then ignored.
4. Curves are default when linear.
5. A look, crop, mask or retouch makes the file non-default.
6. Rating, label and EXIF never count.
7. Defaults differ between RAW and JPEG/TIFF, so the caller passes the file kind.
8. Unrecognised `crs:` settings are reported separately, so the app can show "has settings we don't understand" rather than "unedited".

**Open point:** the default camera profile and lens correction depend on the camera and on the user's Camera Raw preferences. Your sidecar has `crd:CameraProfile="Camera Muted"` but `crs:CameraProfile="Adobe Standard"`. Collect untouched sidecars from several cameras and confirm the defaults table before relying on it. Until then, profile alone does not mark a file as edited.

## 5. Tables

**Decode** (tested in Python on your Polaroid file): base85 text → uncompressed size + zlib stream → binary record. The field layout is in section 5.1 of `Imagin_Editor_Plan.md`.

**Encode** is the reverse:
- `Compression` produces raw deflate, so add the zlib header and Adler-32 checksum.
- The compressed bytes may differ from Adobe's. The ID is the MD5 of the uncompressed record, so it stays the same.
- Store samples as differences from identity.

**Identify tables by the MD5 of their content.** Your preset declares a different ID from its content, and Camera Raw uses the content MD5. Keep the declared ID as an alias so the file still resolves.

**`.cube` output:** red varies fastest, the reverse of Adobe's order.

**`.acr`:** read the layout observed in your file (section 5.0.1 of the editor plan). Writing is experimental until Camera Raw opens our output. When rewriting, keep unknown data; if the layout is not recognised, refuse to write.

## 6. Tests

### 6.1 Fixtures

| Fixture | Source | Checks |
|---|---|---|
| `acr17_look.xmp` | Your `P9061006.xmp` | Look, nested parameters, curves; user sliders at default; file not default because of the look |
| `acr17_look.acr` | Your `P9061006.acr` | One table, ID `35E60E09…` |
| `look_preset.xmp` | Your Polaroid profile | Preset type, group, table, mismatched ID |
| `imagin_rating.xmp` | Current app template | Rating and label; default |
| `acr_untouched.xmp` | To be exported | All default |
| `acr_sliders.xmp` | To be exported, each basic slider at a distinct value | Every value read correctly |
| `acr_crop_mask.xmp` | To be exported | Not default; preserved on edit |
| `elements.xmp` | Hand-written | Element form, other prefixes (`xap:`) |
| `multi_description.xmp` | Hand-written or ExifTool | Several blocks, self-closing tags |
| `crlf_bom_utf16` variants | Hand-written | Encodings and line endings |
| `unicode_escaping.xmp` | Hand-written | `&`, `<`, quotes, emoji, diacritics |
| `lightroom`, `bridge`, `darktable`, `captureone` | To be collected | Real-world variation |
| `broken/*` | Hand-written | Truncated, not XML, DTD, huge, deeply nested, bad table |

**Before committing fixtures:** replace your name and serial numbers in the sidecar. The Polaroid file is copyright Really Nice Images: keep it out of the repository, run its test only when the file is present locally, and use a small table we generate ourselves for the committed tests. The `.acr` contains the same table, so treat it the same way.

### 6.2 Test cases
1. **Round trip:** read and serialize every fixture with no edits → identical bytes.
2. **Minimal change:** set rating, label or one slider → only that value and `xmp:MetadataDate` differ.
3. **Create:** new document → reads back the same values and is well-formed.
4. **Defaults:** expected list of non-default keys for each fixture.
5. **Tables:** decode → encode → decode gives equal samples and ID; identity table; corrupt input throws.
6. **Cube:** asymmetric table confirms channel order; `.cube` → table → `.cube` within 16-bit rounding.
7. **ACR:** read, write, read; unknown layout refuses to write.
8. **Compatibility:** same rating and label results as the current parser on files it handles correctly.
9. **Regressions:** one per row in section 2.
10. **Fuzz:** truncated and altered input never crashes.

Run `swift test` on macOS and the same suite on an iOS simulator with `xcodebuild test`.

**Manual check:** open files written by SwiftXMP in Camera Raw and confirm rating, label, sliders and look.

## 7. Steps

| # | Step | Done when |
|---|---|---|
| X0 | Create the package, add fixtures, add tests for current behaviour | Both platforms run the tests |
| X1 | Lossless XML layer | Round-trip test passes on all fixtures |
| X2 | Metadata: rating, label, creator, rights, EXIF, dates | Compatibility tests pass |
| X3 | Replace `XmpParser` in Imagin Raw; delete it and the label regex in `PhotoMetadataService` | App behaves as before on macOS; ratings and labels now parse on iOS |
| X4 | `DevelopSettings`, curves, Look, Preset, default detection | Default tests pass; edited badge uses `isDefault` |
| X5 | Table decode, encode, `.cube` | Table tests pass |
| X6 | `.acr` read, then write | Camera Raw opens our files |
| X7 | README and API docs | Editor work can start |

**Behaviour changes to expect after X3:** iOS starts showing sidecar ratings and labels, and after X4 untouched Camera Raw files no longer show as edited.

JPEG/TIFF embedded metadata stays in `JpegMetadataWriter` for now; it can pass extracted XMP to SwiftXMP later.

## 8. What I'll need from you when we start

- Sidecars from Camera Raw: one untouched, one with every basic slider moved, one with a crop and a mask. Small files; no RAWs needed.
- Any sidecars from other editors you want to support.
- The app's minimum macOS and iOS versions.
