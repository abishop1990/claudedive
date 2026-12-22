import ClaudediveCore
import CoreGraphics
import Foundation
import ImageIO

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if !ok {
        failures += 1
        print("FAIL \(name)")
    }
}

// MARK: Parsing and geometry

check((try? KeyCombo.parse("cmd+shift+s")) == KeyCombo(modifiers: [.command, .shift], code: 1, name: "s"), "combo")
check((try? KeyCombo.parse("Return"))?.name == "return", "return")
check((try? KeyCombo.parse("super++"))?.code == 24, "plus key")
check((try? KeyCombo.parse("hyper+x")) == nil, "unknown modifier rejected")
check((try? Action.parse(name: "left_click", input: ["coordinate": [10, 20]]))
    == .click(.left, count: 1, at: CGPoint(x: 10, y: 20), []), "left_click")
check((try? Action.parse(name: "zoom", input: ["region": [5, 5, 1, 1]])) == nil, "inverted zoom rejected")
check((try? Action.parse(name: "left_click", input: ["coordinate": [1]])) == nil, "short coordinate rejected")

let wide = CGRect(x: -3840, y: 100, width: 3840, height: 1600)
let size = ScreenMap.fit(wide.size)
check(size == CGSize(width: 1920, height: 800), "fit")
let map = ScreenMap(display: wide, image: size)
check(map.toScreen(CGPoint(x: 960, y: 400)) == CGPoint(x: -1920, y: 900), "to screen")
check(map.toImage(CGPoint(x: -1920, y: 900)) == CGPoint(x: 960, y: 400), "to image")
check(map.toScreen(CGPoint(x: 99999, y: -5)) == CGPoint(x: -1, y: 100), "clamped to display")

// MARK: Safety

func context(_ app: String = "com.example.app", label: String = "", focused: String = "",
             secure: Bool = false, title: String = "") -> ActionContext {
    var c = ActionContext()
    c.appID = app
    c.targetLabel = label
    c.focusedLabel = focused
    c.focusedIsSecure = secure
    c.windowTitle = title
    return c
}
func verdict(_ name: String, _ input: JSON, _ c: ActionContext) -> String {
    switch Safety.evaluate(try! Action.parse(name: name, input: input), c) {
    case .allow: return "allow"
    case .ask: return "ask"
    case .block: return "block"
    }
}
let click: JSON = ["coordinate": [1, 1]]
check(verdict("left_click", click, context(label: "Send")) == "ask", "Send button")
check(verdict("left_click", click, context(label: "Empty Trash")) == "ask", "Empty Trash")
check(verdict("left_click", click, context(label: "Sender details")) == "allow", "word boundary")
check(verdict("type", ["text": "hunter2"], context(secure: true)) == "block", "password field")
check(verdict("key", ["text": "cmd+Return"], context()) == "ask", "submit shortcut")
check(verdict("key", ["text": "Return"], context()) == "allow", "plain return")
check(verdict("key", ["text": "Return"], context("com.apple.Terminal")) == "ask", "terminal return")
check(verdict("type", ["text": "rm -rf x\n"], context("com.apple.Terminal")) == "ask", "terminal newline")
check(verdict("key", ["text": "Return"], context(title: "general - Slack")) == "ask", "web chat return")
check(verdict("key", ["text": "space"], context(focused: "Delete")) == "ask", "focused delete button")
check(verdict("key", ["text": "cmd+BackSpace"], context("com.apple.finder")) == "ask", "finder delete")
check(verdict("key", ["text": "cmd+BackSpace"], context()) == "allow", "delete line in editor")
var own = context()
own.hitsOwnUI = true
check(verdict("left_click", click, own) == "block", "own UI")

