import AppKit
import ApplicationServices

/// Hashable wrapper around `AXUIElement` using `CFHash`/`CFEqual` for cycle
/// detection during accessibility tree walks.
struct AXElementRef: Hashable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    static func == (lhs: AXElementRef, rhs: AXElementRef) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

/// Transfers an `AXUIElement` handle across concurrency boundaries (`AXUIElement`
/// IPC functions are thread-safe).
struct AXElementBox: @unchecked Sendable {
    let element: AXUIElement
}

/// Shared accessibility IPC helpers with consistent messaging timeouts,
/// finite-frame validation, and self-process guards so no caller deadlocks
/// against Key Monster's own UI or hangs for macOS's 6-second default timeout.
enum AXClient {
    static let defaultMessagingTimeout: Float = 0.5

    static func isOwnProcess(_ app: NSRunningApplication) -> Bool {
        app == .current || app.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    static func application(
        _ app: NSRunningApplication, timeout: Float = defaultMessagingTimeout
    ) -> AXUIElement? {
        guard !isOwnProcess(app), app.processIdentifier > 0 else { return nil }
        return application(pid: app.processIdentifier, timeout: timeout)
    }

    static func application(pid: pid_t, timeout: Float = defaultMessagingTimeout) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func systemWide(timeout: Float = defaultMessagingTimeout) -> AXUIElement {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func enableWebAccessibility(for axApp: AXUIElement) {
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    static func copyParameterized(
        _ element: AXUIElement, _ attribute: String, parameter: CFTypeRef
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, attribute as CFString, parameter, &value
        ) == .success else {
            return nil
        }
        return value
    }

    static func element(
        of parent: AXUIElement, attribute: String, timeout: Float = defaultMessagingTimeout
    ) -> AXUIElement? {
        guard let value = copyAttribute(parent, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        let child = (value as! AXUIElement) // swiftlint:disable:this force_cast
        AXUIElementSetMessagingTimeout(child, timeout)
        return child
    }

    static func elements(from value: Any?, timeout: Float = defaultMessagingTimeout) -> [AXUIElement] {
        guard let array = value as? [AnyObject] else { return [] }
        return array.compactMap { item in
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            let child = (item as! AXUIElement) // swiftlint:disable:this force_cast
            AXUIElementSetMessagingTimeout(child, timeout)
            return child
        }
    }

    static func children(
        of parent: AXUIElement,
        attribute: String = kAXChildrenAttribute as String,
        timeout: Float = defaultMessagingTimeout
    ) -> [AXUIElement] {
        elements(from: copyAttribute(parent, attribute), timeout: timeout)
    }

    /// Fetches several attributes in one IPC round trip. Failed attributes come
    /// back as nil entries; a failed call comes back as all-nil.
    static func attributes(of element: AXUIElement, _ names: [String]) -> [Any?] {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element, names as CFArray, AXCopyMultipleAttributeOptions(), &values
        )
        guard error == .success, let array = values as? [AnyObject], array.count == names.count else {
            return [Any?](repeating: nil, count: names.count)
        }
        return array.map { value -> Any? in
            if value is NSNull { return nil }
            if CFGetTypeID(value) == AXValueGetTypeID(),
               AXValueGetType(value as! AXValue) == .axError { // swiftlint:disable:this force_cast
                return nil
            }
            return value
        }
    }

    static func string(of element: AXUIElement, attribute: String) -> String? {
        copyAttribute(element, attribute) as? String
    }

    static func bool(of element: AXUIElement, attribute: String) -> Bool? {
        (copyAttribute(element, attribute) as? NSNumber)?.boolValue
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return error == .success && settable.boolValue
    }

    static func actionNames(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    @discardableResult
    static func perform(_ action: String, on element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, action as CFString)
    }

    static func focusedWindow(
        of app: AXUIElement, timeout: Float = defaultMessagingTimeout
    ) -> AXUIElement? {
        if let focused = element(of: app, attribute: kAXFocusedWindowAttribute as String, timeout: timeout) {
            return focused
        }
        return children(of: app, attribute: kAXWindowsAttribute as String, timeout: timeout).first
    }

    static func validatedFrame(origin: CGPoint, size: CGSize) -> CGRect? {
        guard origin.x.isFinite, origin.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width >= 0, size.height >= 0 else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    static func frame(position: Any?, size: Any?) -> CGRect? {
        guard let position = position as AnyObject?, let size = size as AnyObject?,
              CFGetTypeID(position) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        // swiftlint:disable force_cast
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else {
            return nil
        }
        // swiftlint:enable force_cast
        return validatedFrame(origin: point, size: dimensions)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        let values = attributes(of: element, [kAXPositionAttribute as String, kAXSizeAttribute as String])
        return frame(position: values[0], size: values[1])
    }
}
