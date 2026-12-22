import AppKit
import ClaudediveCore
import SwiftUI

final class PanelModel: ObservableObject {
    @Published var lines: [Line] = []
    @Published var draft = ""
    @Published var running = false
    @Published var listening = false
    @Published var hearing = ""
    @Published var activity = ""
    @Published var reply = ""
    @Published var approval: String?
    /// How the prompt can be answered by voice, or why a spoken answer didn't count.
    @Published var voiceHint: String?
    @Published var missing: [String] = []
    @Published var expanded = true
    @Published var paused = false
    @Published var waitingForMessage = false
    @Published var textSize: Double = 17
    /// Showing a conversation from before the last restart.
    @Published var resumed = false
    @Published var historyHeight: CGFloat = 460
    /// Width at full size. Compact has its own.
    @Published var width = PanelModel.defaultWidth
    /// True while the corner is being dragged, so the window keeps its left edge.
    private(set) var resizing = false
    var maxWidth: CGFloat = 1400
    var maxHistory: CGFloat = 900
    var defaultHistory: CGFloat = 460
    var sizeChanged: () -> Void = {}
    private var dragStart: (point: CGPoint, width: CGFloat, history: CGFloat)?
    @Published var hasMarks = false
    @Published var model = "claude-opus-5-6"
    @Published var effort = "low"

    var submit: () -> Void = {}
    var stop: () -> Void = {}
    var toggleMic: () -> Void = {}
    var answer: (Bool) -> Void = { _ in }
    var settingsChanged: () -> Void = {}
    var grant: () -> Void = {}
    var clearMarks: () -> Void = {}
    var close: () -> Void = {}
    var startFresh: () -> Void = {}
    var resized: (CGSize) -> Void = { _ in }

    static let defaultWidth: CGFloat = 760
    static let compactWidth: CGFloat = 440
    static let minWidth: CGFloat = 640
    static let minHistory: CGFloat = 120

    var shownWidth: CGFloat { expanded ? width : Self.compactWidth }

    /// Sets the full size, kept within what fits on the screen.
    func setSize(width: CGFloat, history: CGFloat) {
        self.width = min(max(width, Self.minWidth), max(maxWidth, Self.minWidth)).rounded()
        historyHeight = min(max(history, Self.minHistory), max(maxHistory, Self.minHistory)).rounded()
    }

    /// Points are in screen coordinates, which grow upwards.
    func beginResize(at point: CGPoint) {
        dragStart = (point, width, historyHeight)
        resizing = true
    }

    func resize(to point: CGPoint) {
        guard let start = dragStart else { return }
        setSize(width: start.width + point.x - start.point.x, history: start.history + start.point.y - point.y)
    }

    func endResize() {
        guard dragStart != nil else { return }
        dragStart = nil
        resizing = false
        sizeChanged()
    }

    func resetSize() {
        setSize(width: Self.defaultWidth, history: defaultHistory)
        sizeChanged()
    }

    func toggleCompact() {
        expanded.toggle()
        sizeChanged()
    }

    var status: String {
        if approval != nil { return "Needs your OK" }
        if paused { return "Paused while you use the Mac" }
        if waitingForMessage { return "Waiting for your message" }
        if !hearing.isEmpty { return hearing }
        if running { return activity.isEmpty ? "Thinking…" : activity }
        return listening ? "Listening…" : "Ready"
    }
}

/// Keeps the window where you put it while its content changes size.
struct Placement {
    /// Where you put the window, which a resize may have had to move it away from for a while.
    private var home = CGRect.null
    /// The frame the last resize left the window in. Any other frame means it has been moved since.
    var left = CGRect.null

