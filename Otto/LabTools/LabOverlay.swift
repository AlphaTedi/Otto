#if DEBUG || OTTO_LAB
import AppKit
import SwiftUI

// MARK: - The overlay over the notch (click-through)
//
// A borderless panel kept exactly on the notch window, one level above it,
// that never takes a click: the tools read the mouse through a local monitor
// (LabTools) and this only draws — the hovered component's box and size, the
// pinned one, the distances between them (Figma's ⌥-hover), rulers with a
// crosshair, and the notes' numbered marks.

enum LabOverlayPanel {
    @MainActor
    static func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: LabOverlayView().ottoSurface(.container).darkGroundSurface()
            .environment(\.dsInspectSilenced, true))
        return panel
    }
}

private struct LabOverlayView: View {
    @ObservedObject private var tools = LabTools.shared

    /// The inspector's colour and the measurements' (Figma's red).
    private let inspectTint = PanelMetrics.accent
    private let measureTint = DSColor.recording
    private let noteTint = SpaceTint.notes.base.color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if tools.rulers { rulers(in: proxy.size) }
                if let pinned = tools.pinned { box(pinned, tint: measureTint, solid: true) }
                if let hover = tools.hover, tools.tool != nil, hover.frame != tools.pinned?.frame {
                    box(hover, tint: inspectTint, solid: false)
                }
                if tools.tool == .measure, let a = tools.pinned, let b = tools.hover, a.frame != b.frame {
                    distances(from: a.frame, to: b.frame)
                }
                ForEach(tools.annotations) { note in mark(note) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    // MARK: Boxes

    private func box(_ entry: DSInspectEntry, tint: Color, solid: Bool) -> some View {
        let f = entry.frame
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .strokeBorder(tint, style: StrokeStyle(lineWidth: solid ? 1.5 : 1, dash: solid ? [] : [4, 2]))
                .background(Rectangle().fill(tint.opacity(0.08)))
                .frame(width: f.width, height: f.height)
                .offset(x: f.minX, y: f.minY)
            tag("\(entry.name)  \(Int(f.width))×\(Int(f.height))", tint: tint)
                .offset(x: f.minX, y: max(0, f.minY - DSSpace.xl - DSSpace.s))
        }
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(DSType.caption)
            .monospacedDigit()
            .foregroundStyle(DSColor.onAccentFill)
            .padding(.horizontal, DSSpace.xs)
            .padding(.vertical, DSSpace.xxs)
            .background(DSShape.squircle(DSRadius.checkbox).fill(tint))
            .fixedSize()
    }

    // MARK: Distances

    /// Between two boxes, as Figma measures them: the gaps between facing
    /// edges, or the insets when one holds the other.
    @ViewBuilder
    private func distances(from a: CGRect, to b: CGRect) -> some View {
        if b.contains(a) || a.contains(b) {
            let outer = b.contains(a) ? b : a, inner = b.contains(a) ? a : b
            line(CGPoint(x: outer.minX, y: inner.midY), CGPoint(x: inner.minX, y: inner.midY))
            line(CGPoint(x: inner.maxX, y: inner.midY), CGPoint(x: outer.maxX, y: inner.midY))
            line(CGPoint(x: inner.midX, y: outer.minY), CGPoint(x: inner.midX, y: inner.minY))
            line(CGPoint(x: inner.midX, y: inner.maxY), CGPoint(x: inner.midX, y: outer.maxY))
        } else {
            let y = max(a.minY, b.minY) < min(a.maxY, b.maxY) ? (max(a.minY, b.minY) + min(a.maxY, b.maxY)) / 2 : a.midY
            let x = max(a.minX, b.minX) < min(a.maxX, b.maxX) ? (max(a.minX, b.minX) + min(a.maxX, b.maxX)) / 2 : a.midX
            if b.minX >= a.maxX { line(CGPoint(x: a.maxX, y: y), CGPoint(x: b.minX, y: y)) }
            if b.maxX <= a.minX { line(CGPoint(x: b.maxX, y: y), CGPoint(x: a.minX, y: y)) }
            if b.minY >= a.maxY { line(CGPoint(x: x, y: a.maxY), CGPoint(x: x, y: b.minY)) }
            if b.maxY <= a.minY { line(CGPoint(x: x, y: b.maxY), CGPoint(x: x, y: a.minY)) }
        }
    }

