// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox

/// Registers system-wide hot keys. `CarbonHotkeyRegistrar` in the app; a fake in the tests.
@MainActor
public protocol HotkeyRegistrar: AnyObject {
    /// Called with the id of a registered hot key when it is pressed.
    var onPress: ((UInt32) -> Void)? { get set }
    /// False when the combination cannot be had (macOS or another app holds it).
    func register(_ shortcut: Shortcut, id: UInt32) -> Bool
    func unregister(id: UInt32)
}

/// Carbon RegisterEventHotKey, with one event handler for kEventHotKeyPressed. Needs no Accessibility permission.
@MainActor
public final class CarbonHotkeyRegistrar: HotkeyRegistrar {
    /// "Kape": tells Kappe's hot keys apart from any other in the process.
    static let signature: OSType = 0x4B61_7065

    public var onPress: ((UInt32) -> Void)?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?

    public init() {}

    public func register(_ shortcut: Shortcut, id: UInt32) -> Bool {
        installHandlerIfNeeded()
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(shortcut.carbonKeyCode), UInt32(shortcut.carbonModifiers),
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    public func unregister(id: UInt32) {
        guard let ref = refs.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(ref)
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), hotKeyHandler, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    fileprivate func pressed(_ event: EventRef?) -> OSStatus {
        guard let event else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, id.signature == Self.signature, refs[id.id] != nil else { return OSStatus(eventNotHandledErr) }
        onPress?(id.id)
        return noErr
    }
}

/// The C callback. Carbon delivers hot key events on the main thread.
private func hotKeyHandler(_: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let userData, Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
    let registrar = Unmanaged<CarbonHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
    nonisolated(unsafe) let event = event
    return MainActor.assumeIsolated { registrar.pressed(event) }
}

/// While a menu tracks (a context menu, a pop-up), Carbon hot keys do not arrive. Kappe then takes the key
/// presses straight from the event queue in the menu's run loop mode and from AppKit, and matches them itself.
@MainActor
final class MenuTrackingKeys {
    /// True: the key press was a Kappe shortcut and is used up.
    var onKeyDown: ((_ keyCode: Int, _ modifiers: NSEvent.ModifierFlags, _ isRepeat: Bool) -> Bool)?
    /// The menu opened (true) or closed (false).
    var onTrackingChanged: ((Bool) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var runLoopObserver: CFRunLoopObserver?
    private var monitor: Any?

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.began() }
        })
        observers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        })
    }

    private func began() {
        guard runLoopObserver == nil else { return }
        onTrackingChanged?(true)
        // Peek the head of the queue and take only key-downs, so the menu's flood of mouse moves stays untouched.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeSources.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated {
                var unused: [NSEvent] = []
                while let head = NSApp.nextEvent(matching: .any, until: nil, inMode: .eventTracking, dequeue: false),
                      head.type == .keyDown,
                      let event = NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .eventTracking, dequeue: true) {
                    if self?.handle(event) != true { unused.append(event) }
                }
                for event in unused.reversed() { NSApp.postEvent(event, atStart: true) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
        runLoopObserver = observer
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = Int(event.keyCode), flags = event.modifierFlags, isRepeat = event.isARepeat
            let used = MainActor.assumeIsolated { self?.onKeyDown?(code, flags, isRepeat) ?? false }
            return used ? nil : event
        }
    }

    private func ended() {
        if let runLoopObserver { CFRunLoopObserverInvalidate(runLoopObserver) }
        runLoopObserver = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onTrackingChanged?(false)
    }

    private func handle(_ event: NSEvent) -> Bool {
        onKeyDown?(Int(event.keyCode), event.modifierFlags, event.isARepeat) ?? false
    }
}
