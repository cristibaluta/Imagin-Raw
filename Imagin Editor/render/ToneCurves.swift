import Foundation
import SwiftXMP

/// Builds the per-channel 1D curve applied with `CIColorCurves`, in sRGB-encoded values.
///
/// Order: Blacks, Whites, Contrast and positive Highlights as curve shapes, then the user's
/// parametric curve and point curves, then the look's curves blended by its amount.
/// The shapes are uncalibrated stand-ins for Camera Raw's, chosen to move the same way.
enum ToneCurves {
    static let sampleCount = 1024

    /// Interleaved RGB `Float` samples over 0...1, or `nil` when the curve is the identity.
    static func curvesData(for recipe: RenderRecipe) -> Data? {
        let adjustments = recipe.adjustments
        let user = ChannelCurves(recipe.develop)
        let look = recipe.look.map { ChannelCurves($0.parameters) }
        let amount = recipe.lookAmount

        var samples = [Float](repeating: 0, count: sampleCount * 3)
        var isIdentity = true
        for i in 0..<sampleCount {
            let x = Double(i) / Double(sampleCount - 1)
            var rgb = user.apply(sliderCurve(x, adjustments))
            if let look, amount > 0, !look.isIdentity {
                let shaped = (look.apply(rgb.0), look.apply(rgb.1), look.apply(rgb.2))
                rgb = (rgb.0 + amount * (shaped.0.0 - rgb.0),
                       rgb.1 + amount * (shaped.1.1 - rgb.1),
                       rgb.2 + amount * (shaped.2.2 - rgb.2))
            }
            let out = [rgb.0, rgb.1, rgb.2].map { Float(min(max($0, 0), 1)) }
            if out.contains(where: { abs(Double($0) - x) > 1e-4 }) { isIdentity = false }
            samples[i * 3] = out[0]
            samples[i * 3 + 1] = out[1]
            samples[i * 3 + 2] = out[2]
        }
        if isIdentity { return nil }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Blacks and Whites move the ends, Contrast is an S around the middle, positive Highlights
    /// lift the upper tones. Negative Highlights and Shadows are local (`CIHighlightShadowAdjust`).
    static func sliderCurve(_ x: Double, _ a: Adjustments) -> Double {
        var v = x
        v += a.blacks / 100 * 0.15 * pow(1 - v, 3)
        v += a.whites / 100 * 0.15 * pow(v, 3)
        v = min(max(v, 0), 1)
        // Monotone while the amplitude stays under 1/(2π).
        v -= a.contrast / 100 * 0.1 * sin(2 * .pi * v)
        if a.highlights > 0 {
            v += a.highlights / 100 * 0.1 * bump(v, center: 0.8, halfWidth: 0.25)
        }
        return v
    }

    /// 1 at `center`, falling smoothly to 0 at `halfWidth` away.
    static func bump(_ x: Double, center: Double, halfWidth: Double) -> Double {
        let t = (x - center) / halfWidth
        guard abs(t) < 1 else { return 0 }
        let k = 1 - t * t
        return k * k
    }
}

/// The parametric and point curves of one set of develop settings.
struct ChannelCurves {
    let parametric: ParametricCurve?
    let master: PointCurve?
    let red: PointCurve?
    let green: PointCurve?
    let blue: PointCurve?

    init(_ settings: DevelopSettings) {
        parametric = ParametricCurve(settings)
        master = PointCurve(settings.toneCurve)
        red = PointCurve(settings.toneCurveRed)
        green = PointCurve(settings.toneCurveGreen)
        blue = PointCurve(settings.toneCurveBlue)
    }

    var isIdentity: Bool {
        parametric == nil && master == nil && red == nil && green == nil && blue == nil
    }

    func apply(_ x: Double) -> (Double, Double, Double) {
        var v = parametric?(x) ?? x
        v = master?(v) ?? v
        return (red?(v) ?? v, green?(v) ?? v, blue?(v) ?? v)
    }
}

/// Camera Raw's parametric curve: four regions split at 25/50/75 by default, each pushed up or
/// down by its slider. Approximated with a smooth bump per region.
struct ParametricCurve {
    private let regions: [(center: Double, halfWidth: Double, amount: Double)]

    init?(_ s: DevelopSettings) {
        let values = [s.parametricShadows, s.parametricDarks, s.parametricLights, s.parametricHighlights]
            .map { Double($0 ?? 0) / 100 }
        guard values.contains(where: { $0 != 0 }) else { return nil }
        let splits = [0,
                      Double(s.parametricShadowSplit ?? 25) / 100,
                      Double(s.parametricMidtoneSplit ?? 50) / 100,
                      Double(s.parametricHighlightSplit ?? 75) / 100,
                      1]
        regions = (0..<4).compactMap { i in
            guard values[i] != 0 else { return nil }
            let low = splits[i], high = splits[i + 1]
            return ((low + high) / 2, max(high - low, 0.05), values[i])
        }
    }

    func callAsFunction(_ x: Double) -> Double {
        // Keep black and white in place.
        let ends = min(1, x / 0.05) * min(1, (1 - x) / 0.05)
        var delta = 0.0
        for region in regions {
            delta += region.amount * 0.12 * ToneCurves.bump(x, center: region.center, halfWidth: region.halfWidth)
        }
        return x + delta * max(ends, 0)
    }
}

/// A Camera Raw point curve, interpolated with a monotone cubic (Fritsch–Carlson).
/// Camera Raw's own spline may overshoot slightly where this one doesn't.
struct PointCurve {
    private let xs: [Double]
    private let ys: [Double]
    private let tangents: [Double]

    init?(_ curve: ToneCurve?) {
        guard let curve, !curve.isLinear else { return nil }
        var points: [CurvePoint] = []
        for point in curve.points.sorted(by: { $0.x < $1.x }) {
            if points.last?.x == point.x { points.removeLast() }
            points.append(point)
        }
        guard points.count >= 2 else { return nil }
        let xs = points.map { Double($0.x) / 255 }
        let ys = points.map { Double($0.y) / 255 }
        self.xs = xs
        self.ys = ys

        let n = xs.count
        let slopes: [Double] = (0..<n - 1).map { i -> Double in
            (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i])
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = slopes[0]
        m[n - 1] = slopes[n - 2]
        for i in 1..<max(n - 1, 1) {
            m[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
        }
        for i in 0..<n - 1 {
            if slopes[i] == 0 {
                m[i] = 0
                m[i + 1] = 0
                continue
            }
            let a: Double = m[i] / slopes[i]
            let b: Double = m[i + 1] / slopes[i]
            let s: Double = a * a + b * b
            if s > 9 {
                let t: Double = 3 / s.squareRoot()
                m[i] = t * a * slopes[i]
                m[i + 1] = t * b * slopes[i]
            }
        }
        tangents = m
    }

    func callAsFunction(_ x: Double) -> Double {
        guard let first = xs.first, let last = xs.last else { return x }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var i = 0
        while xs[i + 1] < x { i += 1 }
        let h = xs[i + 1] - xs[i]
        let t = (x - xs[i]) / h
        let t2: Double = t * t
        let t3: Double = t2 * t
        let start: Double = (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * tangents[i]
        let end: Double = (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * tangents[i + 1]
        return start + end
    }
}
