import Foundation

/// The microphone hears the whole room. This asks a small model who something was said to, so talk
/// to a pet or a person isn't taken as an instruction. It can only ignore speech: it approves
/// nothing, has no tools, and passes the words on unless it is clearly told they were for someone else.
@MainActor
public final class SideTalk {
    static let model = "claude-haiku-5-5"
    static let prompt = """
        A person has a computer assistant whose microphone is always on. They also talk to their cat and \
        to other people in the room. Each message is one thing the microphone heard. Answer with exactly \
        one word: OTHER or ASSISTANT. Answer OTHER only if it is clearly said to a pet or another person, \
        or has nothing to do with the computer, their work or the assistant. Everything else is ASSISTANT, \
        including the person thinking out loud about their work or about what the assistant said, and \
        saying that they need a moment, want to read something or have not decided yet: the assistant \
        needs to hear that. Judge each message on its own, whatever you answered before. If you are \
        unsure, answer ASSISTANT.
        """
    /// The CLI keeps every message it was sent, so it is replaced before that adds up.
    static let limit = 20

    private let transport: Transport
    private let executable: String?
    private let directory: URL
    private let usage: UsageLog?
    private let timeout: TimeInterval

    private var process: Process?
    private var input: FileHandle?
    private var events: AsyncStream<String>?
    private var lines: AsyncStream<String>.Continuation?
    private var sent = 0
    private var last: Task<Bool, Never>?
    private var waiting = 0
    private var stops = 0

    /// True while something heard is still being judged, and so may yet turn out to be a correction.
    public var isJudging: Bool { waiting > 0 }

    public init(transport: Transport, executable: String?, directory: URL, usageFile: URL? = nil,
                timeout: TimeInterval = 4) {
        self.transport = transport
        self.executable = executable
        self.directory = directory
        usage = usageFile.map(UsageLog.init)
        self.timeout = timeout
    }

    /// False only when the model says this was for someone else. `context` says what the app is doing
    /// and what it last said. Calls are answered in the order they were made.
    public func isForClaudedive(_ heard: String, context: String, useClaudeCode: Bool) async -> Bool {
        // Quoted, so nothing heard or shown can pass for part of our own message.
        guard let words = Self.quoted(heard), let about = Self.quoted(String(context.prefix(500)))
        else { return true }
        let message = "Heard: \(words)\nContext: \(about)"
        let previous = last, era = stops
        waiting += 1
        defer { waiting -= 1 }
        // One at a time: the CLI holds one conversation.
        let mine = Task { () -> Bool in
            _ = await previous?.value
            guard era == stops else { return true }
            let verdict = useClaudeCode ? await askCLI(message) : await askAPI(message)
            return !Self.meansOther(verdict)
        }
        last = mine
        return await mine.value
    }

    /// Ends the CLI. Anything still being judged counts as for Claudedive; a later call starts it again.
    public func stop() {
        stops += 1
        end()
    }

    static func meansOther(_ verdict: String?) -> Bool {
        verdict?.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation } == "other"
    }

    private static func quoted(_ text: String) -> String? {
        let data = try? JSONSerialization.data(withJSONObject: text,
                                               options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    private func askAPI(_ message: String) async -> String? {
        let body: JSON = [
            "model": Self.model,
            "max_tokens": 10,
            // The transport only reads streamed replies.
            "stream": true,
            "thinking": ["type": "disabled"],
            "output_config": ["effort": "low"],
            "system": Self.prompt,
            "messages": [["role": "user", "content": message]],
        ]
        return await beforeTimeout { [transport] in
            guard let reply = try? await transport.send(body, onNote: { _ in }),
                  reply.stopReason == "end_turn" else { return nil }
            return reply.content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined()
        }
    }

    private func askCLI(_ message: String) async -> String? {
        guard let executable else { return nil }
        do {
            if process?.isRunning != true || sent >= Self.limit {
                end()
                try start(executable)
            }
            let json: JSON = ["type": "user",
                              "message": ["role": "user", "content": [["type": "text", "text": message]]]]
            var line = try JSONSerialization.data(withJSONObject: json)
            line.append(10)
            try input?.write(contentsOf: line)
        } catch {
            end()
            return nil
        }
        sent += 1
        guard let events else { return nil }
        let answer = await beforeTimeout { [usage] in
            for await line in events {
                guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON else { continue }
                usage?.record(event)
                guard event["type"] as? String == "result" else { continue }
                let reason = event["stop_reason"] as? String ?? "end_turn"
                guard event["subtype"] as? String == "success", event["is_error"] as? Bool != true,
                      reason == "end_turn" else { return nil }
                return event["result"] as? String
            }
            return nil
        }
        // A process that hung, died or failed isn't asked again: its late answer could pass for the next.
        if answer == nil { end() }
        return answer
    }

    /// What `work` returns, or nil once time is up, even if the work ignores being cancelled.
    private func beforeTimeout(_ work: @escaping () async -> String?) async -> String? {
        let (first, finish) = AsyncStream.makeStream(of: String?.self)
        let working = Task { _ = finish.yield(await work()) }
        let timer = Task { [timeout] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            finish.yield(nil)
        }
        defer {
            working.cancel()
            timer.cancel()
        }
        for await answer in first { return answer }
        return nil
    }

    private func start(_ executable: String) throws {
        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--model", Self.model, "--effort", "low", "--system-prompt", Self.prompt,
            // Nothing from the user's own setup, and no tools.
            "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
            "--tools", "", "--no-session-persistence",
        ]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        process.currentDirectoryURL = directory
        usage?.prune()
        // A clean environment, so an API key or a parent Claude session can't change who pays.
        process.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "SHELL"].contains($0.key)
        }
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // Writing to a CLI that has died must be an error here, not a signal that ends the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (events, lines) = AsyncStream.makeStream(of: String.self)
        nonisolated(unsafe) var buffer = Data()  // only the reader callback touches it, one call at a time
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                lines.finish()
                return
            }
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                lines.yield(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...end)
            }
        }
        try process.run()
        self.process = process
        self.input = stdin.fileHandleForWriting
        self.events = events
        self.lines = lines
        sent = 0
    }

    private func end() {
        // Nothing is saved, and a hung CLI may not answer a polite request to quit.
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        lines?.finish()
        process = nil
        input = nil
        events = nil
        lines = nil
    }
}