// Messages to Claude go without asking; people, shells and permissions still ask.
func claude(focused: String = "Prompt", role: String = "AXTextArea", label: String = "",
            prompt: Bool = false, host: String = "claude.ai") -> ActionContext {
    var c = context(Safety.claudeApp, label: label, focused: focused, title: "Fix the Slack integration")
    c.focusedRole = role
    c.webHost = host
    c.permissionPrompt = prompt
    return c
}
check(verdict("key", ["text": "Return"], claude()) == "allow", "send to Claude")
check(verdict("key", ["text": "cmd+Return"], claude()) == "allow", "queue to Claude")
check(verdict("type", ["text": "carry on\n"], claude()) == "allow", "type and send to Claude")
check(verdict("left_click", click, claude(label: "Send")) == "allow", "Claude send button")
check(verdict("left_click", click, claude(label: "Send", host: "mail.google.com")) == "ask", "browser pane email")
check(verdict("key", ["text": "Return"], claude(host: "mail.google.com")) == "ask", "return in browser pane")
check(verdict("key", ["text": "Return"], claude(focused: "Terminal input")) == "ask", "Claude app terminal")
check(verdict("key", ["text": "Return"], claude(focused: "", role: "", host: "")) == "ask", "unreadable app")
check(verdict("key", ["text": "Return"], claude(prompt: true)) == "ask", "return on a permission prompt")
check(verdict("type", ["text": "1"], claude(prompt: true)) == "ask", "number on a permission prompt")
check(verdict("left_click", click, claude(label: "Allow once")) == "ask", "allow button")
check(verdict("left_click", click, claude(label: "Delete")) == "ask", "delete in Claude")
check(verdict("left_click", click, claude(label: "Yes, allow all edits during this session")) == "ask",
      "long permission choice")
check(verdict("left_click", click, claude(label: "Yes, and don't ask again today")) == "ask", "don't ask again")
check(verdict("left_click", click, claude(label: "Delete 3 conversations for ever")) == "ask", "long delete")
check(verdict("left_click", click, claude(label: "Fix the merge conflicts in main")) == "allow", "session title")
check(verdict("left_click", click, context(label: "Comment")) == "ask", "web comment")
check(verdict("key", ["text": "cmd+shift+d"], context("com.apple.mail")) == "ask", "Mail send")
var settings = context("com.apple.systempreferences", title: "Privacy & Security")
settings.targetRole = "AXCheckBox"
check(verdict("left_click", click, settings) == "ask", "privacy switch")
settings.windowTitle = "Appearance"
check(verdict("left_click", click, settings) == "allow", "appearance switch")

// MARK: Voice

var spoken = Utterance()
spoken.hear("open", at: 0)
spoken.hear("open my notes", at: 1)
check(spoken.take(at: 3.4) == nil, "a short pause is still talking")
check(spoken.take(at: 3.6) == "open my notes", "a long pause ends the request")
check(spoken.take(at: 9) == nil, "delivered once")
spoken.hear("send the report to", at: 20)
spoken.commit()
spoken.hear("Sam on Friday", at: 22)
check(spoken.take(at: 23) == nil && spoken.take(at: 24.6) == "send the report to Sam on Friday", "segments join")
spoken.hear("open the budget sheet and", at: 30)
spoken.hear("then", at: 31.5)
check(spoken.text == "open the budget sheet and then", "a restarted transcript keeps the start")
_ = spoken.take(at: 40)
spoken.hear("stop", at: 50)
check(spoken.take(at: 50.8) == "stop", "stop does not wait")
check(Utterance.isFiller("Um.") && !Utterance.isFiller("no") && !Utterance.isFiller("okay send it"), "filler")
check(Utterance.isStop("Stop.") && Utterance.isStop("Stop, stop!"), "stop")
check(!Utterance.isStop("Stop the music"), "a task that starts with stop")
check(Utterance.isNo("No.") && Utterance.isNo("Don’t allow") && !Utterance.isNo("no problem, go on"), "no")

// MARK: Stream assembly

var assembler = StreamAssembler()
var notes: [String] = []
let events: [JSON] = [
    ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "Opening Notes"]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig"]],
    ["type": "content_block_stop", "index": 0],
    ["type": "content_block_start", "index": 1,
     "content_block": ["type": "tool_use", "id": "t1", "name": "type", "toolset_name": "computer", "input": JSON()]],
    ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"te"]],
    ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "xt\":\"hi\"}"]],
    ["type": "content_block_stop", "index": 1],
    ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
    ["type": "message_stop"],
]
for event in events {
    if let note = try assembler.feed(event) { notes.append(note) }
}
let assembled = try assembler.reply()
check(notes == ["Opening Notes"], "progress note")
check(assembled.stopReason == "tool_use", "stop reason")
check(assembled.content[0]["signature"] as? String == "sig", "signature kept")
check((assembled.content[1]["input"] as? JSON)?["text"] as? String == "hi", "tool input")
check((try? StreamAssembler().reply()) == nil, "early end rejected")

// MARK: Agent loop

