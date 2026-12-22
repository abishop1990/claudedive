import AppKit
import ApplicationServices
import ClaudediveCore
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// What the app's own windows need to do around the agent's actions.
@MainActor
protocol OwnUI: AnyObject {
    func isStatusItem(_ point: CGPoint) -> Bool
    func stepAside(for point: CGPoint) async -> Bool
    func stepBack()
    func releaseKeyboard() async throws
    func marksChanged(_ present: Bool)
    func paused(_ on: Bool)
}

struct Display {
    let id: CGDirectDisplayID
    let name: String
    /// Global points, from the top left of the primary display. Negative above or left of it.
    let bounds: CGRect

    /// Every screen, numbered left to right.
    @MainActor static func all() -> [Display] {
        NSScreen.screens.compactMap { screen -> Display? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return nil }
            return Display(id: id, name: screen.localizedName, bounds: CGDisplayBounds(id))
        }
        .sorted { ($0.bounds.minX, $0.bounds.minY) < ($1.bounds.minX, $1.bounds.minY) }
    }
}

/// CoreGraphics measures from the top of the primary display, AppKit from its bottom.
func flipped(_ point: CGPoint) -> CGPoint {
    CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
}

@MainActor
final class MacDesktop: Desktop {
    /// Stamped on every event we post, so they are never mistaken for the user's.
    static let eventTag: Int64 = 0x43444956
    /// Multiplies the pauses between actions.
    var pace = 1.0
    /// Largest screenshot sent. The CLI route is verified at 1366 wide without rescaling.
    var maxImage = CGSize(width: 1920, height: 1080)
    private let overlay = Overlay()
    private var takeover = Takeover()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private weak var ui: OwnUI?
    private var displayID = CGMainDisplayID()
    private var map = ScreenMap(display: .zero, image: CGSize(width: 1, height: 1))
    private let source = CGEventSource(stateID: .hidSystemState)

    init(ui: OwnUI) { self.ui = ui }

    /// Starts a task on the display under the pointer.
    func chooseDisplay() {
        let displays = Display.all()
        overlay.cover(displays.map(\.bounds))
        takeover = Takeover()
        let pointer = flipped(NSEvent.mouseLocation)
        if let display = displays.first(where: { $0.bounds.contains(pointer) }) ?? displays.first {
            select(display)
        }
    }

    private func select(_ display: Display) {
        displayID = display.id
        map = ScreenMap(display: display.bounds,
                        image: ScreenMap.fit(display.bounds.size, within: maxImage))
    }

    /// Feed every keyboard and mouse event from other apps here. Only the user's own hardware counts:
    /// events made by any program, ours included, carry that program's process ID.
    func userInput(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
        if event.type == .mouseMoved {
            takeover.mouseMoved(Double(hypot(event.deltaX, event.deltaY)), at: now)
        } else {
            takeover.used(at: now)
        }
    }

    /// True for an event Claudedive posted itself.
    func isOwn(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.eventTag
    }

    /// The user's trip to our bar is not a take-over.
    func forgetTakeover() { takeover.settled() }

    func finishTask() { overlay.model.cursor = nil }

    func annotate(_ marks: [Mark]) async throws {
        // Kept in global coordinates, so marks stay put on their own display.
        overlay.model.marks += marks.map {
            Mark(kind: $0.kind, points: $0.points.map { map.toScreen($0) }, label: $0.label)
        }
        overlay.show()
        ui?.marksChanged(true)
    }

    func clearAnnotations() {
        overlay.model.marks = []
        ui?.marksChanged(false)
    }

