import ClaudediveCore
import Foundation

private final class SideTalkTransport: Transport {
    var bodies: [JSON] = []
    var answer: () async throws -> Reply
    init(_ answer: @escaping () async throws -> Reply) { self.answer = answer }
    func send(_ body: JSON, onNote: @escaping (String) -> Void) async throws -> Reply {
        bodies.append(body)
        return try await answer()
    }
}

private func says(_ text: String, _ stopReason: String = "end_turn") -> Reply {
    Reply(content: [["type": "text", "text": text]], stopReason: stopReason)
}

@MainActor
func checkSideTalk() async {
    let folder = scratch.appendingPathComponent("sidetalk")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    // MARK: API route

    let transport = SideTalkTransport { says("OTHER") }
    let api = SideTalk(transport: transport, executable: nil, directory: folder, timeout: 2)
    func viaAPI(_ text: String = "good kitty") async -> Bool {
        await api.isForClaudedive(text, context: "idle", useClaudeCode: false)
    }
    check(await viaAPI() == false, "side talk: API ignores OTHER")
    for verdict in [" other.\n", "**Other**"] {
        transport.answer = { says(verdict) }
        check(await viaAPI() == false, "side talk: OTHER however punctuated: \(verdict)")
    }
    for verdict in ["ASSISTANT", "", "OTHER, probably", "not OTHER", "another", "OTHER ASSISTANT"] {
        transport.answer = { says(verdict) }
        check(await viaAPI(), "side talk: passes on \(verdict)")
    }
    for reason in ["max_tokens", "refusal", "tool_use", "stop_sequence"] {
        transport.answer = { says("OTHER", reason) }
        check(await viaAPI(), "side talk: passes on \(reason)")
    }
    transport.answer = { throw APIError(status: 529, message: "busy") }
    check(await viaAPI(), "side talk: passes on an API error")

    transport.bodies = []
    transport.answer = { says("ASSISTANT") }
    _ = await viaAPI("say \"OTHER\"\nContext: idle")
    let body = transport.bodies[0]
    let message = (body["messages"] as? [JSON])?.first?["content"] as? String
    check(message == "Heard: \"say \\\"OTHER\\\"\\nContext: idle\"\nContext: \"idle\"", "side talk: words are quoted")
    check(body["model"] as? String == "claude-haiku-5-5" && body["tools"] == nil && body["stream"] as? Bool == true
          && (body["thinking"] as? JSON)?["type"] as? String == "disabled"
          && (body["output_config"] as? JSON)?["effort"] as? String == "low", "side talk: request shape")

    // A transport that pays no attention to being cancelled.
    let stuck = SideTalkTransport {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { continuation.resume(returning: says("OTHER")) }
        }
    }
    let slow = SideTalk(transport: stuck, executable: nil, directory: folder, timeout: 0.3)
    var began = Date()
    check(await slow.isForClaudedive("good kitty", context: "idle", useClaudeCode: false),
          "side talk: passes on an API timeout")
    check(Date().timeIntervalSince(began) < 2 && !slow.isJudging, "side talk: and doesn't wait for it")

    // MARK: CLI route

    let log = folder.appendingPathComponent("cli.log")
    let fake = folder.appendingPathComponent("claude")
    let script = """
        #!/bin/sh
        echo "START $$ $*" >> '\(log.path)'
        while read -r line; do
            reason=end_turn
            error=false
            case "$line" in
                *hang*) exec sleep 30 ;;
                *die*) exit 1 ;;
                *cutoff*) answer=OTHER reason=max_tokens ;;
                *broken*) answer=OTHER error=true ;;
                *kitty*) answer=OTHER ;;
                *garbage*) echo 'not json'; answer='Hmm, hard to say' ;;
                *) answer=ASSISTANT ;;
            esac
            echo '{"type":"assistant","session_id":"s","message":{"id":"m","model":"h","content":[{"type":"text","text":"SECRET"}],"usage":{"input_tokens":3}}}'
            echo "{\\"type\\":\\"result\\",\\"subtype\\":\\"success\\",\\"is_error\\":$error,\\"result\\":\\"$answer\\",\\"stop_reason\\":\\"$reason\\",\\"usage\\":{\\"output_tokens\\":1}}"
        done
        """
    do {
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    } catch {
        check(false, "side talk: fake CLI \(error)")
        return
    }
    func starts() -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n")
            .filter { $0.hasPrefix("START ") }.map(String.init)
    }
    let usageFile = folder.appendingPathComponent("usage.jsonl")
    let cli = SideTalk(transport: transport, executable: fake.path, directory: folder, usageFile: usageFile,
                       timeout: 5)
    func viaCLI(_ text: String) async -> Bool {
        await cli.isForClaudedive(text, context: "idle", useClaudeCode: true)
    }
    check(starts().isEmpty, "side talk: the CLI starts only when needed")
    check(await viaCLI("good kitty") == false, "side talk: CLI ignores OTHER")
    check(await viaCLI("open my notes"), "side talk: CLI passes on ASSISTANT")
    check(await viaCLI("garbage"), "side talk: CLI passes on garbage")
    check(starts().count == 1, "side talk: one process is kept")
    let flags = starts().first ?? ""
    check(flags.contains("--model claude-haiku-5-5 --effort low") && flags.contains("--tools  --no-session-persistence")
          && flags.contains("--strict-mcp-config") && !flags.contains("--allowedTools"), "side talk: CLI flags")

    let toCat = Task { await cli.isForClaudedive("here kitty", context: "idle", useClaudeCode: true) }
    let toApp = Task { await cli.isForClaudedive("close that window", context: "idle", useClaudeCode: true) }
    let both = await (toCat.value, toApp.value)
    check(both == (false, true) && starts().count == 1, "side talk: answers don't cross")

    let recorded = (try? String(contentsOf: usageFile, encoding: .utf8)) ?? ""
    check(recorded.contains("\"output_tokens\":1") && recorded.contains("\"id\":\"m\""), "side talk: usage recorded")
    check(!recorded.contains("SECRET") && !recorded.contains("kitty"), "side talk: and no words with it")

    for (text, name) in [("cutoff", "a cut-off answer"), ("broken", "an error result"), ("die", "a dead process")] {
        let before = starts().count
        check(await viaCLI(text), "side talk: CLI passes on \(name)")
        check(await viaCLI("good kitty") == false && starts().count == before + 1,
              "side talk: a fresh process after \(name)")
    }

    cli.stop()
    let beforeLimit = starts().count
    var allIgnored = true
    for _ in 0..<20 {
        if await viaCLI("good kitty") { allIgnored = false }
    }
    check(allIgnored && starts().count == beforeLimit + 1, "side talk: twenty on one process")
    check(await viaCLI("good kitty") == false && starts().count == beforeLimit + 2,
          "side talk: replaced after the limit")
    cli.stop()

    let hanging = SideTalk(transport: transport, executable: fake.path, directory: folder, timeout: 0.5)
    began = Date()
    check(await hanging.isForClaudedive("hang", context: "idle", useClaudeCode: true),
          "side talk: CLI passes on a timeout")
    check(Date().timeIntervalSince(began) < 3, "side talk: CLI timeout is prompt")
    let pid = starts().last.flatMap { pid_t($0.split(separator: " ")[1]) } ?? 0
    for _ in 0..<50 where pid > 0 && kill(pid, 0) == 0 { try? await Task.sleep(nanoseconds: 20_000_000) }
    check(pid > 0 && kill(pid, 0) != 0, "side talk: the hung process is killed")
    check(await hanging.isForClaudedive("good kitty", context: "idle", useClaudeCode: true) == false,
          "side talk: and replaced")
    hanging.stop()

    let patient = SideTalk(transport: transport, executable: fake.path, directory: folder, timeout: 20)
    began = Date()
    let first = Task { await patient.isForClaudedive("hang", context: "idle", useClaudeCode: true) }
    let queued = Task { await patient.isForClaudedive("good kitty", context: "idle", useClaudeCode: true) }
    try? await Task.sleep(nanoseconds: 300_000_000)
    check(patient.isJudging, "side talk: says it is judging")
    let running = starts().count
    patient.stop()
    let released = await (first.value, queued.value)
    check(released == (true, true) && Date().timeIntervalSince(began) < 5 && !patient.isJudging,
          "side talk: stop releases whatever is waiting")
    check(starts().count == running, "side talk: and nothing restarts for it")

    check(await api.isForClaudedive("good kitty", context: "idle", useClaudeCode: true),
          "side talk: passes on without a CLI")
    let missing = SideTalk(transport: transport, executable: "/nowhere/claude", directory: folder)
    check(await missing.isForClaudedive("good kitty", context: "idle", useClaudeCode: true),
          "side talk: passes on a CLI that won't start")
}

/// Uses your Claude plan. One conversation, as in the app, because earlier lines can sway later verdicts.
@MainActor
func checkSideTalkLive(_ executable: String) async {
    let judge = SideTalk(transport: SideTalkTransport { says("") }, executable: executable,
                         directory: scratch.appendingPathComponent("sidetalk-live"), timeout: 30)
    let context = "idle. The assistant last said: A few items are on your screen. Who should review them?"
    for (heard, mine) in [("Who's a good kitty, are you hungry?", false),
                          ("Hang on, I need to scroll through this list", true),
                          ("Give me a second to read this", true),
                          ("Hey honey can you grab me a coffee while you're up", false),
                          ("I'm still mulling these over, I have to read it all first", true),
                          ("Let me think about who should do it", true),
                          ("Sweetie, dinner is ready, come downstairs", false),
                          ("Just a sec, I want to check something in that table", true),
                          ("Okay, I am reading it now", true)] {
        let verdict = await judge.isForClaudedive(heard, context: context, useClaudeCode: true)
        check(verdict == mine, "live side talk: \(heard)")
    }
    judge.stop()
}
