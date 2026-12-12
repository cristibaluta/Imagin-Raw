//
//  ControllerShortcutsView.swift
//  Imagin Raw
//
//  A game controller drawn from outlines, with callouts pointing to the buttons that have an action.
//  Everything is laid out in the coordinates of a reference drawing and scaled to fit.
//

import SwiftUI

struct ControllerShortcutsView: View {

    // Reference drawing space, cropped to the controller plus label margins
    nonisolated fileprivate static let k: CGFloat = 0.4
    nonisolated fileprivate static let ox: CGFloat = 100
    nonisolated fileprivate static let oy: CGFloat = -60

    private var canvas: CGSize {
        CGSize(width: (1780 + 200) * Self.k, height: 780 * Self.k)
    }
    private let outline = Color.secondary.opacity(0.7)
    private let lineWidth: CGFloat = 2

    private func ref(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (x + Self.ox) * Self.k, y: (y + Self.oy) * Self.k)
    }

    private func scaled(_ v: CGFloat) -> CGFloat {
        v * Self.k
    }

    var body: some View {
        ZStack {
            ControllerBodyShape()
                .stroke(outline, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

            // Touchpad
            RoundedRectangle(cornerRadius: scaled(30))
                .stroke(outline, lineWidth: lineWidth)
                .frame(width: scaled(315), height: scaled(180))
                .position(ref(852, 306))

            // Select / Start
            capsule(at: ref(657, 277))
            capsule(at: ref(1056, 277))

            // Home
            Circle()
                .stroke(outline, lineWidth: lineWidth)
                .frame(width: scaled(58), height: scaled(58))
                .position(ref(851, 513))

            // Thumbsticks
            stick(at: ref(695, 505))
            stick(at: ref(1008, 505))

            dpadShape
            faceButtons

            // Left side callouts
            callout("Hold: ⇧ pages in review", side: .left,
                    points: [ref(247, 100), ref(487, 100), ref(575, 200)])
            callout("Review fullscreen", side: .left,
                    points: [ref(247, 195), ref(487, 195), ref(508, 215)])
            callout("Navigate", side: .left,
                    points: [ref(247, 373), ref(462, 373)])

            // Right side callouts
            callout("Toggle review mode", side: .right,
                    points: [ref(1455, 195), ref(1215, 195), ref(1195, 215)])
            callout("Approve", side: .right, color: .green,
                    points: [ref(1455, 290), ref(1200, 290), ref(1192, 296)])
            callout(PhotoCopySheetModel.quickCopyTitle("Quick Copy to"), side: .right,
                    points: [ref(1455, 480), ref(1258, 480), ref(1165, 371), ref(1125, 371)])
            callout("Reject", side: .right, color: .red,
                    points: [ref(1455, 576), ref(1270, 576), ref(1182, 478)])
        }
        .frame(width: canvas.width, height: canvas.height)
    }

    // MARK: - Parts

    private func capsule(at point: CGPoint) -> some View {
        Capsule()
            .stroke(outline, lineWidth: lineWidth)
            .frame(width: scaled(34), height: scaled(62))
            .position(point)
    }

    private func stick(at point: CGPoint) -> some View {
        ZStack {
            Circle().stroke(outline, lineWidth: lineWidth)
            Circle().stroke(outline.opacity(0.6), lineWidth: 1).padding(scaled(24))
        }
        .frame(width: scaled(130), height: scaled(130))
        .position(point)
    }

    private var dpadShape: some View {
        DPadShape()
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
            .background(DPadShape().fill(Color.accentColor.opacity(0.25)))
            .frame(width: scaled(155), height: scaled(155))
            .position(ref(542, 372))
    }

    private var faceButtons: some View {
        ZStack {
            faceButton(.triangle, at: ref(1160, 300), color: .green, active: true)
            faceButton(.square, at: ref(1089, 371), color: .accentColor, active: true)
            faceButton(.circle, at: ref(1232, 371), color: outline, active: false)
            faceButton(.cross, at: ref(1163, 444), color: .red, active: true)
        }
    }

    private func faceButton(_ kind: FaceSymbolShape.Kind, at point: CGPoint, color: Color, active: Bool) -> some View {
        ZStack {
            Circle()
                .fill(active ? color.opacity(0.3) : Color.clear)
            Circle()
                .stroke(color, lineWidth: lineWidth)
            FaceSymbolShape(kind: kind)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: scaled(30), height: scaled(30))
        }
        .frame(width: scaled(62), height: scaled(62))
        .position(point)
    }

    private enum Side {
        case left, right
    }

    /// A polyline starting at the label and ending on the button, with a dot on the button.
    private func callout(_ text: String,
                         side: Side,
                         color: Color = .accentColor,
                         points: [CGPoint]) -> some View {
        let start = points[0]
        let labelWidth: CGFloat = 170
        let gap: CGFloat = 8
        let labelCenterX = side == .left ? start.x - gap - labelWidth / 2 : start.x + gap + labelWidth / 2

        return ZStack {
            Path { path in
                path.move(to: points[0])
                for p in points.dropFirst() {
                    path.addLine(to: p)
                }
            }
            .stroke(color.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
                .position(points[points.count - 1])

            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(color)
                .lineLimit(1)
                .frame(width: labelWidth, alignment: side == .left ? .trailing : .leading)
                .position(x: labelCenterX, y: start.y)
        }
    }
}

