import CoreGraphics
import Foundation

public typealias JSON = [String: Any]

public struct ToolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct Modifiers: OptionSet, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1)
    public static let control = Modifiers(rawValue: 2)
    public static let option = Modifiers(rawValue: 4)
    public static let command = Modifiers(rawValue: 8)

    static func named(_ name: String) -> Modifiers? {
        switch name.lowercased() {
        case "shift": return .shift
        case "ctrl", "control": return .control
        case "alt", "option", "opt": return .option
        case "super", "cmd", "command", "meta", "win": return .command
        default: return nil
        }
    }
}

public struct KeyCombo: Equatable {
    public var modifiers: Modifiers
    /// macOS virtual key code, US layout. Nil for a bare modifier.
    public var code: UInt16?
    /// Canonical lowercase key name, used by the safety rules.
    public var name: String

    public init(modifiers: Modifiers, code: UInt16?, name: String) {
        self.modifiers = modifiers
        self.code = code
        self.name = name
    }

    private static let named: [String: UInt16] = [
        "return": 36, "enter": 36, "kp_enter": 76, "tab": 48, "space": 49, "backspace": 51,
        "escape": 53, "esc": 53, "delete": 117, "home": 115, "end": 119, "page_up": 116,
        "pageup": 116, "prior": 116, "page_down": 121, "pagedown": 121, "next": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
        "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]
    private static let aliases: [String: String] = [
        "minus": "-", "equal": "=", "comma": ",", "period": ".", "slash": "/", "backslash": "\\",
        "semicolon": ";", "apostrophe": "'", "grave": "`", "bracketleft": "[",
        "bracketright": "]", "arrowleft": "left", "arrowright": "right", "arrowup": "up",
        "arrowdown": "down", "arrow_left": "left", "arrow_right": "right", "arrow_up": "up",
        "arrow_down": "down",
    ]

    public static func parse(_ text: String) throws -> KeyCombo {
        var parts = text.split(separator: "+", omittingEmptySubsequences: true).map(String.init)
        // "cmd++" and "+" mean the plus key itself.
        if text == "+" || text.hasSuffix("++") { parts.append("plus") }
        guard let last = parts.popLast() else { throw ToolError("Empty key") }
        var modifiers: Modifiers = []
        for part in parts {
            guard let m = Modifiers.named(part) else { throw ToolError("Unknown modifier: \(part)") }
            modifiers.insert(m)
        }
        if let m = Modifiers.named(last) {
            return KeyCombo(modifiers: modifiers.union(m), code: nil, name: "")
        }
        var name = last.lowercased()
        name = aliases[name] ?? name
        if name == "plus" || name == "+" {
            return KeyCombo(modifiers: modifiers.union(.shift), code: 24, name: "=")
        }
        guard let code = named[name] else { throw ToolError("Unknown key: \(last)") }
        if name == "enter" { name = "return" }
        return KeyCombo(modifiers: modifiers, code: code, name: name)
    }
}

public enum MouseButton: Equatable { case left, right, middle }
public enum ScrollDirection: String { case up, down, left, right }

/// One member of the computer toolset. Points are in screenshot pixels.
public enum Action: Equatable {
    case screenshot
    case zoom(CGRect)
    case click(MouseButton, count: Int, at: CGPoint?, Modifiers)
    case drag(from: CGPoint, to: CGPoint, Modifiers)
    case move(CGPoint)
    case mouseDown, mouseUp
    case cursorPosition
    case scroll(ScrollDirection, amount: Int, at: CGPoint?, Modifiers)
    case type(String)
    case key(KeyCombo, repeats: Int)
    case holdKey(KeyCombo, seconds: Double)
    case wait(seconds: Double)

