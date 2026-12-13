//
//  CoreGraphicsDecoder.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 24.07.2026.
//

import ImageIO
import CoreImage
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct CoreGraphicsDecoder: RawDecoder {

    func decodeFullRes(at url: URL) -> IRImage? {
        decodeFullRes(at: url, hasGainMap: FilesExtensions.hasGainMap(at: url))
    }

    /// - Parameter hasGainMap: Pass a pre-computed value (cached on `PhotoItem` from the EXIF
    ///   loading pass) to skip re-detecting the gain map on every decode call.
    func decodeFullRes(at url: URL, hasGainMap: Bool) -> IRImage? {
        let t0 = Date()
        let filename = url.lastPathComponent

        // Gain map (HDR) images need a different decode path to preserve the extended
        // dynamic range content — the regular ImageIO + CGContext path below flattens
        // everything to 8-bit sRGB, which would discard the gain map.
        if hasGainMap, let hdr = decodeGainMapImage(at: url, maxPixelSize: nil) {
            RCLog("[ImageIO] HDR gain map \(filename) in \(String(format:"%.3f",-t0.timeIntervalSinceNow))s  \(hdr.width)×\(hdr.height)")
            return IRImage(cgImage: hdr, size: IRSize(width: hdr.width, height: hdr.height))
        }

        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        // 1. Extract embedded full-size JPEG (~100-200ms)
        let fastOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 10000
        ] as CFDictionary
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, fastOptions) {
            let n = normalizeToSRGB(cg)
            RCLog("[ImageIO] Embedded JPEG \(filename) in \(String(format:"%.3f",-t0.timeIntervalSinceNow))s  \(n.width)×\(n.height)")
            return IRImage(cgImage: n, size: IRSize(width: n.width, height: n.height))
        }

        // 2. Fallback: full demosaic (slower)
        let slowOptions = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldAllowFloat: false
        ] as CFDictionary
        if let cg = CGImageSourceCreateImageAtIndex(src, 0, slowOptions) {
            let n = normalizeToSRGB(cg)
            RCLog("[ImageIO] Full demosaic \(filename) in \(String(format:"%.3f",-t0.timeIntervalSinceNow))s  \(n.width)×\(n.height)")
            return IRImage(cgImage: n, size: IRSize(width: n.width, height: n.height))
        }

        RCLog("[ImageIO] Decoder failed \(filename)")
        return nil
    }

    func extractPreview(at url: URL, maxSize: CGFloat) -> IRImage? {
        extractPreview(at: url, maxSize: maxSize, hasGainMap: FilesExtensions.hasGainMap(at: url))
    }

    /// - Parameter hasGainMap: Pass a pre-computed value (cached on `PhotoItem` from the EXIF
    ///   loading pass) to skip re-detecting the gain map on every decode call.
    func extractPreview(at url: URL, maxSize: CGFloat, hasGainMap: Bool) -> IRImage? {
        let t0 = Date()

        // Gain map (HDR) images: decode + downscale via CoreImage so the extended
        // dynamic range content is preserved (orientation is applied automatically too,
        // so we must NOT run this through applyingOrientation(_:) below, which would
        // flatten the gain map away via a plain CGContext draw).
        if hasGainMap, let hdr = decodeGainMapImage(at: url, maxPixelSize: maxSize) {
            RCLog("[ImageIO] extractPreview (HDR) from \(url.lastPathComponent) in \(String(format:"%.3f", -t0.timeIntervalSinceNow))s")
            return IRImage(cgImage: hdr, size: IRSize(width: hdr.width, height: hdr.height))
        }

        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        // 1. Extract the orientation
        var exifOrientation: Int32 = 1
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let o = props[kCGImagePropertyOrientation] as? Int32 {
            exifOrientation = o
        }
        // 2. Extract the preview
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: false, // we rotate ourselves below
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ] as CFDictionary

        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options) else {
            return nil
        }
        // 3. Apply the orientation
        guard let oriented = cg.applyingOrientation(exifOrientation) else {
            return nil
        }
        RCLog("[ImageIO] extractPreview from \(url.lastPathComponent) in \(String(format:"%.3f", -t0.timeIntervalSinceNow))s")
        return IRImage(cgImage: oriented, size: IRSize(width: oriented.width, height: oriented.height))
    }

    func extractExif(at url: URL) -> ExifData? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return nil
        }

        let exifDict = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let exifAuxDict = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        let tiffDict = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        // Camera make / model
        let cameraMake: String? = tiffDict?[kCGImagePropertyTIFFMake] as? String
        let cameraModel: String? = tiffDict?[kCGImagePropertyTIFFModel] as? String

        // Rating — IPTC StarRating first (Canon in-camera rating lives here)
        var rating: Int? = nil
        if let iptcDict = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any],
           let starRating = iptcDict["StarRating" as CFString] as? Int, starRating > 0 {
            rating = starRating
        }

        // Fallback: standard EXIF UserRating
        if rating == nil,
           let exifRating = exifDict?["UserRating" as CFString] as? Int, exifRating > 0 {
            rating = exifRating
        }

        // Capture date — EXIF DateTimeOriginal > DateTimeDigitized > TIFF DateTime
        var dateCaptured: Date? = nil
        let dateTimeStr = (exifDict?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exifDict?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiffDict?[kCGImagePropertyTIFFDateTime] as? String)

        if let dateTimeStr, !dateTimeStr.isEmpty {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
            fmt.locale = Locale(identifier: "en_US_POSIX")
            dateCaptured = fmt.date(from: dateTimeStr)
        }

        // TODO: width and height are not present in the lumix raws, they are nowhere in props
        // Resolution — swap width/height for 90°/270° EXIF orientation
        var width: Int? = nil
        var height: Int? = nil
        if let owidth = props[kCGImagePropertyPixelWidth] as? Int,
           let oheight = props[kCGImagePropertyPixelHeight] as? Int {
            let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            if orientation >= 5 && orientation <= 8 {
                width = oheight
                height = owidth
            } else {
                width = owidth
                height = oheight
            }
        }

        // Lens model — try main EXIF dict first, then ExifAux (some cameras only populate one)
        let lensModel: String? = (exifDict?[kCGImagePropertyExifLensModel] as? String)
            ?? (exifAuxDict?[kCGImagePropertyExifAuxLensModel] as? String)

        // Focal length, in mm
        let lensFocalLength: Double? = exifDict?[kCGImagePropertyExifFocalLength] as? Double

        // ISO — reported as an array in EXIF (ISOSpeedRatings); take the first value
        let iso: Int? = (exifDict?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first

        // Aperture — prefer FNumber (actual f-stop) over ApertureValue (APEX units)
        let aperture: Double? = exifDict?[kCGImagePropertyExifFNumber] as? Double

        // Shutter speed — prefer ExposureTime (actual seconds) over ShutterSpeedValue (APEX units)
        let shutterSpeed: Double? = exifDict?[kCGImagePropertyExifExposureTime] as? Double

        // Exposure compensation, in EV
        let exposureCompensation: Double? = exifDict?[kCGImagePropertyExifExposureBiasValue] as? Double

        return ExifData(dateCaptured: dateCaptured,
                        width: width,
                        height: height,
                        cameraMake: cameraMake,
                        cameraModel: cameraModel,
                        lensModel: lensModel,
                        lensFocalLength: lensFocalLength,
                        iso: iso,
                        aperture: aperture,
                        shutterSpeed: shutterSpeed,
                        exposureCompensation: exposureCompensation,
                        rating: rating)
    }

    /// Normalize any CGImage to sRGB + noneSkipLast (no alpha).
    private func normalizeToSRGB(_ cg: CGImage) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil,
                                  width: cg.width,
                                  height: cg.height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return cg
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return ctx.makeImage() ?? cg
    }

    // MARK: - HDR decoding
    //
    // decodeGainMapImage picks ONE strategy per call:
    //   1. SDR display (headroom == 1)  -> decodeToSDR       (nothing above 1.0 may reach the screen)
    //   2. HDR display                  -> decodeWithImageIOHDR (gain-map files) or decodeWithCoreImage (PQ/HLG)
    // The result must NOT be passed through applyingOrientation / normalizeToSRGB / JPEG caching,
    // which redraw into 8-bit and destroy the extended range.

    /// Maximum EDR headroom of the main display. 1.0 = SDR display.
    private var displayHeadroom: CGFloat {
        #if os(macOS)
        return max(1.0, NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0)
        #else
        return max(1.0, UIScreen.main.potentialEDRHeadroom)
        #endif
    }

    /// Headroom the display can show *right now*. Content brighter than this is hard-clipped to white
    /// by the compositor, so HDR content must be tone-mapped to it, not to the panel's theoretical
    /// maximum (`displayHeadroom`, e.g. 16 on XDR panels, which is rarely reachable).
    /// The OS only ramps the current value up once EDR content is on screen, so a reading of 1.0
    /// means "not ramped yet" and we fall back to a conservative 4x instead of dropping to SDR.
    private func targetHeadroom(potential: CGFloat) -> CGFloat {
        #if os(macOS)
        let current = NSScreen.main?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0
        #else
        let current = UIScreen.main.currentEDRHeadroom
        #endif
        let available = current > 1.0 ? min(current, potential) : min(potential, Self.fallbackHeadroom)
        return min(available, Self.maxTargetHeadroom)
    }

    /// Used when the OS reports no EDR headroom yet (see above).
    private static let fallbackHeadroom: CGFloat = 4.0
    /// Upper bound for the tone-mapping target. A bright display can report 8-16x of headroom, but
    /// mapping content up to all of it makes highlights glare and still clips on the brightest
    /// areas. Lower = dimmer / more compressed highlights, higher = punchier. Tune to taste.
    private static let maxTargetHeadroom: CGFloat = 4.0

    private func decodeGainMapImage(at url: URL, maxPixelSize: CGFloat?) -> CGImage? {
        let headroom = displayHeadroom
        let name = url.lastPathComponent

        if headroom <= 1.0, let sdr = decodeToSDR(at: url, maxPixelSize: maxPixelSize) {
            RCLog("[ImageIO] HDR file \(name): SDR display (headroom \(headroom)) -> ImageIO SDR, cs=\(sdr.colorSpace?.name as String? ?? "nil")")
            return sdr
        }
        if let hdr = decodeWithImageIOHDR(at: url, maxPixelSize: maxPixelSize) {
            RCLog("[ImageIO] HDR file \(name): headroom \(headroom) -> ImageIO HDR, cs=\(hdr.colorSpace?.name as String? ?? "nil")")
            return toneMapIfNeeded(hdr, headroom: targetHeadroom(potential: headroom)) ?? hdr
        }
        RCLog("[ImageIO] HDR file \(name): headroom \(headroom) -> CoreImage")
        return decodeWithCoreImage(at: url, maxPixelSize: maxPixelSize, headroom: targetHeadroom(potential: headroom))
    }

    /// ImageIO's HDR decode applies the gain map at full strength (content headroom is often 4-8x).
    /// If that exceeds what the display can show, everything above the display's headroom is
    /// hard-clipped to white, which looks burned. Tone-map down to the display headroom instead.
    private func toneMapIfNeeded(_ cg: CGImage, headroom: CGFloat) -> CGImage? {
        guard #available(macOS 15.0, iOS 18.0, *) else {
            return nil
        }
        let ci = CIImage(cgImage: cg)
        RCLog("[ImageIO] HDR decoded: contentHeadroom=\(ci.contentHeadroom) displayHeadroom=\(headroom) cs=\(cg.colorSpace?.name as String? ?? "nil") bpc=\(cg.bitsPerComponent)")
        let needsToneMap = ci.contentHeadroom > Float(headroom)
        // Already float / extended-range (gain-map decodes): nothing to do unless we must tone-map.
        // Integer PQ/HLG-tagged images (JXL 16-bit, AVIF 10-bit) are NOT reliably shown as HDR when
        // handed to the view as-is, so those are always re-rendered into linear extended float.
        let isExtendedFloat = cg.bitmapInfo.contains(.floatComponents)
            || (cg.colorSpace.map { CGColorSpaceUsesExtendedRange($0) } ?? false)
        guard needsToneMap || !isExtendedFloat else {
            return nil
        }
        let mapped = needsToneMap
            ? ci.applyingFilter("CIToneMapHeadroom", parameters: [
                "inputSourceHeadroom": ci.contentHeadroom,
                "inputTargetHeadroom": headroom
            ])
            : ci
        guard let cs = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else {
            return nil
        }
        let context = CIContext(options: [.workingColorSpace: cs, .workingFormat: CIFormat.RGBAh.rawValue])
        return context.createCGImage(mapped, from: mapped.extent, format: .RGBAh, colorSpace: cs)
    }

    /// SDR rendition: base image for gain-map files, tone-mapped for PQ/HLG. macOS 15+/iOS 18+.
    private func decodeToSDR(at url: URL, maxPixelSize: CGFloat?) -> CGImage? {
        guard #available(macOS 15.0, iOS 18.0, *),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize ?? 20000)
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    /// Gain-map files only (JPEG/JXL/HEIC): ImageIO applies the gain map itself.
    private func decodeWithImageIOHDR(at url: URL, maxPixelSize: CGFloat?) -> CGImage? {
        // No aux-data requirement: ImageIO also handles PQ/HLG sources (HDR.md §3, option A) and
        // normalises them the same way as gain-map files. CoreImage stays as the fallback only.
        guard #available(macOS 15.0, iOS 18.0, *),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            RCLog("[ImageIO] HDR source \(url.lastPathComponent): type=\(CGImageSourceGetType(src) as String? ?? "?") profile=\(props[kCGImagePropertyProfileName] as? String ?? "?") hdrGainMap=\(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil) isoGainMap=\(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil)")
        }
        let options: [CFString: Any] = [
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize ?? 20000)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
              cg.bitsPerComponent > 8 || (cg.colorSpace.map { CGColorSpaceUsesExtendedRange($0) } ?? false) else {
            return nil
        }
        return cg
    }

    /// PQ/HLG files (and fallback): CoreImage, tone-mapped to the display headroom.
    private func decodeWithCoreImage(at url: URL, maxPixelSize: CGFloat?, headroom: CGFloat) -> CGImage? {
        guard var ciImage = CIImage(contentsOf: url, options: [
            .expandToHDR: true,
            .applyOrientationProperty: true
        ]) else {
            return nil
        }

        if let maxPixelSize {
            let longestEdge = max(ciImage.extent.width, ciImage.extent.height)
            if longestEdge > maxPixelSize {
                let scale = maxPixelSize / longestEdge
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }

        // Tone-map to what the display can actually show (HDR.md §4)
        if #available(macOS 15.0, iOS 18.0, *), ciImage.contentHeadroom > Float(headroom) {
            ciImage = ciImage.applyingFilter("CIToneMapHeadroom", parameters: [
                "inputSourceHeadroom": ciImage.contentHeadroom,
                "inputTargetHeadroom": headroom
            ])
        }

        // Render into a *linear* extended space (see HDR.md §3, option B)
        guard let extendedColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else {
            return nil
        }
        let context = CIContext(options: [.workingColorSpace: extendedColorSpace,
                                          .workingFormat: CIFormat.RGBAh.rawValue])
        return context.createCGImage(ciImage,
                                      from: ciImage.extent,
                                      format: .RGBAh,
                                      colorSpace: extendedColorSpace)
    }
}
