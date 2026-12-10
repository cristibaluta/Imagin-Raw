//
//  KeyboardShortcutsView.swift
//  Imagin Raw
//
//  A partial keyboard that hints where the keys are, with callouts pointing to the keys that have an action.
//  Modifier variations (⌥, ⌘) are grouped on the same callout as the plain key.
//

import SwiftUI

struct KeyboardShortcutsView: View {

    private let pitch: CGFloat = 36
    private let keySize: CGFloat = 32
    private let kx: CGFloat = 150
    private let ky: CGFloat = 60
    private let canvas = CGSize(width: 860, height: 365)
    private let arrowGlyphs = ["↑", "↓", "←", "→"]

    private let outline = Color.secondary.opacity(0.35)

    private struct KeyCap: Identifiable {
        let id = UUID()
        let label: String
        let row: Int
        let x: CGFloat
        var w: CGFloat = 1
        var isModifier = false
    }

    private enum Side {
        case left, right, top
    }

    // MARK: - Layout

    private var keys: [KeyCap] {
        var result: [KeyCap] = []
        let rows: [(String, CGFloat)] = [
            ("1234567890-=", 0),
            ("qwertyuiop[]", 0.5),
            ("asdfghjkl;'", 0.75),
            ("zxcvbnm,./", 1.25)
        ]
        for (row, item) in rows.enumerated() {
            for (i, ch) in item.0.enumerated() {
                result.append(KeyCap(label: String(ch), row: row, x: item.1 + CGFloat(i)))
            }
        }
        result.append(KeyCap(label: "⌫", row: 0, x: 12, w: 1.6))
        result.append(KeyCap(label: "⌥", row: 4, x: 3.0, w: 1.25, isModifier: true))
        result.append(KeyCap(label: "⌘", row: 4, x: 4.25, w: 1.25, isModifier: true))
        result.append(KeyCap(label: "space", row: 4, x: 5.5, w: 5.5))
        // Arrow keys, inverted T
        result.append(KeyCap(label: "↑", row: 3, x: 13.25))
        result.append(KeyCap(label: "←", row: 4, x: 12.25))
        result.append(KeyCap(label: "↓", row: 4, x: 13.25))
        result.append(KeyCap(label: "→", row: 4, x: 14.25))
        return result
    }

    private func activeColor(_ label: String) -> Color? {
        switch label {
            case "a": return .green
            case "x": return .red
            case "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-",
                 "z", "s", "g", "f", "c", "space", "⌫", "↑", "↓", "←", "→":
                return .accentColor
            default: return nil
        }
    }

    private func left(_ x: CGFloat) -> CGFloat { kx + x * pitch }
    private func mid(_ x: CGFloat) -> CGFloat { kx + x * pitch + keySize / 2 }
    private func rowTop(_ row: Int) -> CGFloat { ky + CGFloat(row) * pitch }
    private func rowMid(_ row: Int) -> CGFloat { rowTop(row) + keySize / 2 }
    private var keyboardBottom: CGFloat { rowTop(4) + keySize }

    // MARK: - Body

    var body: some View {
        ZStack {
            ForEach(keys) { key in
                keyView(key)
            }

            // Left
            callout("Approve", side: .left, color: .green,
                    points: [CGPoint(x: kx - 22, y: rowMid(2)), CGPoint(x: left(0.75) - 1, y: rowMid(2))])
            callout("Zoom in/out", sub: "⌘ Z  Undo trash", side: .left,
                    points: [CGPoint(x: kx - 22, y: rowMid(3)), CGPoint(x: left(1.25) - 1, y: rowMid(3))])

            // Top
            bracket(from: 0, to: 4)
            callout("1–5  Rating", sub: "⌥ 1–5  Filter by rating", side: .top,
                    points: [CGPoint(x: mid(2), y: ky - 26), CGPoint(x: mid(2), y: ky - 9)])
            bracket(from: 5, to: 9)
            callout("6–0  Labels", sub: "⌥ 6–0  Filter by label", side: .top,
                    points: [CGPoint(x: mid(7), y: ky - 26), CGPoint(x: mid(7), y: ky - 9)])
            callout("Remove label", side: .top,
                    points: [CGPoint(x: mid(10), y: ky - 26), CGPoint(x: mid(10), y: ky - 1)])

            // Right
            callout("Move to Trash", sub: "with ⌘", side: .right,
                    points: [CGPoint(x: left(12) + 1.6 * pitch + 22, y: rowMid(0)),
                             CGPoint(x: left(12) + 1.6 * pitch - 3, y: rowMid(0))])

            // Bottom, staggered so the labels don't cross the lines
            below("Toggle review mode", x: mid(5.5 + 2.75 - 0.5), keyBottom: rowTop(4) + keySize, depth: 12)
            below("Navigate", x: mid(13.25), keyBottom: rowTop(4) + keySize, depth: 12)
            below("Toggle grid type", x: mid(4.75), keyBottom: rowTop(2) + keySize, depth: 34)
            below("Reject", sub: "⌥ Filter by rejected", color: .red,
                  x: mid(2.25), keyBottom: rowTop(3) + keySize, depth: 100)
            below("Toggle review in fullscreen", x: mid(3.75), keyBottom: rowTop(2) + keySize, depth: 56)
            below("Quick copy to", sub: "⌥ C", x: mid(3.25), keyBottom: rowTop(3) + keySize, depth: 78)
            below("Toggle sidebar", x: mid(1.75), keyBottom: rowTop(2) + keySize, depth: 122)
        }
        .frame(width: canvas.width, height: canvas.height)
    }

