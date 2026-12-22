import AppKit
import ClaudediveCore
import SwiftUI

/// Claude's pointer and drawings, in global display coordinates.
final class OverlayModel: ObservableObject {
    @Published var marks: [Mark] = []
    @Published var cursor: CGPoint?
    @Published var pressed = false
}

private struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    /// Where this window's display starts.
    let origin: CGPoint

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.marks.enumerated()), id: \.offset) { _, mark in shape(mark) }
            if let cursor = model.cursor { pointer.position(cursor) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .offset(x: -origin.x, y: -origin.y)
    }

    /// A ring with a solid centre, so it can't be mistaken for the user's own arrow.
    private var pointer: some View {
        ZStack {
            Circle().fill(Theme.coral.opacity(model.pressed ? 0.45 : 0.18))
            Circle().stroke(Theme.coral, lineWidth: 2)
            Circle().fill(Theme.coral).frame(width: 7, height: 7)
        }
        .frame(width: model.pressed ? 26 : 34, height: model.pressed ? 26 : 34)
    }

    @ViewBuilder private func shape(_ mark: Mark) -> some View {
        let from = mark.points[0]
        let to = mark.points.count > 1 ? mark.points[1] : from
        switch mark.kind {
        case .circle:
            Circle().stroke(Theme.coral, lineWidth: 4).frame(width: 56, height: 56).position(from)
            tag(mark.label, at: CGPoint(x: from.x, y: from.y + 46))
        case .box:
            let rect = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                              width: abs(to.x - from.x), height: abs(to.y - from.y))
            RoundedRectangle(cornerRadius: 8).stroke(Theme.coral, lineWidth: 4)
                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
            tag(mark.label, at: CGPoint(x: rect.midX, y: rect.maxY + 16))
        case .arrow:
            Arrow(from: from, to: to)
                .stroke(Theme.coral, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            tag(mark.label, at: CGPoint(x: from.x, y: from.y - 16))
        case .note:
            tag(mark.label, at: from)
        }
    }

    @ViewBuilder private func tag(_ label: String, at point: CGPoint) -> some View {
        if !label.isEmpty {
            Text(label).font(.callout.bold()).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Theme.coral, in: RoundedRectangle(cornerRadius: 8))
                .fixedSize()
                .position(point)
        }
    }
}

private struct Arrow: Shape {
    let from: CGPoint
    let to: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        let angle = atan2(to.y - from.y, to.x - from.x)
        for side in [2.6, -2.6] {
            path.move(to: to)
            path.addLine(to: CGPoint(x: to.x + 18 * cos(angle + side), y: to.y + 18 * sin(angle + side)))
        }
        return path
    }
}

/// A click-through window on every display.
@MainActor
final class Overlay {
    let model = OverlayModel()
    private var windows: [NSWindow] = []

    var hasContent: Bool { !model.marks.isEmpty || model.cursor != nil }

    func cover(_ displays: [CGRect]) {
        hide()
        model.marks = []
        model.cursor = nil
        windows = displays.map { bounds in
            let origin = flipped(CGPoint(x: bounds.minX, y: bounds.maxY))
            let window = NSWindow(contentRect: NSRect(origin: origin, size: bounds.size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.contentView = NSHostingView(rootView: OverlayView(model: model, origin: bounds.origin))
            window.setFrame(NSRect(origin: origin, size: bounds.size), display: true)
            window.orderFrontRegardless()
            return window
        }
    }

    /// `point` is in global display coordinates.
    func glide(to point: CGPoint, seconds: Double) {
        withAnimation(.easeInOut(duration: seconds)) { model.cursor = point }
    }

    func hide() { windows.forEach { $0.orderOut(nil) } }
    func show() { windows.forEach { $0.orderFrontRegardless() } }
}
