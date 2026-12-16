import ApplicationServices
import CoreGraphics
import VeilCore

/// One encrypted message found in Slack's accessibility tree.
struct ScannedSecret {
    let token: VeilToken
    /// The AXStaticText nodes that together hold the token's text.
    let elements: [AXUIElement]
    /// The ancestors of those nodes (nearest last), used to check the text is not covered by
    /// a popup (see SlackMonitor's hit test).
    let ancestors: [AXUIElement]
    let frame: CGRect
    /// The visible region of the nearest scroll container, so cards never draw
    /// over the channel header or composer when a message is half scrolled out.
    let clip: CGRect
}

/// Walks a Slack window's accessibility tree and finds Veil tokens.
///
/// Chromium exposes each run of text as an AXStaticText whose AXValue is the
/// exact text, so no OCR is involved. Adjacent static texts under one parent are
/// joined before searching, in case Chromium splits a long token.
struct MessageScanner {
    var maxNodes = 20_000
    var maxDepth = 90
    private static let ancestorsKept = 64

    /// Parts of Slack's window that never hold message text. Not descending
    /// into them more than halves a scan (the channel sidebar alone is an
    /// AXOutline with about half the nodes). The message box (AXTextArea) is
    /// skipped too: a token in it is one being sent, not one to cover.
    private static let skippedRoles: Set<String> = [
        "AXOutline", "AXButton", "AXPopUpButton", "AXRadioButton", "AXCheckBox", "AXMenuButton",
        "AXToolbar", "AXTabGroup", "AXImage", "AXTextArea", "AXTextField", "AXComboBox",
        "AXScrollBar", "AXSlider", "AXLink",
    ]

    func scan(window: AXUIElement, bounds: CGRect) -> [ScannedSecret] {
        guard let root = AX.info(window) else { return [] }
        var budget = maxNodes
        var results: [ScannedSecret] = []
        visit(root, depth: 0, clip: bounds, ancestors: [], budget: &budget, results: &results)
        return results
    }

    private func visit(_ node: AX.NodeInfo, depth: Int, clip parentClip: CGRect, ancestors: [AXUIElement],
                       budget: inout Int, results: inout [ScannedSecret]) {
        guard depth < maxDepth, budget > 0 else { return }

        var clip = parentClip
        if node.role == kAXScrollAreaRole, let f = node.frame, f.width > 1, f.height > 1 {
            clip = clip.intersection(f)
        }
        var path = ancestors
        path.append(node.element)
        if path.count > Self.ancestorsKept { path.removeFirst(path.count - Self.ancestorsKept) }

        var infos: [AX.NodeInfo] = []
        infos.reserveCapacity(node.children.count)
        for child in node.children {
            guard budget > 0 else { break }
            budget -= 1
            if let info = AX.info(child) { infos.append(info) }
        }

        var run: [AX.NodeInfo] = []
        for info in infos {
            if info.role == kAXStaticTextRole || Self.isLineBreak(info) {
                // A multi-line message may come as text pieces with line-break
                // elements between them: keep them in one run.
                run.append(info)
            } else {
                collect(run, clip: clip, ancestors: path, into: &results)
                run.removeAll(keepingCapacity: true)
            }
        }
        collect(run, clip: clip, ancestors: path, into: &results)

        for info in infos where info.role != kAXStaticTextRole && !Self.skippedRoles.contains(info.role) {
            // Skip subtrees that are entirely outside the visible area.
            if let f = info.frame, f.width > 0, f.height > 0, !f.intersects(clip) { continue }
            visit(info, depth: depth + 1, clip: clip, ancestors: path, budget: &budget, results: &results)
        }
    }

    /// A `<br>` as Chromium exposes it: an empty leaf, or one whose value is a
    /// newline. Joining across one is harmless, since tokens are matched
    /// exactly and whitespace inside them is ignored.
    private static func isLineBreak(_ info: AX.NodeInfo) -> Bool {
        guard info.children.isEmpty else { return false }
        if let text = info.text, !text.isEmpty { return text.allSatisfy(\.isNewline) }
        return info.role == kAXGroupRole || info.role == "AXLineBreak"
    }

    private func collect(_ run: [AX.NodeInfo], clip: CGRect, ancestors: [AXUIElement],
                         into results: inout [ScannedSecret]) {
        guard !run.isEmpty else { return }
        let texts = run.map { $0.text ?? "" }
        let joined = texts.joined()
        guard joined.contains("⟦") else { return }
        let tokens = Envelope.findTokens(in: joined)
        guard !tokens.isEmpty else { return }

        var starts: [Int] = []
        var offset = 0
        for text in texts {
            starts.append(offset)
            offset += text.utf16.count
        }

        for token in tokens {
            let lo = token.range.lowerBound.utf16Offset(in: joined)
            let hi = token.range.upperBound.utf16Offset(in: joined)
            var members: [AX.NodeInfo] = []
            for (index, node) in run.enumerated() {
                let start = starts[index]
                let end = start + texts[index].utf16.count
                if start < hi && end > lo { members.append(node) }
            }
            let frames = members.compactMap(\.frame).filter { $0.width > 0 && $0.height > 0 }
            guard let first = frames.first else { continue }
            let frame = frames.dropFirst().reduce(first) { $0.union($1) }
            results.append(ScannedSecret(token: token, elements: members.map(\.element),
                                         ancestors: ancestors, frame: frame, clip: clip))
        }
    }
}