// MARK: - Shapes

/// Outline of the controller in reference coordinates, scaled and offset to the view's canvas.
/// The right half is defined and mirrored for the left.
private struct ControllerBodyShape: Shape {

    private static let centerX: CGFloat = 850

    func path(in rect: CGRect) -> Path {
        func mirror(_ p: CGPoint) -> CGPoint {
            CGPoint(x: 2 * Self.centerX - p.x, y: p.y)
        }
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x, y: y)
        }

        // Right half, from the top center clockwise to the bottom center
        let start = pt(850, 235)
        let segments: [(end: CGPoint, c1: CGPoint, c2: CGPoint)] = [
            (pt(1085, 225), pt(1040, 235), pt(1040, 235)),   // behind the touchpad
            (pt(1128, 202), pt(1105, 225), pt(1115, 210)),   // R2 dip
            (pt(1200, 212), pt(1160, 195), pt(1180, 200)),   // R1 bump
            (pt(1338, 680), pt(1290, 260), pt(1340, 500)),   // outer grip
            (pt(1215, 812), pt(1340, 790), pt(1270, 830)),   // grip bottom
            (pt(1090, 600), pt(1150, 800), pt(1130, 680)),   // inner grip
            (pt(1060, 595), pt(1080, 590), pt(1070, 590)),   // notch
            (pt(850, 590), pt(960, 600), pt(900, 585))       // bottom center
        ]

        var path = Path()
        path.move(to: start)
        for s in segments {
            path.addCurve(to: s.end, control1: s.c1, control2: s.c2)
        }
        // Left half, walking back to the start
        let points = [start] + segments.map(\.end)
        for i in stride(from: segments.count, to: 0, by: -1) {
            let s = segments[i - 1]
            path.addCurve(to: mirror(points[i - 1]), control1: mirror(s.c2), control2: mirror(s.c1))
        }
        path.closeSubpath()

        let k = ControllerShortcutsView.k
        return path.applying(CGAffineTransform(a: k, b: 0, c: 0, d: k,
                                               tx: ControllerShortcutsView.ox * k,
                                               ty: ControllerShortcutsView.oy * k))
    }
}

/// A d-pad made of four separate arms, each with a pointed end towards the center.
private struct DPadShape: Shape {

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let half = w * 0.17        // half the arm width
        let inset = w * 0.05       // rounding of the outer corners
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let gap = w * 0.06         // distance between the tip and the center

        // Arm pointing up, in coordinates relative to the center
        let top = -w / 2
        let shoulder = -w * 0.20
        let tip = -gap
        let up: [CGPoint] = [
            CGPoint(x: -half, y: top + inset),
            CGPoint(x: -half + inset, y: top),
            CGPoint(x: half - inset, y: top),
            CGPoint(x: half, y: top + inset),
            CGPoint(x: half, y: shoulder),
            CGPoint(x: 0, y: tip),
            CGPoint(x: -half, y: shoulder)
        ]

        var path = Path()
        for quarter in 0..<4 {
            let angle = CGFloat(quarter) * .pi / 2
            let c = cos(angle), s = sin(angle)
            let pts = up.map {
                CGPoint(x: center.x + $0.x * c - $0.y * s, y: center.y + $0.x * s + $0.y * c)
            }
            path.move(to: pts[0])
            for p in pts.dropFirst() {
                path.addLine(to: p)
            }
            path.closeSubpath()
        }
        return path
    }
}

/// The PlayStation face button symbols: triangle, circle, cross, square.
private struct FaceSymbolShape: Shape {

    enum Kind { case triangle, circle, cross, square }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch kind {
            case .triangle:
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            case .circle:
                path.addEllipse(in: rect)
            case .cross:
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            case .square:
                path.addRect(rect)
        }
        return path
    }
}
