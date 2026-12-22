import AppKit

/// The menu bar icon. It keeps its waves while listening: a bare microphone there reads as the one
/// macOS shows, and clicking that one doesn't open our menu.
enum StatusIcon {
    static func image(listening: Bool) -> NSImage {
        let symbols = (listening ? ["water.waves", "mic.fill"] : ["water.waves"])
            .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        let gap: CGFloat = 2
        let size = NSSize(width: symbols.reduce(-gap) { $0 + $1.size.width + gap },
                          height: symbols.map(\.size.height).max() ?? 0)
        let image = NSImage(size: size, flipped: false) { bounds in
            var x: CGFloat = 0
            for symbol in symbols {
                symbol.draw(in: NSRect(origin: NSPoint(x: x, y: (bounds.height - symbol.size.height) / 2),
                                       size: symbol.size))
                x += symbol.size.width + gap
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Claudedive"
        return image
    }
}
