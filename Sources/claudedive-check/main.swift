import ClaudediveCore
import CoreAudio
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

// A terminal inside an editor or a web page is known by its label. VS Code's reads like this.
func field(_ app: String = "com.microsoft.VSCode", role: String = "AXTextField", label: String = "",
           host: String = "") -> ActionContext {
    var c = context(app, focused: label)
    c.focusedRole = role
    c.webHost = host
    return c
}
let editorTerminal = field(label: "Terminal 1, zsh Use ⌥F1 for terminal accessibility help")
check(verdict("key", ["text": "Return"], editorTerminal) == "ask", "editor terminal return")
check(verdict("type", ["text": "rm -rf x\n"], editorTerminal) == "ask", "editor terminal newline")
check(verdict("key", ["text": "cmd+v"], editorTerminal) == "ask", "editor terminal paste")
check(verdict("type", ["text": "a\nb"], field(role: "AXTextArea", label: "main.swift, Editor content")) == "allow", "editor text")

for label in ["Move to Bin", "Move to the Bin", "Confirm", "Invite", "Subscribe", "Book now", "Revoke access"] {
    check(verdict("left_click", click, context(label: label)) == "ask", label)
}
check(verdict("left_click", click, context(label: "Address book")) == "allow", "address book")
check(verdict("left_click", click, claude(label: "Confirm and delete my account")) == "ask", "long confirm")

check(verdict("key", ["text": "Return"], field("org.whispersystems.signal-desktop", role: "AXTextArea")) == "ask", "Signal return")
check(verdict("key", ["text": "Return"], field(role: "AXTextArea", host: "www.linkedin.com")) == "ask", "LinkedIn return")
check(verdict("key", ["text": "Return"], field("com.example.app", role: "AXTextArea", label: "Write a message…")) == "ask",
      "message box in an unknown app")
check(verdict("key", ["text": "shift+Return"], field("com.example.app", role: "AXTextArea", label: "Write a message…")) == "allow",
      "new line in a message box")
check(verdict("type", ["text": "a\nb"], field("com.example.app", role: "AXTextArea", label: "Message Body")) == "allow", "email body")

let form = field("com.google.Chrome", label: "Email", host: "shop.example.com")
check(verdict("key", ["text": "Return"], form) == "ask", "web form return")
check(verdict("type", ["text": "a@b.c\n"], form) == "ask", "web form typed return")
check(verdict("type", ["text": "a@b.c"], form) == "allow", "web form typing")
check(verdict("key", ["text": "Return"], field("com.google.Chrome", role: "AXComboBox", label: "Search", host: "www.google.com")) == "allow",
      "web search")

check(verdict("key", ["text": "BackSpace"], field("com.apple.mail", role: "AXTable")) == "ask", "Mail delete key")
check(verdict("key", ["text": "Delete"], field("com.apple.mail", role: "AXOutline")) == "ask", "Mail forward delete")
check(verdict("key", ["text": "BackSpace"], field("com.apple.mail", role: "AXTextField")) == "allow", "rubbing out a subject")
check(verdict("key", ["text": "BackSpace"], field("com.apple.mail", role: "AXWebArea")) == "allow", "rubbing out a draft")

var blind = context("md.obsidian")
blind.unreadable = true
check(verdict("left_click", click, blind) == "ask", "click in an unreadable app")
check(verdict("type", ["text": "hello"], blind) == "ask", "typing into an unreadable app")
check(verdict("key", ["text": "Return"], blind) == "ask", "return in an unreadable app")
check(verdict("key", ["text": "down"], blind) == "allow", "arrows in an unreadable app")
check(verdict("right_click", click, blind) == "allow", "right click in an unreadable app")
check(verdict("scroll", ["scroll_direction": "down"], blind) == "allow", "scroll in an unreadable app")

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
    var app = ""
    var allow = false
    var approvalDelay: UInt64 = 0
    /// Waits take as long as they ask, as on a real Mac.
    var sleeps = false
    var onPrepare: (() -> Void)?
    func prepare(for action: Action) async throws {
        onPrepare?()
        onPrepare = nil
    }
    func context(for action: Action) async -> ActionContext { context_(label) }
    private func context_(_ label: String) -> ActionContext {
        var c = ActionContext()
        c.targetLabel = label
        c.appID = app
        return c
    }
    func perform(_ action: Action) async throws -> ActionOutput {
        if action != .screenshot && !interrupts.isEmpty { throw interrupts.removeFirst() }
        performed.append(action)
        if sleeps, case .wait(let seconds) = action {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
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
        if approvalDelay > 0 { try? await Task.sleep(nanoseconds: approvalDelay) }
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

// A refusal stops what was sent with it, on both routes.
@MainActor func wasClicked(_ desk: FakeDesktop) -> Bool {
    desk.performed.contains { if case .click = $0 { return true }; return false }
}
func toolUse(_ id: String, _ name: String, _ input: JSON, computer: Bool = true) -> JSON {
    var call: JSON = ["type": "tool_use", "id": id, "name": name, "input": input]
    if computer { call["toolset_name"] = "computer" }
    return call
}
func history(_ body: JSON) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: body["messages"] ?? []), as: UTF8.self)
}
let spot: JSON = ["coordinate": [5, 5]]
let ending = Reply(content: [], stopReason: "end_turn")
@MainActor func apiAgent(_ replies: [Reply], _ config: AgentConfig = AgentConfig()) -> (Agent, FakeDesktop, FakeTransport) {
    let desk = FakeDesktop()
    let transport = FakeTransport(replies)
    let agent = Agent(config: config, transport: transport, desktop: desk)
    agent.delegate = desk
    return (agent, desk, transport)
}