    /// A measured line with its length, in points.
    private func line(_ from: CGPoint, _ to: CGPoint) -> some View {
        let length = hypot(to.x - from.x, to.y - from.y)
        return ZStack(alignment: .topLeading) {
            if length > 0.5 {
                Path { path in
                    path.move(to: from)
                    path.addLine(to: to)
                }
                .stroke(measureTint, lineWidth: 1)
                tag(String(format: length.truncatingRemainder(dividingBy: 1) < 0.05 ? "%.0f" : "%.1f", length), tint: measureTint)
                    .offset(x: (from.x + to.x) / 2 + DSSpace.xxs, y: (from.y + to.y) / 2 + DSSpace.xxs)
            }
        }
    }

    // MARK: Rulers

    private func rulers(in size: CGSize) -> some View {
        let band: CGFloat = DSSpace.xxl
        return ZStack(alignment: .topLeading) {
            Canvas { context, canvas in
                context.fill(Path(CGRect(x: 0, y: 0, width: canvas.width, height: band)), with: .color(.black.opacity(0.75))) // ds-allow: the ruler's ground, a tool not the app
                context.fill(Path(CGRect(x: 0, y: 0, width: band, height: canvas.height)), with: .color(.black.opacity(0.75))) // ds-allow: the ruler's ground
                var ticks = Path()
                for x in stride(from: 0, through: canvas.width, by: 10) {
                    let long = Int(x) % 50 == 0
                    ticks.move(to: CGPoint(x: x, y: band))
                    ticks.addLine(to: CGPoint(x: x, y: band - (long ? 8 : 4)))
                    if long, x > 0 {
                        context.draw(Text("\(Int(x))").font(DSType.micro).foregroundColor(inspectTint),
                                     at: CGPoint(x: x + 2, y: 2), anchor: .topLeading)
                    }
                }
                for y in stride(from: 0, through: canvas.height, by: 10) {
                    let long = Int(y) % 50 == 0
                    ticks.move(to: CGPoint(x: band, y: y))
                    ticks.addLine(to: CGPoint(x: band - (long ? 8 : 4), y: y))
                    if long, y > 0 {
                        context.draw(Text("\(Int(y))").font(DSType.micro).foregroundColor(inspectTint),
                                     at: CGPoint(x: 2, y: y + 2), anchor: .topLeading)
                    }
                }
                context.stroke(ticks, with: .color(inspectTint), lineWidth: 1)
                if let p = tools.pointer {
                    var guides = Path()
                    guides.move(to: CGPoint(x: p.x, y: 0)); guides.addLine(to: CGPoint(x: p.x, y: canvas.height))
                    guides.move(to: CGPoint(x: 0, y: p.y)); guides.addLine(to: CGPoint(x: canvas.width, y: p.y))
                    context.stroke(guides, with: .color(inspectTint.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            if let p = tools.pointer {
                tag("\(Int(p.x)), \(Int(p.y))", tint: inspectTint)
                    .offset(x: p.x + DSSpace.m, y: p.y + DSSpace.m)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: Notes

    private func mark(_ note: LabAnnotation) -> some View {
        ZStack(alignment: .topLeading) {
            if let f = note.element?.frame {
                Rectangle()
                    .strokeBorder(noteTint, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: f.width, height: f.height)
                    .offset(x: f.minX, y: f.minY)
            }
            Text("\(note.number)")
                .font(DSType.label)
                .foregroundStyle(DSColor.onAccentFill)
                .frame(width: DSSize.controlXS - DSSpace.xs, height: DSSize.controlXS - DSSpace.xs)
                .background(Circle().fill(noteTint))
                .offset(x: note.point.x - (DSSize.controlXS - DSSpace.xs) / 2,
                        y: note.point.y - (DSSize.controlXS - DSSpace.xs) / 2)
        }
    }
}
#endif
