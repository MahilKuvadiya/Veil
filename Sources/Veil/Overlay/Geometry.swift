import AppKit

enum Geometry {
    /// Converts a rect in global AX/CG coordinates (top-left origin of the
    /// primary screen, y down) to Cocoa screen coordinates (bottom-left, y up).
    @MainActor
    static func cocoaRect(fromAX rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A view whose coordinates match AX (origin top-left), which keeps the card
/// layout maths simple.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
