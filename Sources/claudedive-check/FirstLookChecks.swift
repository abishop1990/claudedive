import ClaudediveCore
import Foundation

/// A screen whose picture can name its display, fail, or have something happen while it is taken.
@MainActor
private final class LookDesktop: Desktop, AgentDelegate {
    var performed: [Action] = []
    var asked: [String] = []
    var events: [AgentEvent] = []
    var label = ""
    var fails = false
    var named = false
    var picture = Data(repeating: 1, count: 300)
    var onLook: (() -> Void)?
    var onHold: (() -> Void)?
    var clicked: Bool { performed.contains { if case .click = $0 { return true }; return false } }

    func context(for action: Action) async -> ActionContext {
        var context = ActionContext()
        context.targetLabel = label
        return context
    }
    func perform(_ action: Action) async throws -> ActionOutput {
        performed.append(action)
        guard action == .screenshot else { return .done }
        onLook?()
        onLook = nil
        if fails { throw ToolError("No Screen Recording permission.") }
        return named ? .parts([.text("Display 2 of 3."), .image(picture)]) : .image(picture)
    }
    func annotate(_ marks: [Mark]) async throws {}
    func clearAnnotations() {}
    func waitForUser() async throws -> Bool { false }
    func showDisplay(_ number: Int) async throws -> ActionOutput { .done }
    func overview() async throws -> ActionOutput { .done }
    func agent(_ event: AgentEvent) { events.append(event) }
    func approve(_ reason: String) async -> Bool {
        asked.append(reason)
        return false
    }
    func hold() async {
        onHold?()
        onHold = nil
    }
}

private func content(_ message: JSON) -> [JSON] { message["content"] as? [JSON] ?? [] }
private func kinds(_ blocks: [JSON]) -> [String] { blocks.map { $0["type"] as? String ?? "" } }
private func words(_ blocks: [JSON]) -> String { blocks.compactMap { $0["text"] as? String }.joined(separator: "\n") }
/// Pictures anywhere in a history, including inside tool results.
private func pictures(_ blocks: [JSON]) -> Int {
    blocks.reduce(0) {
        $0 + ($1["type"] as? String == "image" ? 1 : 0) + pictures($1["content"] as? [JSON] ?? [])
    }
}
private func pictures(in body: JSON) -> Int { pictures(body["messages"] as? [JSON] ?? []) }

@MainActor
func firstLookChecks() async {
    do { try await run() } catch { check(false, "first look checks threw: \(error)") }
}