    func waitForUser() async throws -> Bool {
        if takeover.isActive(now) {
            overlay.model.cursor = nil
            ui?.paused(true)
            defer { ui?.paused(false) }
            while takeover.isActive(now) {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        return takeover.acted
    }

    // MARK: Displays

    func showDisplay(_ number: Int) async throws -> ActionOutput {
        let displays = Display.all()
        guard displays.indices.contains(number - 1) else {
            throw ToolError("There \(displays.count == 1 ? "is one display" : "are \(displays.count) displays").")
        }
        select(displays[number - 1])
        return try await perform(.screenshot)
    }

    func overview() async throws -> ActionOutput {
        var parts: [ActionOutput] = [.text("Overview only. Call use_display before pointing at anything.")]
        for (index, display) in Display.all().enumerated() {
            let size = ScreenMap.fit(display.bounds.size, within: CGSize(width: 900, height: 600))
            parts.append(.text("Display \(index + 1): \(display.name)"))
            parts.append(.image(try await capture(nil, display: display.id, size: size)))
        }
        return .parts(parts)
    }

    private func screenshot() async throws -> ActionOutput {
        takeover.looked()
        let image = ActionOutput.image(try await capture(nil, display: displayID, size: map.image))
        let displays = Display.all()
        guard displays.count > 1, let index = displays.firstIndex(where: { $0.id == displayID }) else { return image }
        let names = displays.enumerated().map { "\($0.offset + 1) \($0.element.name)" }.joined(separator: ", ")
        return .parts([.text("Display \(index + 1) of \(displays.count). Displays, left to right: \(names)."), image])
    }

    static var missingPermissions: [String] {
        var missing: [String] = []
        if !CGPreflightScreenCaptureAccess() { missing.append("Screen Recording") }
        if !AXIsProcessTrusted() { missing.append("Accessibility") }
        return missing
    }

    static func requestPermissions() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    // MARK: Looking

    private func capture(_ region: CGRect?, display id: CGDirectDisplayID, size full: CGSize) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw ToolError("The display is no longer available.")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        let size: CGSize
        if let region {
            // Image pixels -> display-local points, captured at native resolution.
            let scale = map.display.width / map.image.width
            let rect = CGRect(x: region.minX * scale, y: region.minY * scale,
                              width: region.width * scale, height: region.height * scale)
                .intersection(CGRect(origin: .zero, size: map.display.size))
            guard !rect.isEmpty else { throw ToolError("That region is off screen.") }
            configuration.sourceRect = rect
            let pixels = CGFloat(filter.pointPixelScale)
            size = ScreenMap.fit(CGSize(width: rect.width * pixels, height: rect.height * pixels), within: maxImage)
        } else {
            size = full
        }
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ToolError("Could not encode the screenshot.") }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ToolError("Could not encode the screenshot.") }
        return data as Data
    }

    private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value: AnyObject = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    /// The first label on the element or a near ancestor; a button's text is often on a child.
    private func label(_ start: AXUIElement?) -> String {
        var current = start
        for _ in 0..<3 {
            guard let node = current else { break }
            let role: String = attribute(node, kAXRoleAttribute) ?? ""
            // Document and window titles would make every click inside them look risky.
            if ["AXWindow", "AXWebArea", "AXApplication", "AXScrollArea"].contains(role) { break }
            let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
            var found = names.lazy.compactMap { self.attribute(node, $0) as String? }.first { !$0.isEmpty }
            if found == nil && role == "AXStaticText" { found = attribute(node, kAXValueAttribute) }
            if let found, !found.isEmpty { return String(found.prefix(80)) }
            current = element(node, kAXParentAttribute)
        }
        return ""
    }

    private func target(of action: Action) -> CGPoint? {
        switch action {
        case .click(_, _, let at?, _), .scroll(_, _, let at?, _): return map.toScreen(at)
        case .drag(_, let to, _): return map.toScreen(to)
        case .move(let to): return map.toScreen(to)
        case .click(_, _, nil, _), .mouseUp, .mouseDown, .scroll: return pointer
        default: return nil
        }
    }

    private var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// The host of the web page an element belongs to, or empty outside one.
    private func webHost(_ start: AXUIElement?) -> String {
        var current = start
        for _ in 0..<60 {
            guard let node = current else { break }
            if (attribute(node, kAXRoleAttribute) as String?) == "AXWebArea",
               let url: URL = attribute(node, "AXURL") {
                return url.host ?? ""
            }
            current = element(node, kAXParentAttribute)
        }
        return ""
    }

    private func controlRole(_ start: AXUIElement?) -> String {
        var current = start
        for _ in 0..<3 {
            guard let node = current else { break }
            let role: String = attribute(node, kAXRoleAttribute) ?? ""
            if !["AXStaticText", "AXImage", "AXGroup", "AXUnknown"].contains(role) { return role }
            current = element(node, kAXParentAttribute)
        }
        return ""
    }

    /// Whether Claude is showing permission buttons. A window too big to search counts as yes.
    private func asksPermission(_ window: AXUIElement) -> Bool {
        var stack = [window]
        var seen = 0
        while let node = stack.popLast() {
            seen += 1
            if seen > 8000 { return true }
            if (attribute(node, kAXRoleAttribute) as String?) == "AXButton" {
                let title: String = attribute(node, kAXTitleAttribute) ?? ""
                let name = title.isEmpty ? attribute(node, kAXDescriptionAttribute) ?? "" : title
                if name.split(separator: " ").count <= 6,
                   name.range(of: #"^(allow|always allow|deny|approve|yes, (allow|and))\b"#,
                              options: [.regularExpression, .caseInsensitive]) != nil { return true }
            }
            stack += (attribute(node, kAXChildrenAttribute) as [AXUIElement]?) ?? []
        }
        return false
    }

    func context(for action: Action) async -> ActionContext {
        var context = ActionContext()
        let front = NSWorkspace.shared.frontmostApplication
        context.appID = front?.bundleIdentifier ?? ""
        context.appName = front?.localizedName ?? ""
        // Electron apps only describe their contents once asked to.
        if context.appID == Safety.claudeApp, let pid = front?.processIdentifier {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                         "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        let system = AXUIElementCreateSystemWide()
        if let focused = element(system, kAXFocusedUIElementAttribute) {
            context.focusedRole = attribute(focused, kAXRoleAttribute) ?? ""
            context.webHost = webHost(focused)
            context.focusedLabel = label(focused)
            context.focusedIsSecure = (attribute(focused, kAXSubroleAttribute) as String?) == "AXSecureTextField"
        }
        if let pid = front?.processIdentifier,
           let window = element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) {
            context.windowTitle = attribute(window, kAXTitleAttribute) ?? ""
            switch action {
            case .type, .key, .holdKey:
                if context.webHost == "claude.ai" { context.permissionPrompt = asksPermission(window) }
            default: break
            }
        }
        if let point = target(of: action) {
            context.hitsOwnUI = ui?.isStatusItem(point) ?? false
            let moved = await ui?.stepAside(for: point) ?? false
            var hit = element(at: point)
            if isOurs(hit) {
                overlay.hide()
                try? await Task.sleep(nanoseconds: 80_000_000)
                hit = element(at: point)
                overlay.show()
                if isOurs(hit) { context.hitsOwnUI = true }
            }
            context.targetLabel = label(hit)
            context.targetRole = controlRole(hit)
            context.webHost = webHost(hit)
            if moved { ui?.stepBack() }
        }
        return context
    }

    private func element(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        return hit
    }

    private func isOurs(_ element: AXUIElement?) -> Bool {
        guard let element else { return false }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid == ProcessInfo.processInfo.processIdentifier
    }

    // MARK: Acting

    func perform(_ action: Action) async throws -> ActionOutput {
        if let missing = Self.missingPermissions.first {
            throw ToolError("Claudedive lacks the \(missing) permission. Tell the user to grant it in System Settings.")
        }
        let looks = switch action {
        case .screenshot, .zoom, .wait, .cursorPosition: true
        default: false
        }
        let point = target(of: action)
        var moved = false
        if let point {
            moved = await ui?.stepAside(for: point) ?? false
            overlay.show()
            let seconds = 0.22 * pace
            overlay.glide(to: point, seconds: seconds)
            try await pause(0.22)
        }
        defer { if moved { ui?.stepBack() } }
        // The user may have reached for the Mac while the pointer was on its way.
        if !looks && (takeover.isActive(now) || takeover.acted) { throw Interrupted() }

        switch action {
        case .screenshot:
            try await pause(0.35)  // let the last action finish drawing
            return try await screenshot()
        case .zoom(let region):
            return .image(try await capture(region, display: displayID, size: map.image))
        case .cursorPosition:
            if !map.display.contains(pointer),
               let index = Display.all().firstIndex(where: { $0.bounds.contains(pointer) }) {
                return .text("The pointer is on display \(index + 1).")
            }
            let p = map.toImage(pointer)
            return .text("X=\(Int(p.x)), Y=\(Int(p.y))")
        case .wait(let seconds):
            try await pause(seconds, scaled: false)
        case .move:
            mouse(.mouseMoved, at: point!)
        case .click(let button, let count, _, let modifiers):
            let at = point!
            overlay.model.pressed = true
            defer { overlay.model.pressed = false }
            mouse(.mouseMoved, at: at, flags: modifiers.flags)
            try await pause(0.05)
            let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
            case .left: (.leftMouseDown, .leftMouseUp, .left)
            case .right: (.rightMouseDown, .rightMouseUp, .right)
            case .middle: (.otherMouseDown, .otherMouseUp, .center)
            }
            for n in 1...count {
                mouse(down, at: at, button: cgButton, clicks: n, flags: modifiers.flags)
                mouse(up, at: at, button: cgButton, clicks: n, flags: modifiers.flags)
            }
        case .mouseDown:
            mouse(.leftMouseDown, at: pointer)
        case .mouseUp:
            mouse(.leftMouseUp, at: pointer)
        case .drag(let from, _, let modifiers):
            let start = map.toScreen(from), end = point!
            mouse(.mouseMoved, at: start, flags: modifiers.flags)
            mouse(.leftMouseDown, at: start, flags: modifiers.flags)
            defer { mouse(.leftMouseUp, at: pointer, flags: modifiers.flags) }
            for step in 1...15 {
                let t = CGFloat(step) / 15
                mouse(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * t,
                                                     y: start.y + (end.y - start.y) * t),
                      flags: modifiers.flags)
                try await pause(0.015)
            }
        case .scroll(let direction, let amount, _, let modifiers):
            mouse(.mouseMoved, at: point!)
            let vertical: Int32 = direction == .up ? 3 : direction == .down ? -3 : 0
            let horizontal: Int32 = direction == .left ? 3 : direction == .right ? -3 : 0
            for _ in 0..<amount {
                let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                                    wheel1: vertical, wheel2: horizontal, wheel3: 0)
                event?.flags = modifiers.flags
                post(event)
                try await pause(0.01)
            }
        case .type(let text):
            try await ui?.releaseKeyboard()
            try await type(text)
        case .key(let combo, let repeats):
            try await ui?.releaseKeyboard()
            for _ in 0..<repeats {
                try Task.checkCancellation()
                press(combo, down: true)
                press(combo, down: false)
                try await pause(0.03)
            }
        case .holdKey(let combo, let seconds):
            try await ui?.releaseKeyboard()
            press(combo, down: true)
            defer { press(combo, down: false) }
            try await pause(seconds, scaled: false)
        }
        try await pause(0.08)
        return .done
    }

    private func pause(_ seconds: Double, scaled: Bool = true) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * (scaled ? pace : 1) * 1_000_000_000))
    }

    private func post(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        event?.post(tap: .cghidEventTap)
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left,
                       clicks: Int = 1, flags: CGEventFlags = []) {
        let event = CGEvent(mouseEventSource: source, mouseType: type,
                            mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event?.flags = flags
        post(event)
    }

    private func press(_ combo: KeyCombo, down: Bool) {
        let held: [(Modifiers, CGKeyCode)] = [(.command, 55), (.shift, 56), (.option, 58), (.control, 59)]
        func send(_ code: CGKeyCode, _ isDown: Bool, _ flags: CGEventFlags) {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = flags
            post(event)
        }
        if down {
            for (m, code) in held where combo.modifiers.contains(m) { send(code, true, combo.modifiers.flags) }
        }
        if let code = combo.code { send(code, down, combo.modifiers.flags) }
        if !down {
            for (m, code) in held where combo.modifiers.contains(m) { send(code, false, []) }
        }
    }

    private func type(_ text: String) async throws {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var typed = 0
        // Moving the mouse only pauses typing; a click or key may have moved the focus, so stop.
        func yield() async throws {
            try Task.checkCancellation()
            if try await waitForUser() {
                throw Interrupted(partial: "Only the first \(typed) characters were typed.")
            }
        }
        for (index, line) in lines.enumerated() {
            var rest = Substring(line)
            while !rest.isEmpty {
                try await yield()
                let chunk = Array(String(rest.prefix(8)).utf16)
                rest = rest.dropFirst(8)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(event)
                }
                typed += chunk.count
                try await pause(0.012)
            }
            if index < lines.count - 1 {
                try await yield()
                typed += 1
                let enter = KeyCombo(modifiers: [], code: 36, name: "return")
                press(enter, down: true)
                press(enter, down: false)
                try await pause(0.03)
            }
        }
    }
}

private extension Modifiers {
    var flags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.command) { flags.insert(.maskCommand) }
        return flags
    }
}