    // MARK: - Parts

    /// A square bracket above the number row covering the keys from `from` to `to` (key indices).
    private func bracket(from: CGFloat, to: CGFloat, color: Color = .accentColor) -> some View {
        let x1 = left(from) + keySize * 0.2
        let x2 = left(to) + keySize * 0.8
        return Path { path in
            path.move(to: CGPoint(x: x1, y: ky - 3))
            path.addLine(to: CGPoint(x: x1, y: ky - 9))
            path.addLine(to: CGPoint(x: x2, y: ky - 9))
            path.addLine(to: CGPoint(x: x2, y: ky - 3))
        }
        .stroke(color.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }

    private func keyView(_ key: KeyCap) -> some View {
        let color = activeColor(key.label)
        let width = key.w * pitch - (pitch - keySize)
        let shape = RoundedRectangle(cornerRadius: 6)
        return ZStack {
            shape.fill((color ?? .clear).opacity(0.25))
            if key.isModifier {
                shape.stroke(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            } else {
                shape.stroke(color ?? outline, lineWidth: color == nil ? 1.5 : 2)
            }
            if key.label.count == 1 || key.isModifier || key.label == "⌫" || key.label == "space" {
                Text(key.label == "space" ? "" : key.label.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(color ?? (key.isModifier ? Color.accentColor : Color.secondary.opacity(0.5)))
            }
        }
        .frame(width: width, height: keySize)
        .position(x: left(key.x) + width / 2, y: rowMid(key.row))
    }

    /// Vertical line from a key down to a depth under the keyboard, with the label to the right.
    private func below(_ title: String, sub: String? = nil, color: Color = .accentColor,
                       x: CGFloat, keyBottom: CGFloat, depth: CGFloat) -> some View {
        let y = keyboardBottom + depth
        return callout(title, sub: sub, side: .right, color: color, inline: true,
                       points: [CGPoint(x: x + 14, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: keyBottom + 1)])
    }

    /// A polyline starting at the label and ending on the key, with a dot on the key.
    private func callout(_ title: String,
                         sub: String? = nil,
                         side: Side,
                         color: Color = .accentColor,
                         inline: Bool = false,
                         points: [CGPoint]) -> some View {
        let start = points[0]
        let labelWidth: CGFloat = 150
        let labelHeight: CGFloat = 30
        let gap: CGFloat = 8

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

            switch side {
                case .left:
                    label(title, sub: sub, color: color, inline: inline, alignment: .trailing)
                        .frame(width: labelWidth, height: labelHeight, alignment: .trailing)
                        .position(x: start.x - gap - labelWidth / 2, y: start.y)
                case .right:
                    label(title, sub: sub, color: color, inline: inline, alignment: .leading)
                        .frame(width: inline ? 260 : labelWidth, height: labelHeight, alignment: .leading)
                        .position(x: start.x + gap + (inline ? 130 : labelWidth / 2), y: start.y)
                case .top:
                    label(title, sub: sub, color: color, inline: inline, alignment: .center)
                        .frame(width: labelWidth, height: labelHeight, alignment: .bottom)
                        .position(x: start.x, y: start.y - 4 - labelHeight / 2)
            }
        }
    }

    @ViewBuilder
    private func label(_ title: String, sub: String?, color: Color, inline: Bool,
                       alignment: HorizontalAlignment) -> some View {
        if inline {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(color)
                if let sub {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .lineLimit(1)
            .fixedSize()
        } else {
            VStack(alignment: alignment, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(color)
                if let sub {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
    }
}
