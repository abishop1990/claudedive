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
    private var placement: Placement!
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
    private var barTouched: TimeInterval = 0
    private let paces: [(String, Double)] = [("Deliberate", 2.0), ("Balanced", 1.0), ("Fast", 0.35)]

    /// Off until you turn it on: anyone the microphone hears could be the one saying "yes".
    private var voiceAllows: Bool {
        get { UserDefaults.standard.bool(forKey: "voiceAllow") }
        set { UserDefaults.standard.set(newValue, forKey: "voiceAllow") }
    }
    private var promptShown: TimeInterval = 0
    private var voiceAllowItem: NSMenuItem!

    /// Talk to a pet or a person is left out. On unless you turn it off.
    private var ignoresSideTalk: Bool {
        get { UserDefaults.standard.object(forKey: "ignoreSideTalk") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "ignoreSideTalk") }
    }
    private lazy var sideTalk = SideTalk(
        transport: HTTPTransport(credential: Credentials.current), executable: ClaudeCode.installed,
        directory: folder.appendingPathComponent("sidetalk"),
        usageFile: folder.appendingPathComponent("usage.jsonl"))
    /// Spoken words whose audience is still being judged.
    private var judging = 0
    /// Moves when Stop or Start Fresh means whatever was said before no longer counts.
    private var hearingEra = 0

    private var speaks: Bool {
        get { UserDefaults.standard.bool(forKey: "speak") }
        set { UserDefaults.standard.set(newValue, forKey: "speak") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        desktop = MacDesktop(ui: self)
        agent = Agent(transport: HTTPTransport(credential: Credentials.current), desktop: desktop)
        agent.delegate = self
        connectClaudeCode()
        tidy()  // whatever an earlier run left behind

        let defaults = UserDefaults.standard
        model.model = defaults.string(forKey: "model") ?? model.model
        model.effort = defaults.string(forKey: "effort") ?? model.effort
        model.textSize = defaults.object(forKey: "textSize") as? Double ?? model.textSize
        if let visible = NSScreen.main?.visibleFrame {
            model.maxWidth = visible.width - 16
            model.maxHistory = visible.height - 320
            model.defaultHistory = min(520, visible.height * 0.45)
        }
        model.setSize(width: defaults.object(forKey: "barWidth") as? Double ?? PanelModel.defaultWidth,
                      history: defaults.object(forKey: "barHistory") as? Double ?? model.defaultHistory)
        model.expanded = !defaults.bool(forKey: "compact")
        model.sizeChanged = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(Double(self.model.width), forKey: "barWidth")
            UserDefaults.standard.set(Double(self.model.historyHeight), forKey: "barHistory")
            UserDefaults.standard.set(!self.model.expanded, forKey: "compact")
        }
        applySettings()
        desktop.pace = defaults.object(forKey: "pace") as? Double ?? 1.0
        model.clearMarks = { [weak self] in self?.desktop.clearAnnotations() }
        model.close = { [weak self] in self?.panel.orderOut(nil) }
        model.submit = { [weak self] in self?.submit() }
        model.stop = { [weak self] in self?.stop() }
        model.toggleMic = { [weak self] in self?.toggleVoice() }
        voice.onPartial = { [weak self] in self?.model.hearing = $0 }
        voice.onUtterance = { [weak self] in self?.heard($0, began: $1) }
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
                                      sessionID: UserDefaults.standard.string(forKey: "cliSession"),
                                      contextTokens: UserDefaults.standard.integer(forKey: "cliContext"),
                                      usageFile: folder.appendingPathComponent("usage.jsonl"))
        agent.claudeCode?.onContext = { UserDefaults.standard.set($0, forKey: "cliContext") }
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
            guard var lines = self?.model.lines else { return nil }
            // The request being made now follows the recap, so it isn't part of it.
            if lines.last?.kind == .user { lines.removeLast() }
            return History.carryOver(handoff: nil, lines: lines)
        }
        agent.onCarriedOver = { [weak self] in self?.history.retireHandoff() }
        if let note {
            let shown = "Handoff note:\n\(note)"
            if !model.lines.contains(where: { $0.text == shown }) { add(.claude, shown) }
            model.resumed = true
        }
    }

    /// Off until you turn it on: an API key is the supported way to sign in.
    private var usesClaudeCode: Bool {
        guard agent.claudeCode != nil else { return false }
        return UserDefaults.standard.bool(forKey: "claudeCode")
    }

    @objc private func toggleClaudeCode(_ item: NSMenuItem) {
        let on = !usesClaudeCode
        UserDefaults.standard.set(on, forKey: "claudeCode")
        item.state = usesClaudeCode ? .on : .off
        applySettings()
    }

    private func buildPanel() {
        panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: model.shownWidth, height: 90),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        model.resized = { [weak self] size in
            DispatchQueue.main.async { self?.resizePanel(to: size) }
        }
        let host = NSHostingView(rootView: PanelView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        placement = Placement(panel, width: model.shownWidth)
    }

    private func resizePanel(to size: CGSize) {
        guard size.width > 0, size.height > 0,
              abs(panel.frame.height - size.height) > 0.5 || abs(panel.frame.width - size.width) > 0.5
        else { return }
        placement.resize(to: size, byCorner: model.resizing)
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
                if !elsewhere && event.type == .leftMouseDown { self.barTouched = event.timestamp }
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
        voiceAllowItem = add("Allow by Voice", #selector(toggleVoiceAllow))
        model.setVoiceAllows = { [weak self] in self?.setVoiceAllows($0) }
        setVoiceAllows(voiceAllows)
        add("Ignore Side Talk", #selector(toggleSideTalk(_:))).state = ignoresSideTalk ? .on : .off
        add("Send Screen With Each Task", #selector(toggleFirstLook(_:))).state =
            UserDefaults.standard.bool(forKey: "firstLook") ? .on : .off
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

        // The first menu is the app's own; the Edit one gives text fields copy and paste.
        let main = NSMenu()
        let own = NSMenu()
        own.addItem(withTitle: "Quit Claudedive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Claudedive", action: nil, keyEquivalent: "").submenu = own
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

    /// Clicking the Dock icon opens the bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showPanel()
        return false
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
        tidy()
    }

    /// Screenshots are kept only for the conversation that can still be resumed. Not while a task
    /// runs: the CLI is writing then.
    private func tidy() {
        guard !model.running else { return }
        let resumable = [agent.claudeCode?.sessionID, UserDefaults.standard.string(forKey: "cliSession")]
        SessionCleanup.run(SessionCleanup.folder(for: folder.appendingPathComponent("session")),
                           keeping: Set(resumable.compactMap { $0 }))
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

    @objc private func toggleVoiceAllow() { setVoiceAllows(!voiceAllows) }

    /// The menu item and the switch on the approval card are the same setting.
    private func setVoiceAllows(_ on: Bool) {
        voiceAllows = on
        voiceAllowItem.state = on ? .on : .off
        model.voiceAllows = on
        if model.approval != nil { model.voiceHint = voiceHint }
    }

    /// What speaking can do about the approval that is showing.
    private var voiceHint: String? {
        !voice.listening ? nil
            : voiceAllows ? "Say “yes”, “approved” or “allow”. Say anything else and it won’t be done."
            : "Approving by voice is switched off. Say anything else and it won’t be done."
    }

    @objc private func toggleFirstLook(_ item: NSMenuItem) {
        item.state = item.state == .on ? .off : .on
        UserDefaults.standard.set(item.state == .on, forKey: "firstLook")
        applySettings()
    }

    @objc private func toggleSideTalk(_ item: NSMenuItem) {
        ignoresSideTalk.toggle()
        item.state = ignoresSideTalk ? .on : .off
        if !ignoresSideTalk { sideTalk.stop() }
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
        config.firstLook = UserDefaults.standard.bool(forKey: "firstLook")
        desktop.maxImage = config.useClaudeCode ? CGSize(width: 1366, height: 900) : CGSize(width: 1920, height: 1080)
        agent.config = config
    }

    // MARK: Running

    private func submit() {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.draft = ""
        // While a prompt is up: "yes" or "allow" approves, "no" turns it down, "stop" ends the task, and anything
        // else is a new instruction that closes the prompt with nothing approved (see send).
        if model.approval != nil && (Utterance.isYes(text) || Utterance.isNo(text)) {
            add(.user, text)
            if Utterance.isStop(text) { stop() } else { answer(Utterance.isYes(text)) }
            return
        }
        send(text)
    }

    private func send(_ text: String) {
        add(.user, text)
        voice.hush()
        dropKeyboard()
        if model.running {
            agent.steer(text)  // first, so the refusal below is read as "something else was said"
            answer(false)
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
            answer(false)  // a card still up belongs to a run that has ended
            desktop.finishTask()
            model.running = false
            run = nil
            tidy()
            if !panel.isVisible { showPanel() }  // replies are never spoken, so show this one
        }
    }

    private func stop() {
        hearingEra += 1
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
        statusItem.button?.image = StatusIcon.image(listening: on)
    }

    /// Speech can stop a task or turn down an approval. It can allow one only if you turned that on.
    private func heard(_ text: String, began: TimeInterval) {
        // With a prompt up, even "ok" is an answer, and not an approval. Only bare noises are ignored.
        if Utterance.isNoise(text) || (model.approval == nil && Utterance.isFiller(text)) { return }
        if Utterance.isMute(text) {
            add(.user, text)
            answer(false)  // not an approval, so a waiting action is dropped
            if voice.listening { toggleVoice() }
        } else if (model.running || judging > 0) && Utterance.isStop(text) {
            add(.user, text)
            stop()
        } else if model.approval != nil && Utterance.isNo(text) {
            add(.user, text)
            answer(false)
        } else if model.approval != nil && Utterance.isYes(text) {
            add(.user, text)
            // Something said before this may yet turn out to be "not that one".
            if let reason = judging > 0 ? "Still reading what you said just before. Say it again."
                : VoiceApproval.refusal(enabled: voiceAllows, began: began, shown: promptShown,
                                        lastSound: voice.lastSound) {
                model.voiceHint = reason
                add(.problem, reason)
            } else {
                add(.action, "Allowed by voice")
                answer(true)
            }
        } else {
            consider(text)
        }
    }

    /// A new instruction, unless it was said to someone else. An ignored line approves nothing and
    /// leaves any prompt up.
    private func consider(_ text: String) {
        guard ignoresSideTalk else { return send(text) }
        let state = model.approval != nil ? "waiting for approval" : model.running ? "working on a task" : "idle"
        let context = model.reply.isEmpty ? state : "\(state). The assistant last said: \(model.reply.suffix(400))"
        let era = hearingEra
        judging += 1
        Task {
            let mine = await sideTalk.isForClaudedive(text, context: context, useClaudeCode: usesClaudeCode)
            judging -= 1
            guard era == hearingEra else { return }
            if mine { send(text) } else { add(.action, "Not for me: \(text)") }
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
        model.approval = reason
        promptShown = ProcessInfo.processInfo.systemUptime
        voice.watchSound = true
        model.voiceHint = voiceHint
        let approved = await withCheckedContinuation { pendingApproval = $0 }
        dropKeyboard()
        try? await Task.sleep(nanoseconds: 150_000_000)
        desktop.forgetTakeover()
        return approved
    }

    func hold() async {
        // Words still being judged may be a correction, so nothing acts until they are.
        while (voice.listening && !model.hearing.isEmpty || judging > 0) && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private func answer(_ approved: Bool) {
        guard let continuation = pendingApproval else { return }
        pendingApproval = nil
        model.approval = nil
        model.voiceHint = nil
        voice.watchSound = false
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

    var hasKeyboard: Bool { panel.isKeyWindow }

    /// A message being written, or a click in the bar moments ago that may be the start of one.
    var holdsDraft: Bool {
        guard panel.isKeyWindow else { return false }
        return !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || ProcessInfo.processInfo.systemUptime - barTouched < 5
    }

    func waitingForMessage(_ on: Bool) {
        model.waitingForMessage = on
    }

    func releaseKeyboard() async throws {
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
app.setActivationPolicy(.regular)
let controller = MainActor.assumeIsolated { AppController() }
app.delegate = controller
app.run()
