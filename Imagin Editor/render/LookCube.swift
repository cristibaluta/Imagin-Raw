import CoreGraphics
import Foundation
import SwiftXMP

/// Turns a Camera Raw table into `CIColorCubeWithColorSpace` input.
enum LookCube {
    /// RGBA `Float` cube, red fastest (Core Image's order; Camera Raw stores blue fastest).
    /// `amount` is baked in: identity + amount × (table − identity).
    static func data(for table: RGBTable, amount: Double) -> Data {
        let n = table.divisions
        let step = 1 / Double(n - 1)
        let scale = 1 / 65535.0
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let sample = table[r, g, b]
                    let k = ((b * n + g) * n + r) * 4
                    cube[k] = blend(Double(r) * step, Double(sample.red) * scale, amount)
                    cube[k + 1] = blend(Double(g) * step, Double(sample.green) * scale, amount)
                    cube[k + 2] = blend(Double(b) * step, Double(sample.blue) * scale, amount)
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func blend(_ identity: Double, _ value: Double, _ amount: Double) -> Float {
        Float(min(max(identity + amount * (value - identity), 0), 1))
    }

    /// The space the table's inputs and outputs are encoded in. Named spaces where they exist,
    /// otherwise a calibrated space with a pure gamma (approximate for sRGB and Rec. 2020 curves).
    /// Gamut `extend` is not handled: values outside the space are clipped.
    static func colorSpace(for table: RGBTable) -> CGColorSpace {
        if let name = namedSpace(table.primaries, table.gamma), let space = CGColorSpace(name: name) {
            return space
        }
        let gamma: CGFloat = switch table.gamma {
        case .linear: 1
        case .gamma1_8: 1.8
        case .sRGB, .gamma2_2: 2.2
        case .rec2020: 1 / 0.45
        }
        let (white, matrix) = primaries(table.primaries)
        return CGColorSpace(calibratedRGBWhitePoint: white, blackPoint: nil, gamma: [gamma, gamma, gamma],
                            matrix: matrix)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    private static func namedSpace(_ primaries: RGBTable.Primaries, _ gamma: RGBTable.Gamma) -> CFString? {
        switch (primaries, gamma) {
        case (.sRGB, .sRGB): CGColorSpace.sRGB
        case (.sRGB, .linear): CGColorSpace.linearSRGB
        case (.adobeRGB, .gamma2_2): CGColorSpace.adobeRGB1998
        case (.proPhoto, .gamma1_8): CGColorSpace.rommrgb
        case (.displayP3, .sRGB): CGColorSpace.displayP3
        case (.displayP3, .linear): CGColorSpace.linearDisplayP3
        case (.rec2020, .rec2020): CGColorSpace.itur_2020
        case (.rec2020, .linear): CGColorSpace.linearITUR_2020
        default: nil
        }
    }

    /// White point and RGB→XYZ matrix (Xr Yr Zr Xg Yg Zg Xb Yb Zb).
    private static func primaries(_ primaries: RGBTable.Primaries) -> ([CGFloat], [CGFloat]) {
        let d65: [CGFloat] = [0.95047, 1, 1.08883]
        let d50: [CGFloat] = [0.96422, 1, 0.82521]
        return switch primaries {
        case .sRGB:
            (d65, [0.4124564, 0.2126729, 0.0193339, 0.3575761, 0.7151522, 0.1191920, 0.1804375, 0.0721750, 0.9503041])
        case .adobeRGB:
            (d65, [0.5767309, 0.2973769, 0.0270343, 0.1855540, 0.6273491, 0.0706872, 0.1881852, 0.0752741, 0.9911085])
        case .proPhoto:
            (d50, [0.7976749, 0.2880402, 0, 0.1351917, 0.7118741, 0, 0.0313534, 0.0000857, 0.8252100])
        case .displayP3:
            (d65, [0.4865709, 0.2289746, 0, 0.2656677, 0.6917385, 0.0451134, 0.1982173, 0.0792869, 1.0439444])
        case .rec2020:
            (d65, [0.6369580, 0.2627002, 0, 0.1446169, 0.6779981, 0.0280727, 0.1688810, 0.0593017, 1.0609851])
        }
    }
}