final class FakeTransport: Transport {
    var replies: [Reply]
    var bodies: [JSON] = []
    init(_ replies: [Reply]) { self.replies = replies }
    func send(_ body: JSON, onNote: @escaping (String) -> Void) async throws -> Reply {
        bodies.append(body)
        return replies.removeFirst()
    }
}

@MainActor
final class FakeDesktop: Desktop, AgentDelegate {
    var performed: [Action] = []
    var asked: [String] = []
    var events: [AgentEvent] = []
    var label = ""
    var allow = false
    func context(for action: Action) async -> ActionContext { context_(label) }
    private func context_(_ label: String) -> ActionContext {
        var c = ActionContext()
        c.targetLabel = label
        return c
    }
    func perform(_ action: Action) async throws -> ActionOutput {
        if action != .screenshot && !interrupts.isEmpty { throw interrupts.removeFirst() }
        performed.append(action)
        return action == .screenshot ? .image(current) : .done
    }
    var image = Data(repeating: 1, count: 300)
    /// When set, three displays exist and only the second shows `image`.
    var blank: Data?
    var current: Data { blank.map { shown.last == 2 ? image : $0 } ?? image }
    var userActed: [Bool] = []
    var interrupts: [Interrupted] = []
    var shown: [Int] = []
    func waitForUser() async throws -> Bool { userActed.isEmpty ? false : userActed.removeFirst() }
    func showDisplay(_ number: Int) async throws -> ActionOutput {
        shown.append(number)
        return .parts([.text("Display \(number) of 3."), .image(current)])
    }
    func overview() async throws -> ActionOutput {
        guard let blank else { return .image(image) }
        return .parts([.text("Display 1"), .image(blank), .text("Display 2"), .image(image),
                       .text("Display 3"), .image(blank)])
    }
    var marks: [Mark] = []
    func annotate(_ new: [Mark]) async throws { marks += new }
    func clearAnnotations() { marks = [] }
    var onHold: (() -> Void)?
    var onApprove: (() -> Void)?
    func hold() async {
        onHold?()
        onHold = nil
    }
    func agent(_ event: AgentEvent) { events.append(event) }
    func approve(_ reason: String) async -> Bool {
        asked.append(reason)
        onApprove?()
        return allow
    }
}

/// A grey screen with one red square, as JPEG.
func redSquare(width: Int, height: Int, centre: CGPoint) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: centre.x - 12, y: CGFloat(height) - centre.y - 12, width: 24, height: 24))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

func call(_ id: String, _ name: String, _ input: JSON = [:]) -> JSON {
    ["type": "tool_use", "id": id, "name": name, "toolset_name": "computer", "input": input]
}
let done = Reply(content: [["type": "text", "text": "Done."]], stopReason: "end_turn")
func results(_ body: JSON) -> [JSON] {
    let messages = body["messages"] as! [JSON]
    return messages.last!["content"] as! [JSON]
}

// A declined approval stops the rest of the batch, and every call is still answered.
var desktop = FakeDesktop()
desktop.label = "Send"
var transport = FakeTransport([
    Reply(content: [call("a", "screenshot"), call("b", "left_click", click), call("c", "screenshot")],
          stopReason: "tool_use"),
    done,
])
var agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("send it")
var sent = results(transport.bodies[1])
check(desktop.asked.count == 1, "asked once")
check(desktop.performed == [.screenshot], "declined click and later calls not run")
check(sent.map { $0["tool_use_id"] as! String } == ["a", "b", "c"], "every call answered in order")
check(sent.allSatisfy { $0["toolset_name"] as? String == "computer" }, "toolset echoed")
check(sent[1]["is_error"] as? Bool == true && sent[2]["is_error"] as? Bool == true, "errors flagged")
check(desktop.events.last == .finished, "finished")

