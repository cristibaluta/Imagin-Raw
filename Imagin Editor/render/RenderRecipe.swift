import Foundation
import SwiftXMP

/// Everything the render engine needs for one frame.
struct RenderRecipe: Sendable {
    var develop = DevelopSettings()
    var look: Look?
    /// The look's table, loaded from the XMP or the `.acr` file. `lookTableID` keys the engine's cache.
    var lookTable: RGBTable?
    var lookTableID: String?
    /// Used for JPEGs only; a RAW takes its white balance from `develop`.
    var jpegWhiteBalance = RelativeWhiteBalance()

    /// The photo as shot: no edits, no look.
    static let original = RenderRecipe()

    /// Camera Raw ignores Temperature and Tint when the white balance is As Shot.
    var customWhiteBalance: (temperature: Double, tint: Double)? {
        guard let mode = develop.whiteBalance, mode != "As Shot", let temperature = develop.temperature else {
            return nil
        }
        return (Double(temperature), Double(develop.tint ?? 0))
    }

    /// The look's amount, or 0 without a look.
    var lookAmount: Double {
        look?.amount ?? 0
    }

    /// The look's table amount: its own amount times the look's, within the table's range.
    var lookTableAmount: Double {
        guard let look, let lookTable else { return 0 }
        return min(max(look.amount * look.rgbTableAmount, lookTable.minAmount), lookTable.maxAmount)
    }

    /// Slider values with the look's added underneath, scaled by its amount.
    /// Assumption to check against Camera Raw: look parameters add to the user's sliders.
    var adjustments: Adjustments {
        let look = self.look?.parameters ?? DevelopSettings()
        let amount = lookAmount
        func sum(_ path: KeyPath<DevelopSettings, Int?>) -> Double {
            let value = Double(develop[keyPath: path] ?? 0) + amount * Double(look[keyPath: path] ?? 0)
            return min(max(value, -100), 100)
        }
        return Adjustments(
            exposure: (develop.exposure ?? 0) + amount * (look.exposure ?? 0),
            contrast: sum(\.contrast),
            highlights: sum(\.highlights),
            shadows: sum(\.shadows),
            whites: sum(\.whites),
            blacks: sum(\.blacks),
            vibrance: sum(\.vibrance),
            saturation: sum(\.saturation)
        )
    }
}

/// Which sliders' affected areas are tinted in the preview. Not part of the photo's settings.
struct ToneMasks: OptionSet, Sendable {
    let rawValue: Int
    static let shadows = ToneMasks(rawValue: 1)
    static let highlights = ToneMasks(rawValue: 2)
}

/// Effective slider values. Exposure in EV, the rest -100...100.
struct Adjustments: Sendable {
    var exposure: Double
    var contrast: Double
    var highlights: Double
    var shadows: Double
    var whites: Double
    var blacks: Double
    var vibrance: Double
    var saturation: Double
}