    /// The top stays put, and so does the middle, or the left edge while the corner is being dragged.
    /// The window is only pushed back onto the screen while it is bigger than when you put it there,
    /// so the new part, such as the Allow button, can be reached. Parking it past an edge is fine.
    mutating func frame(from current: CGRect, fitting size: CGSize, on visible: CGRect?,
                        resizing: Bool) -> CGRect {
        if current != left { home = current }
        var frame = CGRect(x: resizing ? home.minX : (home.midX - size.width / 2).rounded(),
                           y: home.maxY - size.height, width: size.width, height: size.height)
        if let visible {
            if size.width > home.width {
                frame.origin.x = max(min(frame.origin.x, visible.maxX - size.width), visible.minX)
            }
            if size.height > home.height { frame.origin.y = max(frame.origin.y, visible.minY) }
        }
        if resizing { home = frame }  // dragging the corner is you placing it
        return frame
    }
}

/// Deep water: the app's own palette.
enum Theme {
    static let tide = Color(red: 0.16, green: 0.55, blue: 0.62)
    static let coral = Color(red: 0.91, green: 0.42, blue: 0.32)
}

/// The bar at the top of the screen: status, conversation, approvals and the message field.
struct PanelView: View {
    static let textSizes: [(String, Double)] = [("Small", 14), ("Medium", 17), ("Large", 20), ("Extra large", 24)]
    @ObservedObject var model: PanelModel