var (api, apiDesk, wire) = apiAgent([Reply(content: [
    toolUse("a", "request_approval", ["summary": "Delete the files"], computer: false),
    toolUse("b", "screenshot", [:]), toolUse("c", "left_click", spot)], stopReason: "tool_use"), ending])
await api.run("x")
check(!wasClicked(apiDesk) && apiDesk.asked == ["Delete the files"], "a refusal stops the batch")

// The same through the tool server, where the batch arrives as separate calls.
let held = scratch.appendingPathComponent("claude-wait")
@MainActor func cliRun(lasting seconds: Int = 4) async throws -> (Agent, FakeDesktop, Task<Void, Never>) {
    try "#!/bin/sh\nread line\nsleep \(seconds)\necho '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false}'\nread line\n"
        .write(to: held, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: held.path)
    let desk = FakeDesktop()
    let agent = Agent(config: viaCode, transport: FakeTransport([]), desktop: desk)
    agent.delegate = desk
    agent.claudeCode = ClaudeCode(executable: held.path, socket: "/nowhere", directory: scratch)
    let task = Task { await agent.run("x") }
    try await Task.sleep(nanoseconds: 300_000_000)
    return (agent, desk, task)
}
var (cli, cliDesk, cliTask) = try await cliRun()
var sent_: [Task<ToolOutcome, Never>] = []
for (name, input) in [("request_approval", ["summary": "Delete the files"] as JSON), ("screenshot", [:]),
                      ("left_click", spot)] {
    sent_.append(Task { [cli] in await cli.execute(name, input) })
    try await Task.sleep(nanoseconds: 2_000_000)
}
let first_ = await sent_[0].value, second_ = await sent_[1].value, third_ = await sent_[2].value
check(first_.isError && !second_.isError && third_.isError && !wasClicked(cliDesk), "a refusal stops the batch over MCP")
try await Task.sleep(nanoseconds: 500_000_000)
_ = await cli.execute("screenshot", [:])
_ = await cli.execute("left_click", spot)
check(wasClicked(cliDesk), "a considered next step still works")
cliTask.cancel()
await cliTask.value

// A call can't act once the run that asked for it has ended, even if the card is answered later.
(cli, cliDesk, cliTask) = try await cliRun(lasting: 1)
cliDesk.label = "Delete"
cliDesk.allow = true
cliDesk.approvalDelay = 2_000_000_000
let late = await cli.execute("left_click", spot)
await cliTask.value
let after = await cli.execute("left_click", spot)
check(late.isError && after.isError && !wasClicked(cliDesk), "nothing acts after a run ends")

// Anything said ends a wait, so the words don't sit until it runs out.
(cli, cliDesk, cliTask) = try await cliRun()
cliDesk.sleeps = true
let waiting = Task { [cli] in await cli.execute("wait", ["duration": 3]) }
try await Task.sleep(nanoseconds: 200_000_000)
var spokeAt = Date()
cli.steer("STATUS-PAGE")
let cut = await waiting.value
check(Date().timeIntervalSince(spokeAt) < 1 && !cut.isError && "\(cut.content)".contains("STATUS-PAGE"),
      "speech ends a wait")
