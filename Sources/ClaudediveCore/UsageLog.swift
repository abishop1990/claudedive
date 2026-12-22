import Foundation

/// Token counts from the CLI, so another tool can tell how much of a plan the app uses. Counts,
/// ids, model and time only: never message content, tool input or screenshots.
struct UsageLog {
    let file: URL
    private static let kept: TimeInterval = 8 * 24 * 3600

    /// Assistant events arrive during a turn but undercount output; the result has the turn's total.
    func record(_ event: JSON) {
        var line: JSON
        switch event["type"] as? String {
        case "assistant":
            guard let message = event["message"] as? JSON, let usage = message["usage"] as? JSON else { return }
            line = ["id": message["id"] ?? "", "model": message["model"] ?? "", "usage": usage]
        case "result":
            guard let tokens = (event["usage"] as? JSON)?["output_tokens"] else { return }
            line = ["output_tokens": tokens]
        default:
            return
        }
        line["type"] = event["type"]
        line["session"] = event["session_id"] ?? ""
        line["time"] = ISO8601DateFormatter().string(from: Date())
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { return }
        data.append(10)
        // Losing a count must never break a turn, so every failure here is ignored.
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    /// Drops lines too old to count against any limit.
    func prune(now: Date = Date()) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let formatter = ISO8601DateFormatter()
        let lines = text.split(separator: "\n")
        let recent = lines.filter { line in
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON,
                  let time = (entry["time"] as? String).flatMap(formatter.date) else { return false }
            return now.timeIntervalSince(time) < Self.kept
        }
        guard recent.count < lines.count else { return }
        try? Data(recent.map { $0 + "\n" }.joined().utf8).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
