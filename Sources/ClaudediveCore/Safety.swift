import Foundation

/// What the Mac looks like at the moment an action is about to run.
public struct ActionContext: Equatable {
    public var appID = ""
    public var appName = ""
    public var windowTitle = ""
    /// Accessibility label of the element under the pointer target.
    public var targetLabel = ""
    /// Accessibility label of the keyboard-focused element.
    public var focusedLabel = ""
    public var focusedIsSecure = false
    public var focusedRole = ""
    /// What the focused field holds, to show in an approval.
    public var focusedValue = ""
    /// Label of the button Return presses in the focused window.
    public var defaultButton = ""
    /// Role of the control under the pointer target, e.g. AXCheckBox.
    public var targetRole = ""
    /// Host of the web page holding the element the action goes to.
    public var webHost = ""
    /// Claude is showing Allow/Deny buttons, so a keystroke could answer them.
    public var permissionPrompt = false
    public var hitsOwnUI = false
    /// The app shows nothing but its window, so the labels the rules go by aren't there.
    public var unreadable = false
    public init() {}
}

public enum Verdict: Equatable {
    case allow
    case ask(String)
    case block(String)
}

/// Rules enforced by the app, whatever the model decides. They depend on accessibility labels,
/// so an unlabelled control passes; the system prompt covers that case with request_approval.
public enum Safety {
    private static let riskyWords = try! NSRegularExpression(
        pattern: #"\b(send|comment|allow|approve|grant|authorize|authorise|trust|bypass|accept edits|delete|erase|remove|empty (the )?(trash|bin)|trash|move to (the )?bin|buy|purchase|pay|place order|order now|book now|subscribe|confirm|invite|revoke|submit|publish|post|tweet|transfer|unsubscribe|sign out|log out|format|discard|install|share|merge|deploy)\b"#,
        options: .caseInsensitive)

    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty",
    ]
    private static let chatApps: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "com.microsoft.teams2", "com.microsoft.teams",
        "org.whispersystems.signal-desktop", "com.facebook.archon", "com.facebook.Messenger", "us.zoom.xos",
    ]
    private static let chatTitles = ["slack", "google chat", "whatsapp", "messenger", "discord", "teams"]
    private static let deleteApps: Set<String> = [
        "com.apple.finder", "com.apple.mail", "com.apple.MobileSMS", "com.apple.Photos",
        "com.apple.Notes",
    ]

    /// Wording of a permission choice, wherever it sits in a label.
    private static let permissionWords = #"\b(allow|approve|grant|don['’]t ask again)\b|^yes,"#
    public static let claudeApp = "com.anthropic.claudefordesktop"
    private static let chatHosts: Set<String> = [
        "chat.google.com", "app.slack.com", "web.whatsapp.com", "discord.com", "teams.microsoft.com",
        "www.messenger.com", "messenger.com", "www.facebook.com", "www.linkedin.com", "www.instagram.com",
        "x.com", "twitter.com", "messages.google.com", "web.telegram.org",
    ]
    private static let claudeSendLabels: Set<String> = ["send", "send message", "queue", "queue message"]
    private static let harmlessPanes: Set<String> = [
        "Appearance", "Displays", "Sound", "Wallpaper", "Screen Saver", "Trackpad", "Mouse",
        "Keyboard", "Notifications", "Focus", "Desktop & Dock", "Control Center", "Battery",
    ]
    private static let settingControls: Set<String> = [
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuItem",
    ]
    private static let changeWords = ["add", "remove", "+", "-", "−", "enable", "disable", "turn on",
                                      "turn off", "change", "set up", "unlock", "reset", "erase"]

    static func isRisky(_ label: String) -> Bool {
        riskyWords.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
    }

    /// Claude's own message box, as opposed to a terminal or other field on the same page.
    static func isClaudeComposer(_ context: ActionContext) -> Bool {
        context.webHost == "claude.ai" && context.focusedRole == "AXTextArea"
            && context.focusedLabel.range(of: #"^(prompt|reply|write .* claude|reply to claude)"#,
                                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Long labels that don't open with an action are titles, such as a session in Claude's sidebar.
    private static func isTitle(_ label: String) -> Bool {
        let words = label.split(separator: " ")
        return words.count >= 5 && !isRisky(String(words[0]))
            && label.range(of: permissionWords, options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// The button a typed or pressed Return would set off, if it is one worth asking about.
    public static func returnPresses(_ context: ActionContext) -> String? {
        // A text area takes Return as a new line, and messages to Claude need no approval.
        if context.focusedRole == "AXTextArea" || isClaudeComposer(context) { return nil }
        if !textRoles.contains(context.focusedRole) && isRisky(context.focusedLabel) { return context.focusedLabel }
        return isRisky(context.defaultButton) ? context.defaultButton : nil
    }

    public static func evaluate(_ action: Action, _ context: ActionContext) -> Verdict {
        let verdict = judge(action, context)
        guard context.unreadable, verdict == .allow else { return verdict }
        // Nothing to go by, so anything that could press a button or fill in a field is asked about.
        let what: String
        switch action {
        case .click(.left, _, _, _), .mouseUp: what = "Click"
        case .drag: what = "Drag"
        case .type: what = "Type"
        case .key(let combo, _), .holdKey(let combo, _):
            guard ["return", "kp_enter", "space", "backspace", "delete"].contains(combo.name) else { return verdict }
            what = "Press \(combo.name)"
        default: return verdict
        }
        return .ask("\(what) in \(context.appName.isEmpty ? "the front app" : context.appName), which Claudedive can’t read")
    }

    private static func judge(_ action: Action, _ context: ActionContext) -> Verdict {
        if context.hitsOwnUI { return .block("That is Claudedive's own control. You may not operate it.") }
        switch action {
        case .key(let combo, _), .holdKey(let combo, _):
            // Turning the microphone on would let whatever the Mac is playing speak as the user.
            if combo.modifiers.isSuperset(of: [.control, .option]) && ["space", "."].contains(combo.name) {
                return .block("That is Claudedive's own shortcut.")
            }
        default: break
        }

        let claude = context.webHost == "claude.ai"
        let composer = isClaudeComposer(context)
        let focused = context.focusedLabel.lowercased()
        let inTextBox = textRoles.contains(context.focusedRole)
        // Editors and web IDEs have terminals of their own, known only by what the box is called.
        let isTerminal = terminals.contains(context.appID)
            || ((claude || inTextBox) && focused.contains("terminal"))
        // A box for messages in an app or site we don't list. An email's body takes Return as a new line.
        let messageBox = inTextBox && !composer && !focused.contains("body")
            && focused.range(of: #"\b(message|reply|chat)\b"#, options: .regularExpression) != nil
        // Return in a one-line field on a web page sends the form it is in.
        let submitsForm = !claude && !context.webHost.isEmpty && !focused.contains("search")
            && ["AXTextField", "AXComboBox"].contains(context.focusedRole)
        let title = context.windowTitle.lowercased()
        // Messages to Claude go without asking. Anywhere else that Return reaches a person or a shell,
        // including a Claude app page we can't identify, it asks.
        let returnSends = claude
            ? context.focusedRole == "AXTextArea" && !composer
            : isTerminal || context.appID == claudeApp || chatApps.contains(context.appID)
                || chatHosts.contains(context.webHost) || chatTitles.contains { title.contains($0) } || messageBox
        let app = context.appName.isEmpty ? "the front app" : context.appName

        if claude && context.permissionPrompt {
            switch action {
            case .type:
                return .ask("Type while Claude is asking for permission")
            case .key(let combo, _), .holdKey(let combo, _):
                if !["tab", "escape", "esc"].contains(combo.name) {
                    return .ask("Press \(combo.name) while Claude is asking for permission")
                }
            default: break
            }
        }

        if context.appID == "com.apple.systempreferences" && !harmlessPanes.contains(context.windowTitle) {
            let change = "Change a setting under \(context.windowTitle) in System Settings"
            switch action {
            case .click(.left, _, _, _), .mouseUp:
                let label = context.targetLabel.lowercased()
                if settingControls.contains(context.targetRole)
                    || (context.targetRole == "AXButton" && changeWords.contains { label.hasPrefix($0) }) {
                    return .ask(change)
                }
            case .key(let combo, _) where ["space", "return"].contains(combo.name):
                return .ask(change)
            default: break
            }
        }

        func clickVerdict(_ label: String) -> Verdict {
            if claude && (claudeSendLabels.contains(label.lowercased()) || isTitle(label)) { return .allow }
            let choice = claude && label.range(of: permissionWords,
                                               options: [.regularExpression, .caseInsensitive]) != nil
            return choice || isRisky(label) ? .ask("Click “\(label)” in \(app)") : .allow
        }

        switch action {
        case .click(.left, _, _, _), .mouseUp:
            return clickVerdict(context.targetLabel)
        case .drag:
            return clickVerdict(context.targetLabel)
        case .type(let text):
            if context.focusedIsSecure {
                return .block("A password field is focused. Ask the user to type it themselves.")
            }
            if returnSends && text.contains(where: \.isNewline) {
                return .ask("Type text containing Return in \(app), which may \(isTerminal ? "run a command" : "send a message")")
            }
            if text.contains(where: \.isNewline), let button = returnPresses(context) {
                return .ask("Type a Return that activates “\(button)” in \(app)")
            }
            if text.contains(where: \.isNewline) && submitsForm {
                return .ask("Type a Return in \(app), which may submit a form")
            }
        case .key(let combo, _), .holdKey(let combo, _):
            if context.focusedIsSecure && !["tab", "escape", "esc"].contains(combo.name) {
                return .block("A password field is focused. Ask the user to type it themselves.")
            }
            let mods = combo.modifiers
            let submits = ["return", "kp_enter"].contains(combo.name)
            if submits && !composer && !mods.intersection([.command, .control]).isEmpty {
                return .ask("Press the send/submit shortcut in \(app)")
            }
            if submits && returnSends && !mods.contains(.shift) {
                return .ask("Press Return in \(app), which may \(isTerminal ? "run a command" : "send a message")")
            }
            if isTerminal && mods.contains(.control) && ["m", "j", "o"].contains(combo.name) {
                return .ask("Run a command in \(app)")
            }
            if context.appID == "com.apple.mail" && mods.contains([.command, .shift]) && combo.name == "d" {
                return .ask("Send the email in \(app)")
            }
            if isTerminal && mods.contains(.command) && combo.name == "v" {
                return .ask("Paste into \(app), which may run a command")
            }
            if submits, let button = returnPresses(context) {
                return .ask("Press Return, which activates “\(button)” in \(app)")
            }
            if submits && submitsForm && !mods.contains(.shift) {
                return .ask("Press Return in \(app), which may submit a form")
            }
            // In a list, plain Delete bins what is selected. In a box or a draft it rubs out.
            if ["backspace", "delete"].contains(combo.name) && !mods.contains(.command)
                && deleteApps.contains(context.appID) && context.appID != "com.apple.finder"
                && !inTextBox && context.focusedRole != "AXWebArea" {
                return .ask("Delete items in \(app)")
            }
            if (submits || combo.name == "space") && isRisky(context.focusedLabel) {
                return .ask("Activate “\(context.focusedLabel)” in \(app)")
            }
            if mods.contains(.command) && ["backspace", "delete"].contains(combo.name)
                && (mods.contains(.shift) || deleteApps.contains(context.appID)) {
                return .ask("Delete items in \(app)")
            }
        default:
            break
        }
        return .allow
    }
}