spokeAt = Date()
cli.steer("ALREADY-SAID")
let skipped = await cli.execute("wait", ["duration": 3])
check(Date().timeIntervalSince(spokeAt) < 1 && "\(skipped.content)".contains("ALREADY-SAID"),
      "a wait doesn't start over unread words")
let stoppedWait = Task { [cli] in await cli.execute("wait", ["duration": 3]) }
try await Task.sleep(nanoseconds: 200_000_000)
spokeAt = Date()
cliTask.cancel()
let ended = await stoppedWait.value
check(Date().timeIntervalSince(spokeAt) < 1 && ended.isError, "Stop still ends a wait")
await cliTask.value

// What is being approved is shown.
(api, apiDesk, wire) = apiAgent([Reply(content: [toolUse("a", "type", ["text": "rm -rf notes\n"])],
                                       stopReason: "tool_use"), ending])
apiDesk.app = "com.apple.Terminal"
await api.run("x")
check(apiDesk.asked.first?.contains("rm -rf notes") == true, "the card shows the text")

// A correction typed while Claude waits for the bar holds the action.
(api, apiDesk, wire) = apiAgent([Reply(content: [toolUse("a", "key", ["text": "Return"])], stopReason: "tool_use"), ending])
apiDesk.onPrepare = { [unowned api] in api.steer("don't send it") }
await api.run("x")
check(apiDesk.performed.isEmpty && history(wire.bodies.last!).contains("don't send it"), "a late correction holds")

// API history: corrections survive a restart, unanswered requests don't come back, Start Fresh is clean.
var tiny = AgentConfig()
tiny.imageCountBudget = 0
(api, apiDesk, wire) = apiAgent([Reply(content: [toolUse("a", "screenshot", [:])], stopReason: "tool_use"), ending], tiny)
apiDesk.onHold = { [unowned api] in api.steer("JUST-DRAFT-IT") }
await api.run("write the mail")
check(history(wire.bodies.last!).contains("JUST-DRAFT-IT"), "a restart keeps corrections")
(api, apiDesk, wire) = apiAgent([done, Reply(content: [toolUse("a", "screenshot", [:])], stopReason: "tool_use"),
                                 done], tiny)
await api.run("RUN-THE-MIGRATION")
apiDesk.onHold = { [unowned api] in api.steer("then stop") }
await api.run("open notes")
check(history(wire.bodies.last!).contains("then stop") && !history(wire.bodies.last!).contains("- RUN-THE-MIGRATION"),
      "a restart doesn't ask for earlier work again")

final class Flaky: Transport {
    var bodies: [JSON] = []
    func send(_ body: JSON, onNote: @escaping (String) -> Void) async throws -> Reply {
        bodies.append(body)
        if bodies.count == 1 { throw URLError(.notConnectedToInternet) }
        return Reply(content: [], stopReason: "end_turn")
    }
}
let flaky = Flaky()
let offline = Agent(config: AgentConfig(), transport: flaky, desktop: apiDesk)
await offline.run("DELETE-THOSE-FILES")
await offline.run("what time is it")
check(!history(flaky.bodies.last!).contains("DELETE-THOSE-FILES"), "a failed request is not resent")

(api, apiDesk, wire) = apiAgent([Reply(content: [toolUse("a", "left_click", spot)], stopReason: "tool_use"), ending])
var clearing: Task<Void, Never>!
apiDesk.onHold = { [unowned api, unowned apiDesk] in
    _ = apiDesk
    clearing.cancel()
    api.reset()
}
clearing = Task { await api.run("click") }
await clearing.value
await api.run("next thing")
check(!history(wire.bodies.last!).contains("tool_result"), "start fresh mid-task leaves nothing behind")
check(!apiDesk.events.contains(.problem("Stopped.")), "and says nothing in the new conversation")

// Return onto a button, and our own shortcuts.
func verdict(_ name: String, _ input: JSON, _ change: (inout ActionContext) -> Void) -> Verdict {
    var context = ActionContext()
    context.appID = "com.apple.Notes"
    change(&context)
    return Safety.evaluate(try! Action.parse(name: name, input: input), context)
}
func asks(_ v: Verdict) -> Bool { if case .ask = v { return true }; return false }
check(asks(verdict("type", ["text": "\n"]) { $0.focusedLabel = "Delete"; $0.focusedRole = "AXButton" }), "typed Return on Delete")
check(asks(verdict("key", ["text": "Return"]) { $0.defaultButton = "Delete" }), "Return presses the default button")
check(asks(verdict("type", ["text": "name\n"]) { $0.defaultButton = "Send"; $0.focusedRole = "AXTextField" }), "typed into a dialog")
check(verdict("type", ["text": "a\nb"]) { $0.defaultButton = "Send"; $0.focusedRole = "AXTextArea" } == .allow, "a new line in a text area")
check(verdict("key", ["text": "Return"]) { $0.defaultButton = "OK" } == .allow, "a harmless default")
for combo in ["ctrl+alt+space", "ctrl+alt+period", "ctrl+alt+."] {
    if case .block = verdict("key", ["text": combo], { _ in }) {} else { check(false, "own shortcut \(combo)") }
}

