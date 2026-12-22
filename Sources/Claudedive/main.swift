import AppKit
import Carbon.HIToolbox
import ClaudediveCore
import SwiftUI

/// Takes typing without activating the app, so the app being worked on stays in front.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, AgentDelegate, OwnUI {
    private let model = PanelModel()
    private let voice = Voice()
    private let hotkeys = Hotkeys()
    private var panel: FloatingPanel!
    private var statusItem: NSStatusItem!
    private var desktop: MacDesktop!
    private var agent: Agent!
    private var toolSocket: ToolSocket!
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Claudedive")
    private lazy var history = History(folder: folder)
    private var run: Task<Void, Never>?
    private var pendingApproval: CheckedContinuation<Bool, Never>?
    private var lastNote = ""
    private var monitors: [Any] = []
    private var lastEscape: TimeInterval = 0
    private let paces: [(String, Double)] = [("Deliberate", 2.0), ("Balanced", 1.0), ("Fast", 0.35)]

    private var speaks: Bool {
        get { UserDefaults.standard.bool(forKey: "speak") }
        set { UserDefaults.standard.set(newValue, forKey: "speak") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        desktop = MacDesktop(ui: self)
        agent = Agent(transport: HTTPTransport(credential: Credentials.current), desktop: desktop)
        agent.delegate = self
        connectClaudeCode()

        let defaults = UserDefaults.standard
        model.model = defaults.string(forKey: "model") ?? model.model
        model.effort = defaults.string(forKey: "effort") ?? model.effort
        model.textSize = defaults.object(forKey: "textSize") as? Double ?? model.textSize
        if let visible = NSScreen.main?.visibleFrame { model.historyHeight = min(520, visible.height * 0.45) }
        applySettings()
        desktop.pace = defaults.object(forKey: "pace") as? Double ?? 1.0
        model.clearMarks = { [weak self] in self?.desktop.clearAnnotations() }
        model.close = { [weak self] in self?.panel.orderOut(nil) }
        model.submit = { [weak self] in self?.submit() }
        model.stop = { [weak self] in self?.stop() }
        model.toggleMic = { [weak self] in self?.toggleVoice() }
        voice.onPartial = { [weak self] in self?.model.hearing = $0 }
        voice.onUtterance = { [weak self] in self?.heard($0) }
        voice.onFailure = { [weak self] message in
            self?.showListening(false)
            self?.model.reply = message
            self?.add(.problem, message)
        }
        model.answer = { [weak self] in self?.answer($0) }
        model.settingsChanged = { [weak self] in self?.applySettings() }
        model.grant = { MacDesktop.requestPermissions() }
        model.missing = MacDesktop.missingPermissions
        model.startFresh = { [weak self] in self?.newConversation() }

        restoreConversation()
        buildMenus()
        buildPanel()
        watchInput()
        // Permissions can be granted while we run; keep the banner honest.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.missing != MacDesktop.missingPermissions else { return }
                self.model.missing = MacDesktop.missingPermissions
            }
        }
        hotkeys.add(kVK_Space, pressed: { [weak self] in Task { @MainActor in self?.toggleVoice() } })
        hotkeys.add(kVK_ANSI_Period, pressed: { [weak self] in Task { @MainActor in self?.stop() } })
        showPanel()
    }

    /// Lets the `claude` CLI drive this Mac through a private socket.
    private func connectClaudeCode() {
        guard let executable = ClaudeCode.installed else { return }
        toolSocket = ToolSocket(path: folder.appendingPathComponent("tools.sock").path,
                                server: ToolServer(agent: agent))
        do { try toolSocket.start() } catch {
            add(.problem, "\(error)")
            return
        }
        agent.claudeCode = ClaudeCode(executable: executable, socket: toolSocket.path,
                                      directory: folder.appendingPathComponent("session"),
                                      sessionID: UserDefaults.standard.string(forKey: "cliSession"))
        agent.claudeCode?.onSession = { UserDefaults.standard.set($0, forKey: "cliSession") }
    }

    /// Brings back the conversation from before the restart, and any note left for this launch.
    private func restoreConversation() {
        model.lines = history.load()
        model.resumed = !model.lines.isEmpty
        let note = history.handoff
        // With a CLI conversation to resume, Claude already remembers; otherwise tell it.
        let remembers = usesClaudeCode && agent.claudeCode?.sessionID != nil
        agent.carryOver = History.carryOver(handoff: note, lines: remembers ? [] : model.lines)
        agent.recap = { [weak self] in
            self.flatMap { History.carryOver(handoff: nil, lines: $0.model.lines) }
        }
        agent.onCarriedOver = { [weak self] in self?.history.retireHandoff() }
        if let note {
            let shown = "Handoff note:\n\(note)"
            if !model.lines.contains(where: { $0.text == shown }) { add(.claude, shown) }
            model.resumed = true
        }
    }

    /// Your Claude login unless you chose otherwise, or saved an API key.
    private var usesClaudeCode: Bool {
        guard agent.claudeCode != nil else { return false }
        return UserDefaults.standard.object(forKey: "claudeCode") as? Bool ?? !Credentials.hasKey
    }

    @objc private func toggleClaudeCode(_ item: NSMenuItem) {
        let on = !usesClaudeCode
        UserDefaults.standard.set(on, forKey: "claudeCode")
        item.state = usesClaudeCode ? .on : .off
        applySettings()
    }

    private func buildPanel() {
        panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 90),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        model.resized = { [weak self] height in
            DispatchQueue.main.async { self?.resizePanel(to: height) }
        }
        let host = NSHostingView(rootView: PanelView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        if let visible = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: visible.midX - PanelView.width / 2, y: visible.maxY - 8))
        }
    }

    /// The top edge stays put as the bar grows, unless that would push the buttons off the screen.
    private func resizePanel(to height: CGFloat) {
        var frame = panel.frame
        guard height > 0, abs(frame.height - height) > 0.5 else { return }
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        if let visible = panel.screen?.visibleFrame { frame.origin.y = max(frame.origin.y, visible.minY) }
        panel.setFrame(frame, display: true)
    }

    /// Escape twice stops a task. The user's mouse and keyboard take over from Claude.
    private func watchInput() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown,
                                           .otherMouseDown, .leftMouseDragged, .scrollWheel]
        // `elsewhere` is false for events aimed at our own bar, which don't disturb the task.
        let handle: (NSEvent, Bool) -> Void = { [weak self] event, elsewhere in
            MainActor.assumeIsolated {
                guard let self, self.model.running else { return }
                let escape = event.type == .keyDown && event.keyCode == UInt16(kVK_Escape)
                if escape && !self.desktop.isOwn(event) {
                    if event.timestamp - self.lastEscape < 1 { self.stop() }
                    self.lastEscape = event.timestamp
                }
                // Our own shortcuts aren't the user working in another app.
                let shortcut = event.type == .keyDown && event.modifierFlags.contains([.control, .option])
                    && [kVK_Space, kVK_ANSI_Period].contains(Int(event.keyCode))
                if elsewhere && !escape && !shortcut { self.desktop.userInput(event) }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { handle($0, true) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handle($0, false); return $0 }) {
            monitors.append(local)
        }
    }

    private func buildMenus() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        showListening(false)
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        _ = add("Show Bar", #selector(showPanel))
        _ = add("Start Fresh", #selector(newConversation))
        add("Speak Replies", #selector(toggleSpeech(_:))).state = speaks ? .on : .off
        let speed = NSMenu()
        let saved = UserDefaults.standard.object(forKey: "pace") as? Double ?? 1.0
        for (title, value) in paces {
            let item = speed.addItem(withTitle: title, action: #selector(setPace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = value == saved ? .on : .off
        }
        menu.addItem(withTitle: "Action Speed", action: nil, keyEquivalent: "").submenu = speed
        menu.addItem(.separator())
        _ = add("Instructions…", #selector(setInstructions))
        let login = add("Use My Claude Login (CLI)", #selector(toggleClaudeCode(_:)))
        login.state = usesClaudeCode ? .on : .off
        _ = add("Set API Key…", #selector(setKey))
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        // Accessory apps have no menu bar, but text fields need these for copy and paste.
        let main = NSMenu()
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                     ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector((action)), keyEquivalent: key)
        }
        let item = main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
        item.submenu = edit
        NSApp.mainMenu = main
    }

    @objc private func showPanel() {
        model.missing = MacDesktop.missingPermissions
        panel.orderFrontRegardless()
    }

    @objc private func newConversation() {
        stop()
        agent.reset()
        desktop.clearAnnotations()
        model.lines = []
        model.reply = ""
        model.resumed = false
        history.retireHandoff()
        history.save([])
    }

    @objc private func setPace(_ item: NSMenuItem) {
        guard let value = item.representedObject as? Double else { return }
        desktop.pace = value
        UserDefaults.standard.set(value, forKey: "pace")
        item.menu?.items.forEach { $0.state = $0 === item ? .on : .off }
    }

    @objc private func setInstructions() {
        let alert = NSAlert()
        alert.messageText = "Instructions"
        alert.informativeText = "Preferences Claude should follow every time, such as which app or folder to use."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 110))
        field.stringValue = UserDefaults.standard.string(forKey: "instructions") ?? ""
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        UserDefaults.standard.set(field.stringValue, forKey: "instructions")
        applySettings()
    }

    @objc private func toggleSpeech(_ item: NSMenuItem) {
        speaks.toggle()
        item.state = speaks ? .on : .off
        if !speaks { voice.hush() }
    }

    @objc private func setKey() {
        let alert = NSAlert()
        alert.messageText = "Anthropic API key"
        alert.informativeText = "Stored in your login Keychain. Leave empty to remove it."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn,
           !Credentials.save(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
            add(.problem, "Could not save the key to the Keychain.")
        }
    }

    private func applySettings() {
        UserDefaults.standard.set(model.model, forKey: "model")
        UserDefaults.standard.set(model.effort, forKey: "effort")
        UserDefaults.standard.set(model.textSize, forKey: "textSize")
        guard !model.running else { return }
        var config = agent.config
        config.model = model.model
        config.effort = model.effort
        config.instructions = UserDefaults.standard.string(forKey: "instructions") ?? ""
        config.useClaudeCode = usesClaudeCode
        desktop.maxImage = config.useClaudeCode ? CGSize(width: 1366, height: 900) : CGSize(width: 1920, height: 1080)
        agent.config = config
    }

    // MARK: Running

    private func submit() {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.draft = ""
        send(text)
    }

    private func send(_ text: String) {
        add(.user, text)
        voice.hush()
        dropKeyboard()
        if model.running {
            agent.steer(text)
            return
        }
        applySettings()
        model.running = true
        model.resumed = false
        model.reply = ""
        model.activity = ""
        lastNote = ""
        desktop.clearAnnotations()
        desktop.chooseDisplay()
        run = Task {
            await agent.run(text)
            desktop.finishTask()
            model.running = false
            run = nil
        }
    }

    private func stop() {
        run?.cancel()
        answer(false)
        voice.hush()
    }

    private func toggleVoice() {
        if voice.listening {
            voice.stop()
            showListening(false)
        } else {
            showPanel()
            voice.start()
            showListening(true)
        }
    }

    /// The menu bar icon shows a live microphone even when the panel is closed.
    private func showListening(_ on: Bool) {
        model.listening = on
        statusItem.button?.image = NSImage(systemSymbolName: on ? "mic.fill" : "water.waves",
                                           accessibilityDescription: "Claudedive")
    }

    /// Speech can stop a task or turn down an approval. Allowing one takes a click.
    private func heard(_ text: String) {
        if Utterance.isFiller(text) { return }
        if model.approval != nil && Utterance.isNo(text) {
            add(.user, text)
            answer(false)
        } else if model.running && Utterance.isStop(text) {
            add(.user, text)
            stop()
        } else {
            send(text)
        }
    }

    private func add(_ kind: Line.Kind, _ text: String) {
        model.lines.append(Line(kind: kind, text: text))
        if model.lines.count > 300 { model.lines.removeFirst(100) }
        history.save(model.lines)
    }

    // MARK: AgentDelegate

    func agent(_ event: AgentEvent) {
        switch event {
        case .note(let text):
            lastNote = text
            model.reply = text
            add(.claude, text)
        case .action(let text):
            model.activity = text
            add(.action, text)
        case .finished:
            if speaks { voice.say(lastNote) }
        case .problem(let text):
            model.reply = text
            add(.problem, text)
        }
    }

    func approve(_ reason: String) async -> Bool {
        if Task.isCancelled { return false }
        showPanel()
        NSSound.beep()
        if speaks { voice.say("I need your OK.") }
        model.approval = reason
        let approved = await withCheckedContinuation { pendingApproval = $0 }
        dropKeyboard()
        try? await Task.sleep(nanoseconds: 150_000_000)
        desktop.forgetTakeover()
        return approved
    }

    func hold() async {
        while voice.listening && !model.hearing.isEmpty && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private func answer(_ approved: Bool) {
        guard let continuation = pendingApproval else { return }
        pendingApproval = nil
        model.approval = nil
        continuation.resume(returning: approved)
    }

    // MARK: OwnUI

    private func dropKeyboard() {
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    func isStatusItem(_ point: CGPoint) -> Bool {
        statusItem.button?.window?.frame.contains(flipped(point)) ?? false
    }

    func stepAside(for point: CGPoint) async -> Bool {
        guard panel.isVisible, panel.frame.contains(flipped(point)) else { return false }
        panel.orderOut(nil)
        try? await Task.sleep(nanoseconds: 120_000_000)
        return true
    }

    func stepBack() {
        panel.orderFrontRegardless()
    }

    func releaseKeyboard() async throws {
        // Don't yank focus while the user is half-way through typing a correction.
        while panel.isKeyWindow && !model.draft.isEmpty {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard panel.isKeyWindow else { return }
        dropKeyboard()
        try await Task.sleep(nanoseconds: 120_000_000)
    }

    func marksChanged(_ present: Bool) {
        model.hasMarks = present
    }

    func paused(_ on: Bool) {
        model.paused = on
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { AppController() }
app.delegate = controller
app.run()
