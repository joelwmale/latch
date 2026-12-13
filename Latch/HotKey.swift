import Carbon
import Foundation

/// A system-wide shortcut via RegisterEventHotKey: public API, and no Accessibility
/// permission needed. The handler receives the key event's timestamp (systemUptime).
final class HotKey {
    private static var handlers: [UInt32: (TimeInterval) -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var eventHandler: EventHandlerRef?
    private static let signature: OSType = 0x4C54_4348 // "LTCH"

    private var ref: EventHotKeyRef?
    private let id: UInt32

    /// Fails when the combination is reserved or taken by another app.
    init?(_ shortcut: Shortcut, handler: @escaping (TimeInterval) -> Void) {
        Self.installEventHandler()
        id = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        self.ref = ref
        Self.handlers[id] = handler
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.handlers[id] = nil
    }

    private static func installEventHandler() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, let handler = HotKey.handlers[hotKeyID.id] else { return OSStatus(eventNotHandledErr) }
            handler(GetEventTime(event))
            return noErr
        }, 1, &spec, nil, &eventHandler)
    }
}