// A heavy CLI conversation is replaced between tasks, keeping the text.
try? FileManager.default.removeItem(at: log)
(first, code, desk) = restarted("abc")
code.end()
let heavyDesk = FakeDesktop()
let heavyCode = ClaudeCode(executable: recorder.path, socket: "/nowhere", directory: scratch, sessionID: "abc",
                           contextTokens: 80_000)
let heavy = Agent(config: viaCode, transport: FakeTransport([]), desktop: heavyDesk)
heavy.delegate = heavyDesk
heavy.claudeCode = heavyCode
heavy.recap = { "RECAP-OF-EARLIER" }
heavy.carryOver = "THE-HANDOFF-NOTE"
await heavy.run("next")
check(!launches().contains("--resume") && launches().contains("RECAP-OF-EARLIER") && heavyCode.contextTokens == 0,
      "a heavy conversation starts lighter")
check(launches().contains("THE-HANDOFF-NOTE"), "and keeps a note still waiting")
heavyCode.end()

// Token counts are recorded without any content, and old ones are dropped.
let usageFile = scratch.appendingPathComponent("usage/usage.jsonl")
try FileManager.default.createDirectory(at: usageFile.deletingLastPathComponent(), withIntermediateDirectories: true)
try "{\"type\":\"result\",\"time\":\"2020-01-01T00:00:00Z\",\"output_tokens\":1}\n"
    .write(to: usageFile, atomically: true, encoding: .utf8)
let counted = scratch.appendingPathComponent("claude-usage")
try """
    #!/bin/sh
    read line
    echo '{"type":"assistant","session_id":"s1","message":{"id":"m1","model":"x","content":[{"type":"text","text":"SECRET-WORDS"}],"usage":{"input_tokens":7,"output_tokens":1}}}'
    echo '{"type":"result","subtype":"error","is_error":true,"session_id":"s1","result":"SECRET-WORDS","usage":{"output_tokens":42}}'
    read line
    """.write(to: counted, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: counted.path)
let meter = ClaudeCode(executable: counted.path, socket: "/nowhere", directory: scratch, usageFile: usageFile)
try? await meter.turn("SECRET-WORDS", config: viaCode, onNote: { _ in })
let recorded = (try? String(contentsOf: usageFile, encoding: .utf8)) ?? ""
check(recorded.contains("\"id\":\"m1\"") && recorded.contains("\"output_tokens\":42"), "usage recorded, errors too")
check(!recorded.contains("SECRET") && !recorded.contains("2020-01-01"), "no content, old lines dropped")
let unwritable = ClaudeCode(executable: counted.path, socket: "/nowhere", directory: scratch,
                            usageFile: URL(fileURLWithPath: "/dev/null/no"))
var reason = ""
do { try await unwritable.turn("x", config: viaCode, onNote: { _ in }) } catch { reason = "\(error)" }
check(reason.contains("SECRET-WORDS"), "a failed write doesn't change the turn")

