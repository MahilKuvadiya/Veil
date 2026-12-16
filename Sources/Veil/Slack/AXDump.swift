import ApplicationServices
import Foundation

/// Writes the *shape* of Slack's accessibility tree to a text file, for
/// tuning the scanner when Slack changes. Message text is redacted: only its
/// length and whether it holds a Veil token are recorded. The window title
/// (which names the channel) is kept, because the channel detector reads it.
enum AXDump {
    static func dump(slack: SlackApp, maxNodes: Int = 25_000) -> String {
        var lines: [String] = []
        lines.append("Veil accessibility dump, \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("Slack pid \(slack.pid), version \(slack.runningApp.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "?")")
        guard let window = slack.focusedWindow() else {
            lines.append("No focused Slack window.")
            return lines.joined(separator: "\n")
        }
        lines.append("Window title: \(window.title ?? "<none>")")
        if let focused = slack.element.element(kAXFocusedUIElementAttribute) {
            lines.append("Focused element role: \(focused.role ?? "?")")
        }
        lines.append("")

        var budget = maxNodes
        func walk(_ element: AXUIElement, depth: Int) {
            guard budget > 0, depth < 120 else { return }
            budget -= 1
            guard let info = AX.info(element) else { return }
            var parts = [String(repeating: "  ", count: depth) + info.role]
            if let subrole = element.string(kAXSubroleAttribute) { parts.append("sub=\(subrole)") }
            if let classes = element.rawValue("AXDOMClassList") as? [String], !classes.isEmpty {
                parts.append("class=\(classes.prefix(4).joined(separator: "."))")
            }
            if let f = info.frame {
                parts.append("frame=(\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)))")
            }
            if let text = info.text, !text.isEmpty {
                parts.append(text.contains("⟦SV1|") ? "text=[VEIL TOKEN, \(text.count) chars]" : "text=[\(text.count) chars]")
            }
            if let description = element.string(kAXDescriptionAttribute), !description.isEmpty {
                parts.append("desc=[\(description.count) chars]")
            }
            if !info.children.isEmpty { parts.append("children=\(info.children.count)") }
            lines.append(parts.joined(separator: " "))
            for child in info.children { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        if budget <= 0 { lines.append("… stopped after \(maxNodes) nodes") }
        return lines.joined(separator: "\n")
    }
}