    public static func parse(name: String, input: JSON) throws -> Action {
        func numbers(_ key: String, _ count: Int) throws -> [Double]? {
            guard let raw = input[key] else { return nil }
            guard let list = raw as? [NSNumber], list.count == count else {
                throw ToolError("\(key) must be \(count) numbers")
            }
            return list.map(\.doubleValue)
        }
        func point(_ key: String = "coordinate") throws -> CGPoint? {
            try numbers(key, 2).map { CGPoint(x: $0[0], y: $0[1]) }
        }
        func required(_ key: String = "coordinate") throws -> CGPoint {
            guard let p = try point(key) else { throw ToolError("Missing \(key)") }
            return p
        }
        func string(_ key: String) throws -> String {
            guard let s = input[key] as? String else { throw ToolError("Missing \(key)") }
            return s
        }
        func seconds() throws -> Double {
            guard let d = input["duration"] as? NSNumber else { throw ToolError("Missing duration") }
            return min(max(d.doubleValue, 0), 300)
        }
        func modifiers() throws -> Modifiers {
            guard let text = input["text"] as? String, !text.isEmpty else { return [] }
            return try text.split(separator: "+").reduce(into: Modifiers()) { set, part in
                guard let m = Modifiers.named(String(part)) else {
                    throw ToolError("Unknown modifier: \(part)")
                }
                set.insert(m)
            }
        }
        func click(_ button: MouseButton, _ count: Int) throws -> Action {
            .click(button, count: count, at: try point(), try modifiers())
        }

        switch name {
        case "screenshot": return .screenshot
        case "zoom":
            guard let r = try numbers("region", 4), r[2] > r[0], r[3] > r[1] else {
                throw ToolError("region must be [x0, y0, x1, y1] with x1 > x0 and y1 > y0")
            }
            return .zoom(CGRect(x: r[0], y: r[1], width: r[2] - r[0], height: r[3] - r[1]))
        case "left_click": return try click(.left, 1)
        case "right_click": return try click(.right, 1)
        case "middle_click": return try click(.middle, 1)
        case "double_click": return try click(.left, 2)
        case "triple_click": return try click(.left, 3)
        case "left_click_drag":
            return .drag(from: try required("start_coordinate"), to: try required(), try modifiers())
        case "mouse_move": return .move(try required())
        case "left_mouse_down": return .mouseDown
        case "left_mouse_up": return .mouseUp
        case "cursor_position": return .cursorPosition
        case "scroll":
            guard let direction = ScrollDirection(rawValue: try string("scroll_direction")) else {
                throw ToolError("Unknown scroll_direction")
            }
            let amount = (input["scroll_amount"] as? NSNumber)?.intValue ?? 3
            return .scroll(direction, amount: min(max(amount, 0), 100), at: try point(), try modifiers())
        case "type": return .type(try string("text"))
        case "key":
            let repeats = (input["repeat"] as? NSNumber)?.intValue ?? 1
            return .key(try KeyCombo.parse(try string("text")), repeats: min(max(repeats, 1), 100))
        case "hold_key":
            return .holdKey(try KeyCombo.parse(try string("text")), seconds: try seconds())
        case "wait": return .wait(seconds: try seconds())
        default: throw ToolError("Unknown action: \(name)")
        }
    }
}

/// Maps between screenshot pixels and global display points.
public struct ScreenMap: Equatable {
    public let display: CGRect
    public let image: CGSize

    /// Largest size within the bounds that keeps the display's aspect ratio. Never upscales.
    public static func fit(_ size: CGSize, within bounds: CGSize = CGSize(width: 1920, height: 1080)) -> CGSize {
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    public init(display: CGRect, image: CGSize) {
        self.display = display
        self.image = image
    }

    public func toScreen(_ p: CGPoint) -> CGPoint {
        let x = display.minX + p.x * display.width / image.width
        let y = display.minY + p.y * display.height / image.height
        return CGPoint(x: min(max(x, display.minX), display.maxX - 1),
                       y: min(max(y, display.minY), display.maxY - 1))
    }

    public func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: ((p.x - display.minX) * image.width / display.width).rounded(),
                y: ((p.y - display.minY) * image.height / display.height).rounded())
    }
}