// Spoken answers to a prompt.
for words in ["allow", "Allow.", "allow it", "yes, allow", "Yes.", "yes yes", "yes please", "um, yes", "Approved.",
              "approve it", "yeah, approved", "okay go ahead", "go ahead", "do it", "confirmed",
              "Yeah let's go ahead and approve that"] {
    check(Utterance.isYes(words), "yes: \(words)")
}
// Too easily said in passing, or more than an answer.
for words in ["ok", "okay", "yeah", "yep", "sure", "please", "sounds good", "don't allow", "don't do it",
              "not approved", "no go ahead", "allow me to explain", "do not allow", "allow no", "yes but not that one",
              "yes I saw it", "go ahead without me", "is it approved", "approve the other one", "do it tomorrow"] {
    check(!Utterance.isYes(words), "not yes: \(words)")
}
var hedged = Utterance()
hedged.hear("Yes", at: 100)
check(hedged.take(at: 101.5) == nil, "a yes may be the start of a sentence")
hedged.hear("Yes but not that one", at: 102)
check(hedged.take(at: 105) == "Yes but not that one" && !Utterance.isYes("Yes but not that one"), "and stays whole")
var answer_ = Utterance()
answer_.hear("Allow", at: 100)
check(answer_.began == 100 && answer_.take(at: 100.9) == nil && answer_.take(at: 101.1) == "Allow", "quick answer")
check(VoiceApproval.refusal(enabled: true, began: 12, shown: 10, lastSound: nil) == nil, "allowed by voice")
check(VoiceApproval.refusal(enabled: true, began: 20, shown: 10, lastSound: 11) == nil, "after the beep")
check(VoiceApproval.refusal(enabled: false, began: 12, shown: 10, lastSound: nil) != nil, "off by default")
check(VoiceApproval.refusal(enabled: true, began: 9, shown: 10, lastSound: nil) != nil, "said before the prompt")
check(VoiceApproval.refusal(enabled: true, began: 10.5, shown: 10, lastSound: nil) != nil, "too soon to be an answer")
check(VoiceApproval.refusal(enabled: true, began: 20, shown: 10, lastSound: 19) != nil, "something was playing")
check(VoiceApproval.refusal(enabled: true, began: 20, shown: 10, lastSound: 20.8) != nil, "playing while said")

// Only an output that says it is headphones can't be heard by the microphone.
func headphones(_ transport: UInt32, _ terminals: [UInt32]) -> Bool {
    AudioOutput.isHeadphones(transport: transport, terminals: terminals)
}
let (worn, aloud) = (kAudioStreamTerminalTypeHeadphones, kAudioStreamTerminalTypeSpeaker)
for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                  kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBuiltIn] {
    check(headphones(transport, [worn]), "headphones over \(transport)")
    check(!headphones(transport, [aloud]), "speakers over \(transport)")
}
check(headphones(kAudioDeviceTransportTypeUSB, [0x0302]), "the USB code for headphones")
check(!headphones(kAudioDeviceTransportTypeUSB, []), "no streams to judge by")
check(!headphones(kAudioDeviceTransportTypeUSB, [worn, aloud]), "headphones and a speaker")
check(!headphones(kAudioDeviceTransportTypeHDMI, [worn]) && !headphones(kAudioDeviceTransportTypeAirPlay, [worn]),
      "a screen or AirPlay")
check(!headphones(kAudioDeviceTransportTypeVirtual, [worn]) && !headphones(kAudioDeviceTransportTypeAggregate, [worn]),
      "a device that can pass sound on")

// A Bluetooth microphone is passed over when macOS selects it, whatever it is called.
func mic(_ uid: String, _ transport: UInt32) -> InputDevice {
    InputDevice(id: 0, uid: uid, transport: transport)
}
let wireless = mic("wireless", kAudioDeviceTransportTypeBluetooth)
let lowEnergy = mic("low energy", kAudioDeviceTransportTypeBluetoothLE)
let plugged = mic("plugged", kAudioDeviceTransportTypeUSB)
let inside = mic("inside", kAudioDeviceTransportTypeBuiltIn)
let docked = mic("docked", kAudioDeviceTransportTypeThunderbolt)
let silent = [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
              kAudioDeviceTransportTypeContinuityCaptureWireless, kAudioDeviceTransportTypeUnknown]
    .map { mic("never \($0)", $0) }
func instead(_ system: InputDevice, _ inputs: [InputDevice], last: String? = nil) -> String? {
    MicrophoneChoice.replacement(for: system, among: inputs, last: last)?.uid
}
check(instead(wireless, silent + [docked, plugged, inside]) == "inside", "the built-in one first")
check(instead(lowEnergy, [lowEnergy, docked, plugged]) == "plugged", "then USB")
check(instead(wireless, [wireless, docked]) == "docked", "then another wired one")
check(instead(wireless, [wireless, inside, plugged], last: "plugged") == "plugged", "the one last used wins")
check(instead(wireless, [wireless, inside], last: "unplugged") == "inside", "unless it has gone")
check(instead(wireless, [wireless, lowEnergy, inside], last: "low energy") == "inside", "never another Bluetooth one")
check(instead(wireless, [wireless, lowEnergy] + silent) == nil, "nothing wired: keep the system's")
check(instead(plugged, [wireless, plugged, inside]) == nil, "a wired microphone is left alone")

