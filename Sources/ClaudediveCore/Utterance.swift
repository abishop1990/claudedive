import CoreAudio
import Foundation

/// Gathers continuous speech recognition into whole requests: one ends only after a real pause,
/// however many pieces the recogniser delivers it in.
public struct Utterance {
    public static let pause: TimeInterval = 2.5
    private var committed: [String] = []
    private var partial = ""
    private var changedAt: TimeInterval = 0
    /// When the first words of the request were heard.
    public private(set) var began: TimeInterval = 0

    public init() {}

    public var text: String { (committed + [partial]).filter { !$0.isEmpty }.joined(separator: " ") }

    /// `transcript` is what the recogniser has for its current segment.
    public mutating func hear(_ transcript: String, at now: TimeInterval) {
        guard !transcript.isEmpty, transcript != partial else { return }
        if text.isEmpty { began = now }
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
        // "Allow" shouldn't wait as long as a request that may still be going. "Yes" often starts one.
        let silence = Self.isStop(text) || Self.isMute(text) ? 0.7 : Self.isAllow(text) ? 1.0 : Self.pause
        guard !text.isEmpty, now - changedAt >= silence else { return nil }
        defer { committed = []; partial = "" }
        return text
    }

    /// After a pause the on-device recogniser can drop what it had and start a new transcript.
    private static func restarted(from old: String, to new: String) -> Bool {
        let before = normalised(old).split(separator: " "), after = normalised(new).split(separator: " ")
        return before.count >= 3 && after.count * 2 <= before.count && before.first != after.first
    }

    private static let noises: Set<String> = ["um", "uh", "er", "hmm", "mm", "mhm"]

    /// A sound rather than a word.
    public static func isNoise(_ text: String) -> Bool {
        normalised(text).split(separator: " ").allSatisfy { noises.contains(String($0)) }
    }

    public static func isFiller(_ text: String) -> Bool {
        ["um", "uh", "er", "hmm", "mm", "mhm", "okay", "ok", "yeah", "thanks", "thank you", "um okay"]
            .contains(normalised(text))
    }

    /// The whole request has to be the command, so "stop the music" is still a task.
    public static func isStop(_ text: String) -> Bool {
        ["stop", "stop stop", "stop it", "stop that", "cancel", "cancel that"].contains(normalised(text))
    }

    /// Turns the microphone off. As with stop, it has to be the whole request.
    public static func isMute(_ text: String) -> Bool {
        ["stop listening", "mute", "mute yourself", "mic off", "turn off the mic", "go to sleep"]
            .contains(normalised(text))
    }

    public static func isNo(_ text: String) -> Bool {
        isStop(text) || ["no", "no no", "nope", "don't", "don't allow", "do not"].contains(normalised(text))
    }

    private static let leadIns: Set<String> = ["yes", "yeah", "yep", "okay", "ok", "sure", "please", "let's"]
    private static let approvals: Set<String> = [
        "allow", "allow it", "allow that", "allow this", "approve", "approve it", "approve that",
        "approve this", "approved", "confirm", "confirmed", "do it", "go ahead", "go ahead and allow it",
        "go ahead and allow that", "go ahead and approve", "go ahead and approve it",
        "go ahead and approve that",
    ]

    /// The whole answer has to be an approval: "allow me to explain" and "yes but not that one" are
    /// not. Of the words that only lead into one, "yes" alone counts; "okay" and "yeah" are said
    /// too readily.
    public static func isYes(_ text: String) -> Bool {
        var words = normalised(text).split(separator: " ").map(String.init).filter { !noises.contains($0) }
        if words.last == "please" { words.removeLast() }
        let answer = words.drop(while: leadIns.contains)
        return answer.isEmpty ? words.contains("yes") : approvals.contains(answer.joined(separator: " "))
    }

    private static func isAllow(_ text: String) -> Bool {
        isYes(text) && normalised(text).split(separator: " ").contains("allow")
    }

    /// Our own words heard back: a run of them, out of what we said.
    public static func isEcho(_ heard: String, of said: String) -> Bool {
        let words = normalised(heard)
        return !words.isEmpty && " \(normalised(said)) ".contains(" \(words) ")
    }

    private static func normalised(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

public enum AudioOutput {
    /// Whether the microphone can't hear what is sent to this output, going by what the device says
    /// it is. Virtual and grouped devices can pass sound on to speakers, so they never count.
    public static func isHeadphones(transport: UInt32, terminals: [UInt32]) -> Bool {
        let direct = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                      kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBuiltIn]
        let usbHeadphones: UInt32 = 0x0302  // some devices give the USB code instead
        return direct.contains(transport) && !terminals.isEmpty
            && terminals.allSatisfy { $0 == kAudioStreamTerminalTypeHeadphones || $0 == usbHeadphones }
    }
}

/// Whether a spoken approval may answer the prompt that is showing. Speech recognition can't tell
/// voices apart, so this only rules out what the Mac itself can know about.
public enum VoiceApproval {
    /// Why it doesn't count, or nil if it does.
    public static func refusal(enabled: Bool, began: TimeInterval, shown: TimeInterval,
                               lastSound: TimeInterval?) -> String? {
        // The prompt's own beep is over within its first second.
        let lastSound = lastSound.flatMap { $0 > shown + 1 ? $0 : nil }
        if !enabled {
            return "Voice can turn this down, but allowing takes a click, unless you turn on Allow by Voice "
                + "on the approval card or in the menu bar."
        }
        if began < shown + 1 { return "That came before you could have read the prompt. Say it again." }
        if let lastSound, lastSound > began - 1.5 {
            return "The Mac was playing sound that may not have been in headphones, so that may not have been "
                + "you. Say it again when it's quiet, or click Allow."
        }
        return nil
    }
}
