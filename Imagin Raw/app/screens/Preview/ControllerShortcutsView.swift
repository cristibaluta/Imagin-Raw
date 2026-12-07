//
//  ControllerShortcutsView.swift
//  Imagin Raw
//
//  A game controller drawn from outlines, with callouts pointing to the buttons that have an action.
//

import SwiftUI

struct ControllerShortcutsView: View {

    private let size = CGSize(width: 520, height: 240)
    private let outline = Color.secondary
    private let lineWidth: CGFloat = 2

    private let dpad = CGPoint(x: 150, y: 100)
    private let faceButtons = CGPoint(x: 370, y: 100)

    var body: some View {
        ZStack {
            ControllerBodyShape()
                .stroke(outline, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

            // Bumpers
            bumper(centerX: 175)
            bumper(centerX: 345)

            // Thumbsticks
            stick(at: CGPoint(x: 215, y: 140))
            stick(at: CGPoint(x: 305, y: 140))

            // Center buttons
            Circle()
                .stroke(outline, lineWidth: 1.5)
                .frame(width: 10, height: 10)
                .position(x: 240, y: 90)
            Circle()
                .stroke(outline, lineWidth: 1.5)
                .frame(width: 10, height: 10)
                .position(x: 280, y: 90)

            dpadShape
            faceButtonsShape

            // D-pad callouts
            callout("Row up", at: CGPoint(x: dpad.x, y: 14),
                    from: CGPoint(x: dpad.x, y: dpad.y - 32), to: CGPoint(x: dpad.x, y: 30))
            callout("Previous photo", at: CGPoint(x: 46, y: dpad.y),
                    from: CGPoint(x: dpad.x - 32, y: dpad.y), to: CGPoint(x: 96, y: dpad.y))
            callout("Row down", at: CGPoint(x: 110, y: 226),
                    from: CGPoint(x: dpad.x - 6, y: dpad.y + 32), to: CGPoint(x: 116, y: 210))
            callout("Next photo", at: CGPoint(x: 215, y: 226),
                    from: CGPoint(x: dpad.x + 32, y: dpad.y + 4), to: CGPoint(x: 202, y: 210))

            // Face button callout
            callout("Approve", at: CGPoint(x: faceButtons.x, y: 14), color: .green,
                    from: CGPoint(x: faceButtons.x, y: faceButtons.y - 41), to: CGPoint(x: faceButtons.x, y: 30))
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Parts

    private func bumper(centerX: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .stroke(outline, lineWidth: lineWidth)
            .frame(width: 80, height: 12)
            .position(x: centerX, y: 40)
    }

    private func stick(at point: CGPoint) -> some View {
        ZStack {
            Circle().stroke(outline, lineWidth: lineWidth)
            Circle().stroke(outline.opacity(0.5), lineWidth: 1).padding(7)
        }
        .frame(width: 40, height: 40)
        .position(point)
    }

    private var dpadShape: some View {
        DPadShape()
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
            .background(DPadShape().fill(Color.accentColor.opacity(0.25)))
            .frame(width: 66, height: 66)
            .position(dpad)
    }

    private var faceButtonsShape: some View {
        ZStack {
            faceButton("Y", offset: CGSize(width: 0, height: -28), color: .green, active: true)
            faceButton("X", offset: CGSize(width: -28, height: 0), color: outline, active: false)
            faceButton("B", offset: CGSize(width: 28, height: 0), color: outline, active: false)
            faceButton("A", offset: CGSize(width: 0, height: 28), color: outline, active: false)
        }
        .position(faceButtons)
    }

    private func faceButton(_ letter: String, offset: CGSize, color: Color, active: Bool) -> some View {
        ZStack {
            Circle()
                .fill(active ? color.opacity(0.3) : Color.clear)
            Circle()
                .stroke(color, lineWidth: active ? lineWidth : 1.5)
            Text(letter)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(color)
        }
        .frame(width: 26, height: 26)
        .offset(offset)
    }

    private func callout(_ text: String,
                         at labelPosition: CGPoint,
                         color: Color = .accentColor,
                         from start: CGPoint,
                         to end: CGPoint) -> some View {
        ZStack {
            Path { path in
                path.move(to: start)
                path.addLine(to: end)
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
                .position(start)

            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(color)
                .fixedSize()
                .position(labelPosition)
        }
    }
}

// MARK: - Shapes

/// Outline of the controller: top edge, shoulders, two grips and the bottom between them.
/// Drawn in a 520x240 coordinate space; the right half is defined and mirrored for the left.
private struct ControllerBodyShape: Shape {

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 520
        let sy = rect.height / 240

        func p(_ point: CGPoint) -> CGPoint {
            CGPoint(x: rect.minX + point.x * sx, y: rect.minY + point.y * sy)
        }
        func mirror(_ point: CGPoint) -> CGPoint {
            CGPoint(x: 520 - point.x, y: point.y)
        }

        // Right half, from the top center clockwise to the bottom center
        let start = CGPoint(x: 260, y: 56)
        let segments: [(end: CGPoint, ctrl: CGPoint)] = [
            (CGPoint(x: 385, y: 64), CGPoint(x: 320, y: 52)),   // top edge
            (CGPoint(x: 428, y: 100), CGPoint(x: 415, y: 68)),  // shoulder
            (CGPoint(x: 455, y: 185), CGPoint(x: 445, y: 135)), // outer grip
            (CGPoint(x: 418, y: 205), CGPoint(x: 462, y: 210)), // grip bottom
            (CGPoint(x: 365, y: 155), CGPoint(x: 385, y: 200)), // inner grip
            (CGPoint(x: 260, y: 172), CGPoint(x: 330, y: 172))  // bottom center
        ]

        var path = Path()
        path.move(to: p(start))
        for s in segments {
            path.addQuadCurve(to: p(s.end), control: p(s.ctrl))
        }
        // Left half, walking back to the start
        let points = [start] + segments.map(\.end)
        for i in stride(from: segments.count, to: 0, by: -1) {
            path.addQuadCurve(to: p(mirror(points[i - 1])), control: p(mirror(segments[i - 1].ctrl)))
        }
        path.closeSubpath()
        return path
    }
}

/// A plus shaped d-pad.
private struct DPadShape: Shape {

    func path(in rect: CGRect) -> Path {
        let arm = rect.width * 0.32
        let a = (rect.width - arm) / 2
        let b = a + arm
        let r = rect
        var path = Path()
        path.move(to: CGPoint(x: r.minX + a, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX + b, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX + b, y: r.minY + a))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + a))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + b))
        path.addLine(to: CGPoint(x: r.minX + b, y: r.minY + b))
        path.addLine(to: CGPoint(x: r.minX + b, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + a, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + a, y: r.minY + b))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + b))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + a))
        path.addLine(to: CGPoint(x: r.minX + a, y: r.minY + a))
        path.closeSubpath()
        return path
    }
}