    private var size: CGFloat { model.textSize }
    private var body_: Font { .system(size: size) }
    private var small: Font { .system(size: size - 3) }
    private var heading: Font { .system(size: size, weight: .semibold) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusRow
            if !model.missing.isEmpty { permissions }
            if model.expanded {
                settings
                history
            } else if !model.reply.isEmpty {
                CappedScroll(maxHeight: min(model.historyHeight, 140)) { wrapped(model.reply) }
            }
            if model.resumed && !model.running { resumedBanner }
            if let reason = model.approval { approvalCard(reason) }
            composer
        }
        .font(body_)
        .controlSize(.large)
        .padding(16)
        .frame(width: model.shownWidth)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(
            model.listening ? Theme.coral.opacity(0.7) : Theme.tide.opacity(0.5), lineWidth: 1.5))
        .overlay(alignment: .bottomTrailing) {
            if model.expanded { ResizeGrip(model: model).frame(width: 14, height: 14).padding(4) }
        }
        // Take the height the content needs, and tell the window to match.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { model.resized($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.model) { model.settingsChanged() }
        .onChange(of: model.effort) { model.settingsChanged() }
        .onChange(of: model.textSize) { model.settingsChanged() }
    }

    /// Text that always wraps to its full height.
    private func wrapped(_ text: String) -> some View {
        Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            Circle().fill(model.running || model.listening ? Theme.coral : Theme.tide).frame(width: 11, height: 11)
            Text(model.status).font(heading).lineLimit(model.expanded ? 3 : 2).truncationMode(.head)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if model.expanded && !model.lines.isEmpty && !model.running && !model.resumed {
                pill("Start fresh", filled: false) { model.startFresh() }
            }
            if model.hasMarks { pill("Clear marks", filled: false) { model.clearMarks() } }
            if model.running { pill("Stop", filled: true) { model.stop() } }
            icon(model.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                 model.expanded ? "Compact" : "Full size") { model.toggleCompact() }
            icon("xmark", "Hide") { model.close() }
        }
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).padding(4).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }

    /// A button that grows with the text size, which system buttons don't.
    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(heading)
                .foregroundStyle(filled ? Color.white : Color.primary)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(filled ? Theme.coral : Color.primary.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }

    private var composer: some View {
        HStack(spacing: 10) {
            Button { model.toggleMic() } label: {
                Image(systemName: model.listening ? "mic.fill" : "mic")
                    .foregroundStyle(model.listening ? Theme.coral : .primary)
                    .padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Voice on or off (⌃⌥Space)")
            TextField(model.approval != nil ? "Or tell me something else…"
                          : model.running ? "Add a correction…" : "What should I do?", text: $model.draft,
                      axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .onSubmit { model.submit() }
        }
    }

    private var settings: some View {
        HStack(spacing: 14) {
            Picker("Model", selection: $model.model) {
                Text("Opus 5.6").tag("claude-opus-5-6")
                Text("Sonnet 5.6").tag("claude-sonnet-5-6")
                Text("Haiku 5.5").tag("claude-haiku-5-5")
            }
            .disabled(model.running)
            Picker("Effort", selection: $model.effort) {
                Text("Quick").tag("low")
                Text("Balanced").tag("medium")
                Text("Careful").tag("high")
            }
            .disabled(model.running)
            Picker("Text size", selection: $model.textSize) {
                ForEach(Self.textSizes, id: \.1) { Text($0.0).tag($0.1) }
            }
            .fixedSize()  // its own choices are the longest, so the other two give way
        }
    }

    private var resumedBanner: some View {
        HStack(spacing: 10) {
            Text("Picked up your last conversation.").fixedSize(horizontal: false, vertical: true)
            Spacer()
            pill("Start fresh", filled: false) { model.startFresh() }
        }
        .padding(10)
        .background(Theme.tide.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
    }

    private var permissions: some View {
        HStack {
            Text("Needs \(model.missing.joined(separator: " and ")). Relaunch after granting.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            pill("Grant…", filled: false) { model.grant() }
        }
        .padding(10)
        .background(Theme.coral.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
    }

    private var history: some View {
        Conversation(lines: model.lines, height: model.historyHeight) { row($0) }
    }

    @ViewBuilder private func row(_ line: Line) -> some View {
        switch line.kind {
        case .user:
            Text(line.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.tide.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 80)
        case .claude:
            wrapped(line.text)
        case .action:
            wrapped(line.text).font(small).foregroundStyle(.secondary)
        case .problem:
            wrapped(line.text).foregroundStyle(Theme.coral)
        }
    }

    private func approvalCard(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow this?").font(.system(size: size + 3, weight: .bold))
            CappedScroll(maxHeight: 220) { wrapped(reason) }
            if let hint = model.voiceHint { wrapped(hint).font(small).foregroundStyle(.secondary) }
            HStack(spacing: 10) {
                Spacer()
                pill("Don't Allow", filled: false) { model.answer(false) }
                pill("Allow", filled: true) { model.answer(true) }
            }
        }
        .padding(12)
        .background(Theme.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The corner you drag to resize the bar; double-click for the usual size. An AppKit view, so the
/// drag resizes instead of moving the window.
private struct ResizeGrip: NSViewRepresentable {
    let model: PanelModel

    func makeNSView(context: Context) -> Handle { Handle(model: model) }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView {
        private let model: PanelModel

        init(model: PanelModel) {
            self.model = model
            super.init(frame: .zero)
            toolTip = "Drag to resize. Double-click for the usual size."
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

        private func point(_ event: NSEvent) -> CGPoint {
            window?.convertPoint(toScreen: event.locationInWindow) ?? .zero
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { model.resetSize() } else { model.beginResize(at: point(event)) }
        }

        override func mouseDragged(with event: NSEvent) { model.resize(to: point(event)) }
        override func mouseUp(with event: NSEvent) { model.endResize() }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.secondaryLabelColor.setStroke()
            let lines = NSBezierPath()
            for inset in [2.0, 6.0, 10.0] {
                lines.move(to: NSPoint(x: inset, y: 1))
                lines.line(to: NSPoint(x: bounds.maxX - 1, y: bounds.maxY - inset))
            }
            lines.lineWidth = 1
            lines.stroke()
        }
    }
}

/// As tall as its content, up to a limit, then it scrolls.
private struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 20

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
        }
        .frame(height: min(height, maxHeight))
    }
}

/// The conversation. It follows new messages unless you have scrolled up to read earlier ones.
private struct Conversation<Row: View>: View {
    let lines: [Line]
    let height: CGFloat
    @ViewBuilder let row: (Line) -> Row
    @State private var atEnd = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if lines.isEmpty {
                        Text("Nothing yet. ⌃⌥Space turns voice on or off. Esc twice stops a task.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(lines) { line in row(line).id(line.id) }
                    Color.clear.frame(height: 1).id("end")
                        .onAppear { atEnd = true }
                        .onDisappear { atEnd = false }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: height)
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: lines.last?.id) {
                // Your own message always brings you back down.
                if atEnd || lines.last?.kind == .user { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }
}