// Approval lets the action through.
desktop = FakeDesktop()
desktop.label = "Delete"
desktop.allow = true
transport = FakeTransport([Reply(content: [call("a", "left_click", click)], stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("delete it")
check(desktop.performed.count == 1, "approved click runs")

// A refusal is neither executed nor kept.
desktop = FakeDesktop()
transport = FakeTransport([Reply(content: [call("a", "screenshot")], stopReason: "refusal")])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("x")
check(desktop.performed.isEmpty && agent.messages.isEmpty, "refusal")

// Over the screenshot budget, the conversation restarts with no old images.
desktop = FakeDesktop()
transport = FakeTransport([Reply(content: [call("a", "screenshot")], stopReason: "tool_use"), done])
var small = AgentConfig()
small.imageByteBudget = 100
agent = Agent(config: small, transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("long task")
let restarted = transport.bodies[1]["messages"] as! [JSON]
check(restarted.count == 1 && results(transport.bodies[1]).count == 1, "restart")

// Talking mid-task cancels the rest of the batch and delivers what was said.
desktop = FakeDesktop()
transport = FakeTransport([Reply(content: [call("a", "screenshot"), call("b", "left_click", click)],
                                 stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
let interrupted = agent
desktop.onHold = { MainActor.assumeIsolated { interrupted.steer("use the other window") } }
await agent.run("x")
sent = results(transport.bodies[1])
check(desktop.performed == [.screenshot], "speech holds the click")
check(sent[1]["is_error"] == nil, "a held action is not an error")
check(sent.last?["text"] as? String == "The user adds: use the other window", "redirect delivered")

// Words spoken while an approval is open hold the action.
desktop = FakeDesktop()
desktop.label = "Delete"
desktop.allow = true
transport = FakeTransport([Reply(content: [call("a", "left_click", click)], stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
let approving = agent
desktop.onApprove = { MainActor.assumeIsolated { approving.steer("the other file") } }
await agent.run("x")
check(desktop.performed.isEmpty, "speech during approval holds")

// Drawing to teach.
desktop = FakeDesktop()
transport = FakeTransport([Reply(content: [["type": "tool_use", "id": "m", "name": "annotate", "input":
    ["marks": [["kind": "arrow", "points": [1, 2, 3, 4], "label": "here"]]]]], stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("where is it")
check(desktop.marks == [Mark(kind: .arrow, points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)], label: "here")], "annotate")
check((try? Mark.parse(["marks": [["kind": "box", "points": [1, 2]]]])) == nil, "short box rejected")

// Taking over with the mouse.
var takeover = Takeover()
takeover.mouseMoved(5, at: 1)
takeover.mouseMoved(5, at: 5)
check(!takeover.isActive(5), "bumps ignored")
takeover.mouseMoved(30, at: 6)
takeover.mouseMoved(30, at: 6.1)
check(takeover.isActive(7) && !takeover.acted, "moving pauses")
check(!takeover.isActive(7.7), "and it lets go by itself")
takeover.used(at: 20)
check(takeover.isActive(21) && takeover.acted && !takeover.isActive(30) && takeover.acted, "a click is remembered")
takeover.looked()
check(!takeover.acted, "until Claude looks")

// Movement only: the same action runs after the pause.
desktop = FakeDesktop()
desktop.interrupts = [Interrupted()]
transport = FakeTransport([Reply(content: [call("a", "left_click", click)], stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("x")
check(desktop.performed.count == 1 && results(transport.bodies[1])[0]["is_error"] == nil, "resumes the action")

// A click or key by the user: Claude gets a fresh picture instead, and the batch waits.
desktop = FakeDesktop()
desktop.userActed = [true, false]
transport = FakeTransport([Reply(content: [call("a", "left_click", click), call("b", "type", ["text": "x"])],
                                 stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("x")
sent = results(transport.bodies[1])
check(desktop.performed == [.screenshot], "re-plans instead of acting")
check(sent[0]["is_error"] == nil && (sent[0]["content"] as! [JSON]).count == 2, "note and screenshot")
check(sent[1]["is_error"] as? Bool == true, "the rest of the batch waits")

// Half-typed text is never typed again.
desktop = FakeDesktop()
desktop.interrupts = [Interrupted(partial: "Only 3 characters were typed.")]
transport = FakeTransport([Reply(content: [call("a", "type", ["text": "hello"])], stopReason: "tool_use"), done])
agent = Agent(transport: transport, desktop: desktop)
agent.delegate = desktop
await agent.run("x")
check(desktop.performed == [.screenshot], "no retype")

// Standing preferences travel in the system prompt.
var preferred = AgentConfig()
preferred.instructions = "Save to Reports"
agent = Agent(config: preferred, transport: FakeTransport([]), desktop: FakeDesktop())
let system = agent.requestBody()["system"] as! [JSON]
check(system.count == 2 && system[1]["cache_control"] != nil && system[0]["cache_control"] == nil, "instructions")

// Tool calls from outside go through the same rules.
desktop = FakeDesktop()
agent = Agent(transport: FakeTransport([]), desktop: desktop)
agent.delegate = desktop
let server = ToolServer(agent: agent)
let listed = await server.handle(["id": 1, "method": "tools/list"])
let names = ((listed!["result"] as! JSON)["tools"] as! [JSON]).map { $0["name"] as! String }
check(names.contains("left_click") && names.contains("annotate") && names.contains("use_display") && names.count == 20, "MCP tools")
check(await server.handle(["method": "notifications/initialized"]) == nil, "no reply to notifications")
var outcome = await agent.execute("left_click", click)
check(outcome.isError && desktop.performed.isEmpty, "no actions without a task")

// The whole CLI route with a stand-in for the `claude` binary.
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("cd-\(getpid())")
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
let fake = scratch.appendingPathComponent("claude")
try """
    #!/bin/sh
    read line
    echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"}]}}'
    echo '{"type":"result","subtype":"success","is_error":false}'
    read line
    """.write(to: fake, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
desktop = FakeDesktop()
var viaCode = AgentConfig()
viaCode.useClaudeCode = true
agent = Agent(config: viaCode, transport: FakeTransport([]), desktop: desktop)
agent.delegate = desktop
agent.claudeCode = ClaudeCode(executable: fake.path, socket: "/nowhere", directory: scratch)
await agent.run("hi")
try await Task.sleep(nanoseconds: 100_000_000)
check(desktop.events.contains(.note("Hello")) && desktop.events.contains(.finished), "CLI turn")
agent.reset()

// Resuming across a restart, with a stand-in that records how it was started.
let recorder = scratch.appendingPathComponent("claude-resume")
let log = scratch.appendingPathComponent("args.log")
try """
    #!/bin/sh
    echo "$@" | tr '\\n' ' ' >> '\(log.path)'
    echo >> '\(log.path)'
    read line
    echo "$line" >> '\(log.path)'
    case "$*" in *"--resume gone"*)
        echo '{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found with session ID: gone"]}'
        exit 1;;
    esac
    echo '{"type":"system","subtype":"init","session_id":"abc"}'
    echo '{"type":"result","subtype":"success","is_error":false}'
    read line
    """.write(to: recorder, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: recorder.path)
@MainActor func restarted(_ id: String?) -> (Agent, ClaudeCode, FakeDesktop) {
    let desk = FakeDesktop()
    let code = ClaudeCode(executable: recorder.path, socket: "/nowhere", directory: scratch, sessionID: id)
    let fresh = Agent(config: viaCode, transport: FakeTransport([]), desktop: desk)
    fresh.delegate = desk
    fresh.claudeCode = code
    return (fresh, code, desk)
}
func launches() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
var (first, code, desk) = restarted(nil)
await first.run("hello")
check(launches().contains("--session-id") && !launches().contains("--resume"), "first run is new")
check(code.sessionID == "abc" && !launches().contains("--no-session-persistence"), "session kept")
code.end()
(first, code, desk) = restarted("abc")
var changed = viaCode
changed.model = "claude-sonnet-5-6"
first.config = changed
check(code.sessionID == "abc", "changing settings keeps the conversation")
await first.run("again")
check(launches().contains("--resume abc"), "resumes after a restart")
first.reset()
check(code.sessionID == nil, "start fresh forgets it")
try FileManager.default.removeItem(at: log)
(first, code, desk) = restarted("gone")
first.recap = { "RECAP-OF-EARLIER" }
var delivered = 0
first.onCarriedOver = { delivered += 1 }
await first.run("carry on")
check(launches().contains("--resume gone") && launches().contains("--session-id"), "falls back to new")
check(launches().contains("RECAP-OF-EARLIER") && delivered == 1 && desk.events.contains(.finished), "with a recap")
code.end()

let store = History(folder: scratch.appendingPathComponent("store"))
let talk = [Line(kind: .user, text: "open notes"), Line(kind: .action, text: "Clicking"),
            Line(kind: .claude, text: "Done.")]
store.save(talk)
check(store.load().map(\.text) == ["open notes", "Clicking", "Done."], "history survives")
check(History.recap(talk) == "User: open notes\nYou: Done.", "recap")
check(History.recap(talk, limit: 12) == "You: Done.", "recap keeps the latest")
try "note".write(to: scratch.appendingPathComponent("store/handoff.md"), atomically: true, encoding: .utf8)
check(store.handoff == "note" && History.carryOver(handoff: store.handoff, lines: [])?.contains("note") == true, "handoff")
store.retireHandoff()
check(store.handoff == nil, "handoff delivered once")
check(History.carryOver(handoff: nil, lines: []) == nil, "nothing to carry")

// Optional, uses your Claude plan: the real CLI, through the real socket, clicking a fake screen.
if CommandLine.arguments.contains("--live") {
    let screen = FakeDesktop()
    screen.image = redSquare(width: 1366, height: 883, centre: CGPoint(x: 1017, y: 231))
    let live = Agent(config: viaCode, transport: FakeTransport([]), desktop: screen)
    live.delegate = screen
    let socket = ToolSocket(path: scratch.appendingPathComponent("s").path, server: ToolServer(agent: live))
    try socket.start()
    live.claudeCode = ClaudeCode(executable: ClaudeCode.installed!, socket: socket.path, directory: scratch)
    await live.run("Take a screenshot, then left-click the centre of the red square, then stop.")
    print("live events:", screen.events.filter { if case .action = $0 { return false }; return true })
    print("live actions:", screen.performed)
    let clicked = screen.performed.contains {
        if case .click(_, _, let at?, _) = $0 { return abs(at.x - 1017) <= 6 && abs(at.y - 231) <= 6 }
        return false
    }
    check(clicked, "live click on target")

    // The real CLI remembers across a restart, a stop part-way, and a model change.
    let place = scratch.appendingPathComponent("resume")
    let path = scratch.appendingPathComponent("r").path
    var kept: String?
    @MainActor func copy(_ config: AgentConfig) throws -> (Agent, ClaudeCode, FakeDesktop) {
        let desk = FakeDesktop()
        let agent = Agent(config: config, transport: FakeTransport([]), desktop: desk)
        agent.delegate = desk
        let socket = ToolSocket(path: path, server: ToolServer(agent: agent))
        try socket.start()
        let code = ClaudeCode(executable: ClaudeCode.installed!, socket: socket.path, directory: place,
                              sessionID: kept)
        code.onSession = { kept = $0 }
        agent.claudeCode = code
        return (agent, code, desk)
    }
    func said(_ desk: FakeDesktop) -> String {
        desk.events.compactMap { if case .note(let text) = $0 { return text }; return nil }.joined(separator: " ")
    }
    let (old, oldCode, oldDesk) = try copy(viaCode)
    await old.run("Remember this word for later: heron. Reply with just ok, using no tools.")
    let stopped = Task { await old.run("Take a screenshot, then wait 30 seconds, then take another.") }
    try await Task.sleep(nanoseconds: 9_000_000_000)
    stopped.cancel()
    await stopped.value
    oldCode.end()
    var other = viaCode
    other.model = "claude-sonnet-5-6"
    let (new, newCode, newDesk) = try copy(other)
    await new.run("What word did I ask you to remember? Reply with just the word, using no tools.")
    print("resumed reply:", said(newDesk), "| same session:", newCode.sessionID == kept, "| problems:",
          (oldDesk.events + newDesk.events).filter { if case .problem = $0 { return true }; return false })
    check(said(newDesk).lowercased().contains("heron"), "live resume")
    newCode.end()

    let wall = FakeDesktop()
    wall.image = redSquare(width: 1366, height: 569, centre: CGPoint(x: 301, y: 447))
    wall.blank = redSquare(width: 1366, height: 883, centre: CGPoint(x: -100, y: -100))
    let three = Agent(config: viaCode, transport: FakeTransport([]), desktop: wall)
    three.delegate = wall
    let second = ToolSocket(path: scratch.appendingPathComponent("t").path, server: ToolServer(agent: three))
    try second.start()
    three.claudeCode = ClaudeCode(executable: ClaudeCode.installed!, socket: second.path, directory: scratch)
    await three.run("A red square is on one of the displays. Find it, left-click its centre, then stop.")
    print("display calls:", wall.shown, "actions:", wall.performed)
    check(wall.shown.last == 2 && wall.performed.contains {
        if case .click(_, _, let at?, _) = $0 { return abs(at.x - 301) <= 6 && abs(at.y - 447) <= 6 }
        return false
    }, "live click on the second display")
}
try? FileManager.default.removeItem(at: scratch)

// The request serialises and carries the current API shape.
let body = transport.bodies[0]
check(JSONSerialization.isValidJSONObject(body), "body is JSON")
check((body["tools"] as! [JSON])[0]["type"] as? String == "computer_toolset_20260801", "toolset")
check(body["model"] as? String == "claude-opus-5-6", "default model")

print(failures == 0 ? "All checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
