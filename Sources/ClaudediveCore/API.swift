import Foundation

public struct Reply {
    /// Assistant content blocks, to be echoed back unchanged.
    public var content: [JSON]
    public var stopReason: String
    /// Tool-use ids whose streamed input was not valid JSON.
    public var invalidInputIDs: Set<String>

    public init(content: [JSON], stopReason: String, invalidInputIDs: Set<String> = []) {
        self.content = content
        self.stopReason = stopReason
        self.invalidInputIDs = invalidInputIDs
    }
}

public struct APIError: Error, CustomStringConvertible {
    public let status: Int
    public let message: String
    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }
    public var description: String { status == 0 ? message : "API error \(status): \(message)" }
}

public protocol Transport {
    /// `onNote` receives narration as each block finishes: progress updates and text.
    func send(_ body: JSON, onNote: @escaping (String) -> Void) async throws -> Reply
}

/// Rebuilds a message from the server-sent events of a streaming response.
public struct StreamAssembler {
    private var blocks: [Int: JSON] = [:]
    private var partialInputs: [Int: String] = [:]
    private var invalid: Set<String> = []
    private var stopReason: String?
    public private(set) var finished = false

    public init() {}

    /// Returns narration text when a text or thinking block completes.
    @discardableResult
    public mutating func feed(_ event: JSON) throws -> String? {
        let index = event["index"] as? Int ?? 0
        switch event["type"] as? String {
        case "content_block_start":
            blocks[index] = event["content_block"] as? JSON
        case "content_block_delta":
            guard let delta = event["delta"] as? JSON else { break }
            switch delta["type"] as? String {
            case "text_delta": append(index, "text", delta["text"])
            case "thinking_delta": append(index, "thinking", delta["thinking"])
            case "signature_delta": append(index, "signature", delta["signature"])
            case "input_json_delta":
                partialInputs[index, default: ""] += delta["partial_json"] as? String ?? ""
            default: break
            }
        case "content_block_stop":
            if let raw = partialInputs.removeValue(forKey: index), !raw.isEmpty {
                if let input = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? JSON {
                    blocks[index]?["input"] = input
                } else if let id = blocks[index]?["id"] as? String {
                    invalid.insert(id)
                }
            }
            let block = blocks[index]
            let note = (block?["type"] as? String) == "text" ? block?["text"] : block?["thinking"]
            if let note = note as? String, !note.isEmpty { return note }
        case "message_delta":
            stopReason = (event["delta"] as? JSON)?["stop_reason"] as? String ?? stopReason
        case "message_stop":
            finished = true
        case "error":
            let error = event["error"] as? JSON
            throw APIError(status: 0, message: error?["message"] as? String ?? "Stream error")
        default: break
        }
        return nil
    }

    private mutating func append(_ index: Int, _ key: String, _ piece: Any?) {
        guard let piece = piece as? String else { return }
        let existing = blocks[index]?[key] as? String ?? ""
        blocks[index]?[key] = existing + piece
    }

    public func reply() throws -> Reply {
        guard finished, let stopReason else {
            throw APIError(status: 0, message: "The response stream ended early.")
        }
        return Reply(content: blocks.keys.sorted().map { blocks[$0]! },
                     stopReason: stopReason, invalidInputIDs: invalid)
    }
}

public enum Credential {
    case apiKey(String)
    case bearer(String)
}

public struct HTTPTransport: Transport {
    let credential: () throws -> Credential

    public init(credential: @escaping () throws -> Credential) {
        self.credential = credential
    }

    public func send(_ body: JSON, onNote: @escaping (String) -> Void) async throws -> Reply {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        var betas: [String] = []
        if (body["thinking"] as? JSON)?["display"] as? String == "updates" {
            betas.append("thinking-display-updates-2026-08-18")
        }
        if body["fallbacks"] != nil { betas.append("server-side-fallback-2026-07-01") }
        if !betas.isEmpty {
            request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        }
        switch try credential() {
        case .apiKey(let key): request.setValue(key, forHTTPHeaderField: "x-api-key")
        case .bearer(let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)

        var attempt = 0
        while true {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let http = response as! HTTPURLResponse
            if http.statusCode == 200 {
                var assembler = StreamAssembler()
                for try await line in bytes.lines where line.hasPrefix("data:") {
                    let payload = Data(line.dropFirst(5).utf8)
                    guard let event = try JSONSerialization.jsonObject(with: payload) as? JSON else { continue }
                    if let note = try assembler.feed(event) { onNote(note) }
                    if assembler.finished { break }
                }
                return try assembler.reply()
            }
            var text = ""
            for try await line in bytes.lines { text += line }
            let retryable = [429, 500, 502, 503, 529].contains(http.statusCode)
            guard retryable, attempt < 2 else {
                let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON
                let message = (parsed?["error"] as? JSON)?["message"] as? String ?? text
                throw APIError(status: http.statusCode, message: message)
            }
            attempt += 1
            let after = Double(http.value(forHTTPHeaderField: "retry-after") ?? "") ?? Double(attempt * 2)
            try await Task.sleep(nanoseconds: UInt64(min(after, 60) * 1_000_000_000))
        }
    }
}
