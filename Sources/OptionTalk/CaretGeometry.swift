import AppKit
import ApplicationServices
import Carbon

enum CaretGeometry {
    struct Bounds {
        let caret: CGRect?
        let field: CGRect?
    }

    static let budget: DispatchTimeInterval = .milliseconds(45)
    private static let queue = DispatchQueue(label: "Blaaa.caretGeometry", qos: .userInitiated)

    @MainActor static func lookup(_ apply: @escaping @MainActor (Bounds?) -> Void) {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else {
            apply(nil)
            return
        }
        let deadline = DispatchTime.now() + budget
        queue.async {
            let bounds = readBounds(pid: pid, deadline: deadline)
            DispatchQueue.main.async {
                guard DispatchTime.now() < deadline, !IsSecureEventInputEnabled(),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let bounds, let primary = NSScreen.screens.first else {
                    apply(nil)
                    return
                }
                apply(Bounds(caret: bounds.caret.map { appKitBounds($0, primaryTop: primary.frame.maxY) },
                             field: bounds.field.map { appKitBounds($0, primaryTop: primary.frame.maxY) }))
            }
        }
    }

    static func appKitBounds(_ axBounds: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: axBounds.minX, y: primaryTop - axBounds.maxY, width: axBounds.width, height: axBounds.height)
    }

    private static func readBounds(pid: pid_t, deadline: DispatchTime) -> Bounds? {
        func setTimeout(_ element: AXUIElement) -> Bool {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { return false }
            let remaining = Float(deadline.uptimeNanoseconds - now) / 1_000_000_000
            return AXUIElementSetMessagingTimeout(element, min(remaining, 0.01)) == .success
        }

        let app = AXUIElementCreateApplication(pid)
        guard setTimeout(app), let field = child(app, kAXFocusedUIElementAttribute),
              setTimeout(field) else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid,
              let metadata = attributes(field, [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent",
                                                 kAXEnabledAttribute, "AXEditable", kAXParentAttribute]),
              let role = metadata[0] as? String, !isProtected(metadata),
              (metadata[3] as? Bool) != false else { return nil }

        var parent = element(metadata[5])
        for _ in 0..<12 {
            guard let node = parent else { break }
            guard setTimeout(node), let traits = attributes(node, [kAXRoleAttribute, kAXSubroleAttribute,
                                                                    "AXProtectedContent", kAXParentAttribute]),
                  !isProtected(traits) else { return nil }
            if traits[0] as? String == kAXWindowRole { parent = nil; break }
            parent = element(traits[3])
        }
        guard parent == nil else { return nil }

        if metadata[4] as? Bool != true {
            guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return nil }
            let writable = [kAXValueAttribute, kAXSelectedTextAttribute].contains { attribute in
                guard setTimeout(field) else { return false }
                var writable = DarwinBoolean(false)
                return AXUIElementIsAttributeSettable(field, attribute as CFString, &writable) == .success && writable.boolValue
            }
            guard writable else { return nil }
        }

        guard !IsSecureEventInputEnabled(), setTimeout(field),
              let geometry = attributes(field, [kAXPositionAttribute, kAXSizeAttribute, kAXSelectedTextRangeAttribute])
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        let fieldBounds = read(geometry[0], .cgPoint, into: &point) && read(geometry[1], .cgSize, into: &size)
            ? CGRect(origin: point, size: size) : nil

        var range = CFRange()
        var caretBounds: CGRect?
        if read(geometry[2], .cfRange, into: &range), range.location >= 0, range.length == 0,
           let parameter = AXValueCreate(.cfRange, &range), setTimeout(field) {
            var raw: CFTypeRef?
            var bounds = CGRect.zero
            if AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                           parameter, &raw) == .success,
               read(raw, .cgRect, into: &bounds), valid(bounds, allowsZeroWidth: true) {
                caretBounds = bounds
            }
        }
        guard setTimeout(app), let focused = child(app, kAXFocusedUIElementAttribute),
              CFEqual(focused, field) else { return nil }
        return Bounds(caret: caretBounds, field: fieldBounds.flatMap { valid($0, allowsZeroWidth: false) ? $0 : nil })
    }

    private static func valid(_ bounds: CGRect, allowsZeroWidth: Bool) -> Bool {
        bounds.origin.x.isFinite && bounds.origin.y.isFinite && bounds.size.width.isFinite && bounds.size.height.isFinite
            && bounds.size.width >= (allowsZeroWidth ? 0 : 1) && bounds.size.height >= 1
    }

    private static func isProtected(_ attributes: [AnyObject]) -> Bool {
        if (attributes[2] as? Bool) == true { return true }
        return attributes.prefix(2).compactMap { $0 as? String }.contains {
            $0.localizedCaseInsensitiveContains("secure") || $0.localizedCaseInsensitiveContains("password")
        }
    }

    private static func attributes(_ element: AXUIElement, _ names: [String]) -> [AnyObject]? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == names.count else { return nil }
        return values
    }

    private static func child(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, name as CFString, &raw) == .success else { return nil }
        return element(raw)
    }

    private static func element(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func read<T>(_ raw: CFTypeRef?, _ type: AXValueType, into value: inout T) -> Bool {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        return withUnsafeMutablePointer(to: &value) { AXValueGetValue(raw as! AXValue, type, $0) }
    }
}