@MainActor
private func run() async throws {
    var looking = AgentConfig()
    looking.firstLook = true
    func api(_ replies: [Reply], _ config: AgentConfig? = nil) -> (Agent, LookDesktop, FakeTransport) {
        let config = config ?? looking
        let desk = LookDesktop()
        let wire = FakeTransport(replies)
        let agent = Agent(config: config, transport: wire, desktop: desk)
        agent.delegate = desk
        return (agent, desk, wire)
    }
    let tap = Reply(content: [toolUse("a", "left_click", ["coordinate": [5, 5]])], stopReason: "tool_use")
    let over = Reply(content: [], stopReason: "end_turn")
    check(!AgentConfig().firstLook, "off unless asked for")

    // The task arrives with the screen, so the first reply can act.
    var (agent, desk, wire) = api([tap, over])
    desk.named = true
    await agent.run("open notes")
    var first = content((wire.bodies[0]["messages"] as! [JSON])[0])
    check(kinds(first) == ["text", "text", "text", "image"], "task, note, display, picture")
    check(first.first?["text"] as? String == "open notes", "the task is unchanged")
    check(words(first).contains("need not take a screenshot") && words(first).contains("Display 2 of 3."),
          "Claude is told, and which display")
    check(desk.performed.count == 2 && desk.performed.first == .screenshot && desk.clicked, "acts on the first reply")

    // Words said mid-task carry no picture, whether after tool results or after a finished turn.
    (agent, desk, wire) = api([tap, over, over])
    desk.onHold = { [unowned agent] in agent.steer("the other one") }
    await agent.run("x")
    check(pictures(in: wire.bodies.last!) == 1, "steering has no picture")
    (agent, desk, wire) = api([over, over])
    desk.onLook = { [unowned agent] in agent.steer("and then this") }
    await agent.run("x")
    check(wire.bodies.count == 2 && pictures(in: wire.bodies[1]) == 1, "nor as its own message")

    // Something said while the picture was being taken still holds the first action.
    (agent, desk, wire) = api([tap, over])
    desk.onLook = { [unowned agent] in agent.steer("wait, not that one") }
    await agent.run("x")
    check(!desk.clicked && words(content((wire.bodies[1]["messages"] as! [JSON]).last!)).contains("not that one"),
          "speech during the look holds")

    // The picture approves nothing.
    (agent, desk, wire) = api([tap, over])
    desk.label = "Send"
    await agent.run("x")
    check(desk.asked.count == 1 && !desk.clicked, "a first click on Send still asks")

    // No picture: the task runs without one and nothing is reported.
    (agent, desk, wire) = api([over])
    desk.fails = true
    await agent.run("x")
    first = content((wire.bodies[0]["messages"] as! [JSON])[0])
    check(kinds(first) == ["text"] && desk.events == [.finished], "a failed look is silent")

    var off = AgentConfig()
    off.firstLook = false
    (agent, desk, wire) = api([over], off)
    await agent.run("x")
    check(desk.performed.isEmpty && kinds(content((wire.bodies[0]["messages"] as! [JSON])[0])) == ["text"],
          "can be turned off")

    // Stop or Start Fresh while looking: nothing is sent or done.
    (agent, desk, wire) = api([tap, over])
    var running: Task<Void, Never>!
    desk.onLook = { running.cancel() }
    running = Task { [agent] in await agent.run("x") }
    await running.value
    check(wire.bodies.isEmpty && agent.messages.isEmpty && !desk.clicked, "stop during the look")
    check(desk.events == [.problem("Stopped.")], "and says so")
    (agent, desk, wire) = api([tap, over])
    desk.onLook = { [unowned agent] in agent.reset() }
    await agent.run("x")
    check(wire.bodies.isEmpty && agent.messages.isEmpty && desk.events.isEmpty, "start fresh during the look")

    // With no room left in the history, the picture is left out rather than restarting the conversation.
    var one = looking
    one.imageCountBudget = 1
    (agent, desk, wire) = api([over, over], one)
    await agent.run("EARLIER-TASK")
    await agent.run("later task")
    check(pictures(in: wire.bodies[1]) == 1 && words((wire.bodies[1]["messages"] as! [JSON]).flatMap(content))
        .contains("EARLIER-TASK"), "the budget is respected and the history kept")

    // A request that never got an answer gives its share of the budget back.
    final class Offline: Transport {
        var bodies: [JSON] = []
        func send(_ body: JSON, onNote: @escaping (String) -> Void) async throws -> Reply {
            bodies.append(body)
            if bodies.count == 1 { throw URLError(.notConnectedToInternet) }
            return Reply(content: [], stopReason: "end_turn")
        }
    }
    let offline = Offline()
    let retried = Agent(config: one, transport: offline, desktop: desk)
    await retried.run("first")
    await retried.run("second")
    check(pictures(in: offline.bodies[1]) == 1, "a dropped picture is not counted")

    // The CLI route, with stand-ins that keep what they were sent.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cd-look-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = folder.appendingPathComponent("sent.log")
    func stand(_ name: String, _ script: String) throws -> String {
        let file = folder.appendingPathComponent(name)
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }
    func sent() -> [[JSON]] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON)?["message"] as? JSON
        }.map(content)
    }
    let ok = #"echo '{"type":"result","subtype":"success","is_error":false}'"#
    let echoes = try stand("claude", """
        #!/bin/sh
        while read -r line; do
            printf '%s\\n' "$line" >> '\(log.path)'
            sleep 1
            \(ok)
        done
        """)
    var viaCode = looking
    viaCode.useClaudeCode = true
    // These counts belong to the API history, so they must not turn the CLI route's picture off.
    viaCode.imageCountBudget = 0
    func cli(_ executable: String, session: String? = nil) -> (Agent, ClaudeCode, LookDesktop) {
        let desk = LookDesktop()
        let code = ClaudeCode(executable: executable, socket: "/nowhere", directory: folder, sessionID: session)
        let agent = Agent(config: viaCode, transport: FakeTransport([]), desktop: desk)
        agent.delegate = desk
        agent.claudeCode = code
        return (agent, code, desk)
    }

    var (other, code, screen) = cli(echoes)
    let task = Task { [other] in await other.run("open notes") }
    try await Task.sleep(nanoseconds: 400_000_000)
    other.steer("MID-TASK")
    await task.value
    var lines = sent()
    check(lines.count == 2 && kinds(lines.first ?? []) == ["text", "text", "image"], "CLI task carries the picture")
    check(words(lines.first ?? []).contains("need not take a screenshot"), "and says so")
    check(kinds(lines.last ?? []) == ["text"] && words(lines.last ?? []) == "MID-TASK", "CLI steering has none")
    check((lines.first?.last?["source"] as? JSON)?["data"] as? String == screen.picture.base64EncodedString(),
          "the picture arrives whole")
    await other.run("again")
    check(kinds(sent().last ?? []) == ["text", "text", "image"], "every new task gets one")
    code.end()

    // A CLI that can't resume exits without reading a message far bigger than the pipe holds.
    try? FileManager.default.removeItem(at: log)
    let gone = try stand("claude-gone", """
        #!/bin/sh
        case "$*" in *"--resume gone"*)
            echo '{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found with session ID: gone"]}'
            exit 1;;
        esac
        read -r line
        printf '%s\\n' "$line" >> '\(log.path)'
        \(ok)
        read -r line
        """)
    (other, code, screen) = cli(gone, session: "gone")
    screen.picture = Data(repeating: 7, count: 300_000)
    other.recap = { "RECAP-OF-EARLIER" }
    await other.run("carry on")
    lines = sent()
    check(screen.events == [.finished], "resume failure with a picture still recovers: \(screen.events)")
    check(lines.count == 1 && kinds(lines.first ?? []) == ["text", "text", "image"]
        && words(lines.first ?? []).contains("RECAP-OF-EARLIER"), "with the recap and the picture")
    check(screen.performed == [.screenshot], "looked once")
    code.end()

    // Stop while looking never reaches the CLI.
    try? FileManager.default.removeItem(at: log)
    (other, code, screen) = cli(echoes)
    var stopping: Task<Void, Never>!
    screen.onLook = { stopping.cancel() }
    stopping = Task { [other] in await other.run("x") }
    await stopping.value
    check(sent().isEmpty && screen.events == [.problem("Stopped.")], "CLI stop during the look")
    code.end()
}
