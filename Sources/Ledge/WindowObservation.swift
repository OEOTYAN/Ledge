import Foundation
import ApplicationServices

final class WindowObservation {
    let pid: pid_t
    let application: AXUIElement
    private var observer: AXObserver?
    private var registrations: [(AXUIElement, String)] = []
    var onEvent: ((pid_t, AXUIElement, String) -> Void)?

    init(pid: pid_t) {
        self.pid = pid
        application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        let callback: AXObserverCallback = { _, element, name, context in
            guard let context else { return }
            let owner = Unmanaged<WindowObservation>.fromOpaque(context).takeUnretainedValue()
            owner.onEvent?(owner.pid, element, name as String)
        }
        var result: AXObserver?
        if AXObserverCreate(pid, callback, &result) == .success, let result {
            observer = result
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(result), .commonModes)
        }
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
                     kAXMainWindowChangedNotification, kAXApplicationActivatedNotification,
                     kAXApplicationHiddenNotification, kAXApplicationShownNotification] {
            register(application, name)
        }
    }

    func observe(_ window: AXUIElement) {
        AXUIElementSetMessagingTimeout(window, 0.2)
        for name in [kAXMovedNotification, kAXResizedNotification, kAXWindowMovedNotification,
                     kAXWindowResizedNotification, kAXWindowMiniaturizedNotification,
                     kAXWindowDeminiaturizedNotification, kAXTitleChangedNotification,
                     kAXUIElementDestroyedNotification] {
            register(window, name)
        }
    }

    func forget(_ window: AXUIElement) {
        guard let observer else { return }
        for (element, name) in registrations where CFEqual(element, window) {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
        registrations.removeAll { CFEqual($0.0, window) }
    }

    func stop() {
        onEvent = nil
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        for (element, name) in registrations {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
        registrations.removeAll()
        self.observer = nil
    }

    private func register(_ element: AXUIElement, _ name: String) {
        guard let observer,
              !registrations.contains(where: { $0.1 == name && CFEqual($0.0, element) }) else { return }
        let result = AXObserverAddNotification(observer, element, name as CFString,
                                             Unmanaged.passUnretained(self).toOpaque())
        if result == .success || result == .notificationAlreadyRegistered {
            registrations.append((element, name))
        }
    }
}
