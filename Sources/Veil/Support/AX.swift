import ApplicationServices
import CoreGraphics
import Foundation

/// Thin, typed wrappers over the C Accessibility API. Every call is an IPC
/// round trip to the target app, so callers batch where they can.
extension AXUIElement {
    func rawValue(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? {
        rawValue(attribute) as? String
    }

    func bool(_ attribute: String) -> Bool? {
        guard let v = rawValue(attribute) else { return nil }
        if CFGetTypeID(v) == CFBooleanGetTypeID() { return CFBooleanGetValue((v as! CFBoolean)) }
        return (v as? NSNumber)?.boolValue
    }

    func element(_ attribute: String) -> AXUIElement? {
        AX.asElement(rawValue(attribute))
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        guard let v = rawValue(attribute) else { return [] }
        return (v as? [AnyObject])?.compactMap { AX.asElement($0) } ?? []
    }

    var role: String? { string(kAXRoleAttribute) }
    var title: String? { string(kAXTitleAttribute) }
    var children: [AXUIElement] { elements(kAXChildrenAttribute) }
    var parent: AXUIElement? { element(kAXParentAttribute) }

    /// Frame in global "AX" coordinates: origin at the top-left of the primary
    /// screen, y growing downwards.
    var frame: CGRect? {
        var values: CFArray?
        let attrs = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(self, attrs, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = AX.array(values), list.count == 2,
              let origin = AX.asPoint(list[0]), let size = AX.asSize(list[1])
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }

    func isSame(as other: AXUIElement) -> Bool { CFEqual(self, other) }
}

enum AX {
    static func array(_ value: CFArray?) -> [AnyObject]? {
        guard let value else { return nil }
        return (value as NSArray) as [AnyObject]
    }

    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func asElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func asPoint(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
    }

    static func asSize(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }

    /// One batched fetch of the attributes the scanner needs from a node.
    struct NodeInfo {
        let element: AXUIElement
        let role: String
        let text: String?
        let frame: CGRect?
        let children: [AXUIElement]
    }

    private static let nodeAttributes = [
        kAXRoleAttribute, kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ] as CFArray

    static func info(_ element: AXUIElement) -> NodeInfo? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, nodeAttributes, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = array(values), list.count == 5
        else { return nil }
        let role = (list[0] as? String) ?? ""
        let text = list[1] as? String
        var frame: CGRect?
        if let origin = asPoint(list[2]), let size = asSize(list[3]) { frame = CGRect(origin: origin, size: size) }
        let children = (list[4] as? [AnyObject])?.compactMap { asElement($0) } ?? []
        return NodeInfo(element: element, role: role, text: text, frame: frame, children: children)
    }

    /// The deepest element of `app` at a global AX point.
    static func element(in app: AXUIElement, at point: CGPoint) -> AXUIElement? {
        var result: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &result) == .success else { return nil }
        return result
    }
}
