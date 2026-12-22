import CoreGraphics
import Foundation

/// Something Claude draws over the screen to teach, in screenshot pixels.
public struct Mark: Equatable {
    public enum Kind: String, CaseIterable { case circle, arrow, box, note }
    public let kind: Kind
    public let points: [CGPoint]
    public let label: String

    public init(kind: Kind, points: [CGPoint], label: String) {
        self.kind = kind
        self.points = points
        self.label = label
    }

    public static func parse(_ input: JSON) throws -> [Mark] {
        guard let list = input["marks"] as? [JSON], !list.isEmpty else { throw ToolError("Needs marks") }
        return try list.map { item in
            guard let kind = (item["kind"] as? String).flatMap(Kind.init),
                  let numbers = item["points"] as? [NSNumber] else {
                throw ToolError("Each mark needs a kind and points")
            }
            let needed = kind == .arrow || kind == .box ? 4 : 2
            guard numbers.count == needed else {
                throw ToolError("A \(kind.rawValue) takes \(needed) numbers")
            }
            let points = stride(from: 0, to: needed, by: 2).map {
                CGPoint(x: numbers[$0].doubleValue, y: numbers[$0 + 1].doubleValue)
            }
            return Mark(kind: kind, points: points, label: item["label"] as? String ?? "")
        }
    }
}

/// Tracks the user using the Mac, ignoring a bumped desk or a brushed trackpad.
public struct Takeover {
    /// How long the user must be still before Claude carries on.
    public static let settle: TimeInterval = 1.5
    private var travelled: Double = 0
    private var lastMove: TimeInterval = -.infinity
    private var lastInput: TimeInterval = -.infinity
    /// The user clicked, typed or scrolled since Claude last looked, so the screen may differ.
    public private(set) var acted = false

    public init() {}

    public func isActive(_ now: TimeInterval) -> Bool { now - lastInput < Self.settle }

    public mutating func mouseMoved(_ distance: Double, at now: TimeInterval) {
        if now - lastMove > 0.4 { travelled = 0 }
        travelled += distance
        lastMove = now
        if travelled > 40 || isActive(now) { lastInput = now }
    }

    public mutating func used(at now: TimeInterval) {
        acted = true
        lastInput = now
    }

    public mutating func looked() { acted = false }

    /// Forgets movement, such as the trip to our own Allow button.
    public mutating func settled() {
        lastInput = -.infinity
        travelled = 0
    }
}
