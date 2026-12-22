import Foundation

/// Gathers continuous speech recognition into whole requests: one ends only after a real pause,
/// however many pieces the recogniser delivers it in.
public struct Utterance {
    public static let pause: TimeInterval = 2.5
    private var committed: [String] = []
    private var partial = ""
    private var changedAt: TimeInterval = 0

    public init() {}

    public var text: String { (committed + [partial]).filter { !$0.isEmpty }.joined(separator: " ") }

    /// `transcript` is what the recogniser has for its current segment.
    public mutating func hear(_ transcript: String, at now: TimeInterval) {
        guard !transcript.isEmpty, transcript != partial else { return }
        if Self.restarted(from: partial, to: transcript) { commit() }
        partial = transcript
        changedAt = now
    }

    /// The recogniser is done with this segment; the request may not be.
    public mutating func commit() {
        if !partial.isEmpty { committed.append(partial) }
        partial = ""
    }

    /// The finished request, once nothing new has been heard for long enough. "Stop" can't wait.
    public mutating func take(at now: TimeInterval) -> String? {
        let silence = Self.isStop(text) ? 0.7 : Self.pause
        guard !text.isEmpty, now - changedAt >= silence else { return nil }
        defer { committed = []; partial = "" }
        return text
    }

    /// After a pause the on-device recogniser can drop what it had and start a new transcript.
    private static func restarted(from old: String, to new: String) -> Bool {
        let before = normalised(old).split(separator: " "), after = normalised(new).split(separator: " ")
        return before.count >= 3 && after.count * 2 <= before.count && before.first != after.first
    }

    public static func isFiller(_ text: String) -> Bool {
        ["um", "uh", "er", "hmm", "mm", "mhm", "okay", "ok", "yeah", "thanks", "thank you", "um okay"]
            .contains(normalised(text))
    }

    /// The whole request has to be the command, so "stop the music" is still a task.
    public static func isStop(_ text: String) -> Bool {
        ["stop", "stop stop", "stop it", "stop that", "cancel", "cancel that"].contains(normalised(text))
    }

    public static func isNo(_ text: String) -> Bool {
        isStop(text) || ["no", "no no", "nope", "don't", "don't allow", "do not"].contains(normalised(text))
    }

    private static func normalised(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
