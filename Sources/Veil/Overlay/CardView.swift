import AppKit

/// Draws one decrypted message on top of its ciphertext. Opaque, so none of
/// the ciphertext shows through.
final class CardView: NSView {
    var content: CardContent = .failed {
        didSet { if content != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private static let background = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.13, green: 0.16, blue: 0.20, alpha: 1)
            : NSColor(srgbRed: 0.95, green: 0.97, blue: 1.0, alpha: 1)
    }
    private static let accent = NSColor.systemGreen
    private static let warning = NSColor.systemOrange

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        Self.background.setFill()
        path.fill()

        let barColor: NSColor
        let text: NSAttributedString
        switch content {
        case .plaintext(let plain):
            barColor = Self.accent
            text = Self.styled("🔒 " + plain, color: .labelColor, italic: false)
        case .missingKey(let keyID):
            barColor = Self.warning
            text = Self.styled("🔒 Encrypted message: you don't have key \(keyID)", color: .secondaryLabelColor, italic: true)
        case .failed:
            barColor = .systemRed
            text = Self.styled("⚠️ Couldn't decrypt this message (damaged or altered)", color: .secondaryLabelColor, italic: true)
        }

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        barColor.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height).fill()
        NSGraphicsContext.restoreGraphicsState()

        let textRect = rect.insetBy(dx: 8, dy: 1).offsetBy(dx: 2, dy: 0)
        Self.fit(text, in: textRect.size).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static func styled(_ string: String, color: NSColor, italic: Bool, size: CGFloat = 15) -> NSAttributedString {
        var font = NSFont.systemFont(ofSize: size)
        if italic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ])
    }

    /// The ciphertext is always longer than the plaintext, so text normally
    /// fits at Slack's 15 pt. Shrink if a many-line plaintext does not.
    private static func fit(_ text: NSAttributedString, in size: CGSize) -> NSAttributedString {
        var candidate = text
        for pointSize in stride(from: CGFloat(15), through: 10, by: -1) {
            let mutable = NSMutableAttributedString(attributedString: text)
            mutable.enumerateAttribute(.font, in: NSRange(location: 0, length: mutable.length)) { value, range, _ in
                if let font = value as? NSFont {
                    mutable.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: pointSize) ?? font, range: range)
                }
            }
            candidate = mutable
            let needed = mutable.boundingRect(with: CGSize(width: size.width, height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin])
            if needed.height <= size.height + 1 { break }
        }
        return candidate
    }
}