// Claudedive's own voice coming back through the microphone.
check(Utterance.isEcho("need your OK", of: "I need your OK."), "echo of the prompt")
check(Utterance.isEcho("I need your ok", of: "I need your OK."), "echo of all of it")
check(!Utterance.isEcho("open the tracker", of: "I need your OK."), "not an echo")
check(!Utterance.isEcho("you", of: "I need your OK."), "whole words only")
check(!Utterance.isEcho("allow", of: ""), "nothing was said")

// While a prompt is up, only "allow" approves.
for words in ["um allow", "uh, allow it"] { check(Utterance.isYes(words), "allow after a noise: \(words)") }
for words in ["um", "uh, hmm"] { check(Utterance.isNoise(words), "noise: \(words)") }
for words in ["ok", "yes", "sure", "allow"] { check(!Utterance.isNoise(words), "a word: \(words)") }
check(VoiceApproval.refusal(enabled: true, began: 11.2, shown: 10, lastSound: 10.7) == nil, "soon after the beep")

// Other words instead of an answer: the action is dropped and Claude gets the words.
var (aside, asideDesk, asideWire) = apiAgent([Reply(content: [
    toolUse("a", "request_approval", ["summary": "Delete the files"], computer: false),
    toolUse("b", "left_click", spot)], stopReason: "tool_use"), ending])
asideDesk.onApprove = { aside.steer("open the tracker instead") }
await aside.run("x")
let afterAside = history(asideWire.bodies.last ?? [:])
check(!wasClicked(asideDesk), "the pending action is dropped")
check(afterAside.contains("something else instead of answering") && afterAside.contains("open the tracker instead"),
      "the new words reach Claude with the refusal")
check(!afterAside.contains("The user declined"), "not reported as a flat no")

check(Utterance.isMute("Stop listening.") && Utterance.isMute("mute"), "mic off by voice")
check(!Utterance.isMute("mute the video") && !Utterance.isStop("stop listening"), "other requests are not mic off")

await checkSideTalk()
await firstLookChecks()
cleanupChecks()

// Optional, uses your Claude plan: the real CLI, through the real socket, clicking a fake screen.
if CommandLine.arguments.contains("--live") {
    await checkSideTalkLive(ClaudeCode.installed!)
    let screen = FakeDesktop()
    screen.image = redSquare(width: 1366, height: 883, centre: CGPoint(x: 1017, y: 231))
    var looking = viaCode
    looking.firstLook = true
    let live = Agent(config: looking, transport: FakeTransport([]), desktop: screen)
    live.delegate = screen
    let socket = ToolSocket(path: scratch.appendingPathComponent("s").path, server: ToolServer(agent: live))
    try socket.start()
    live.claudeCode = ClaudeCode(executable: ClaudeCode.installed!, socket: socket.path, directory: scratch)
    await live.run("Left-click the centre of the red square, then stop.")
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
    var sockets: [ToolSocket] = []
    @MainActor func copy(_ config: AgentConfig) throws -> (Agent, ClaudeCode, FakeDesktop) {
        let desk = FakeDesktop()
        let agent = Agent(config: config, transport: FakeTransport([]), desktop: desk)
        agent.delegate = desk
        let socket = ToolSocket(path: path, server: ToolServer(agent: agent))
        try socket.start()
        sockets.append(socket)  // a socket that is let go stops serving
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
    oldDesk.image = redSquare(width: 1366, height: 883, centre: CGPoint(x: 400, y: 300))
    await old.run("Remember this word for later: heron. Take one screenshot, then reply with just ok.")
    let stopped = Task { await old.run("Take a screenshot, then wait 30 seconds, then take another.") }
    try await Task.sleep(nanoseconds: 9_000_000_000)
    stopped.cancel()
    await stopped.value
    // Clearing the picture copies must not stop the conversation from resuming.
    let logs = SessionCleanup.folder(for: place)
    func pictures() -> Int {
        (FileManager.default.enumerator(atPath: logs.path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".jpg") || $0.hasSuffix(".png") }.count
    }
    let before = pictures()
    SessionCleanup.run(logs, keeping: [kept ?? ""])
    print("picture copies: \(before) before clean-up, \(pictures()) after")
    check(before > 0 && pictures() == 0, "live clean-up finds and removes the copies")
    check(FileManager.default.fileExists(atPath: logs.appendingPathComponent("\(kept ?? "").jsonl").path),
          "live clean-up keeps the log")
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
