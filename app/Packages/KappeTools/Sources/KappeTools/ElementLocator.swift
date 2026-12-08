// SPDX-License-Identifier: GPL-3.0-or-later

import ApplicationServices
import CoreGraphics
import Foundation

/// Reads the UI elements under a point with the Accessibility API, read only: it never clicks, focuses
/// or changes anything in other apps. Lookups run on a private queue with a 50 ms messaging timeout;
/// errors and slow apps give no levels. Results are cached per point.
///
/// Kappe's overlay covers the screen, so a hit test on the system-wide element would find Kappe itself.
/// The app is found from the window list instead (front to back, Kappe's windows left out) and the hit
/// test runs on that app's element.
public final class ElementLocator: @unchecked Sendable {
    public static let timeout: Float = 0.05

    private struct WindowInfo {
        let pid: pid_t
        let bounds: CGRect
    }

    private let queue = DispatchQueue(label: "pro.kappe.elements", qos: .userInitiated)
    private let excludedPID: pid_t
    private var windows: [WindowInfo]?
    private var cache: [PixelPoint: [ElementLevel]] = [:]

    public init(excludingPID: pid_t) {
        excludedPID = excludingPID
    }

    /// Whether Kappe may use the Accessibility API.
    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// The snap levels at a global point (top-left origin), smallest first.
    public func levels(at point: CGPoint) async -> [ElementLevel] {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.lookup(point)) }
        }
    }

    private func lookup(_ point: CGPoint) -> [ElementLevel] {
        let key = PixelPoint(x: Int(point.x.rounded(.down)), y: Int(point.y.rounded(.down)))
        if let hit = cache[key] { return hit }
        let result = Self.isTrusted ? read(point) : []
        if cache.count > 4000 { cache.removeAll() }
        cache[key] = result
        return result
    }

    private func windowList() -> [WindowInfo] {
        if let windows { return windows }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]]) ?? []
        let screenSaver = Int(CGWindowLevelForKey(.screenSaverWindow))
        let found = list.compactMap { info -> WindowInfo? in
            guard let pid = info[kCGWindowOwnerPID] as? pid_t, pid != excludedPID,
                  let layer = info[kCGWindowLayer] as? Int, layer < screenSaver,
                  (info[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.width > 0, bounds.height > 0 else { return nil }
            return WindowInfo(pid: pid, bounds: bounds)
        }
        windows = found
        return found
    }

    private func read(_ point: CGPoint) -> [ElementLevel] {
        guard let window = windowList().first(where: { $0.bounds.contains(point) }) else { return [] }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, var element = hit else {
            return []
        }
        var chain: [ElementLevel] = []
        var windowFrame: CGRect?
        for _ in 0..<40 {
            AXUIElementSetMessagingTimeout(element, Self.timeout)
            let role = string(element, kAXRoleAttribute)
            if role == kAXApplicationRole { break }
            if let frame = frame(of: element) {
                let label = SnapLevels.label(title: string(element, kAXTitleAttribute),
                                             roleDescription: string(element, kAXRoleDescriptionAttribute), role: role)
                chain.append(ElementLevel(frame: frame, label: label))
                if role == kAXWindowRole {
                    windowFrame = frame
                    break
                }
            }
            guard let parent: AXUIElement = value(element, kAXParentAttribute) else { break }
            element = parent
        }
        return SnapLevels.stack(chain, window: windowFrame ?? window.bounds)
    }

    private func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw as? T
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? { value(element, attribute) }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let position: AXValue = value(element, kAXPositionAttribute),
              let size: AXValue = value(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}
