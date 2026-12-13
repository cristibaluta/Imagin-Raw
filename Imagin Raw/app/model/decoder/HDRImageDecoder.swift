//
//  HDRImageDecoder.swift
//  Imagin Raw
//
//  All HDR (gain map / PQ / HLG) decoding lives here. See HDR.md for background.
//

import ImageIO
import CoreImage
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct HDRImageDecoder {
    //
    // decode(at:maxPixelSize:) picks ONE strategy per call:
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

    func decode(at url: URL, maxPixelSize: CGFloat?) -> CGImage? {
        let headroom = displayHeadroom
        let name = url.lastPathComponent

        // HDR switched off for this session: always show the SDR rendition.
        if !HDRSettings.shared.isEnabled, let sdr = decodeToSDR(at: url, maxPixelSize: maxPixelSize) {
            RCLog("[ImageIO] HDR file \(name): HDR disabled -> ImageIO SDR")
            return sdr
        }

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
