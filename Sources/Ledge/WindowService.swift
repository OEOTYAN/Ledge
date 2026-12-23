import AppKit
import ApplicationServices
import OSLog
import QuartzCore
import LedgeCore

private final class ObservedWindow {
    let id: UInt64
    let element: AXUIElement
    let application: AXUIElement
    var info: ApplicationInfo
    var windowID: CGWindowID?
    var hasAuthoritativeWindowID = false
    var frame: CGRect
    var title = ""
    var subrole = ""
    var minimized = false
    var fullScreen = false
    var main = false
    var activatingUntil: CFTimeInterval = 0
    var lastVisibleFrameClamp: CFTimeInterval = 0
    var failedVisibleFrameClamp = false
    var closeButton: AXUIElement?
    var minimizeButton: AXUIElement?
    var zoomButton: AXUIElement?
    var canResize = false
    var canMove = false
    var session = WindowSession()
    var nativeZoomAction: String?
    var activeOperation: FrameOperation?

    init(id: UInt64, element: AXUIElement, application: AXUIElement, info: ApplicationInfo, frame: CGRect) {
        self.id = id
        self.element = element
        self.application = application
        self.info = info
        self.frame = frame
    }
}

private final class FrameOperation {
    let token: WindowOperation
    let bounds: CGRect
    let started = CACurrentMediaTime()
    var enhancedUIWasEnabled = false
    var nativeAction: String?
    var correctionCount = 0
    var completion: DispatchWorkItem?

    init(token: WindowOperation, bounds: CGRect) {
        self.token = token
        self.bounds = bounds
    }
}

private final class WindowDrag {
    let windowID: UInt64
    let initialFrame: CGRect
    let mouseDown: CGPoint
    let managed: Bool
    var cursor: CGPoint
    var started = false
    var changed = false
    var resizedDuringDrag = false
    var unchangedReadCount = 0
    var grabOffset: CGPoint?
    var expectedRestoredSize: CGSize?
    var sizeRetryCount = 0
    var lastSizeRetryTime: CFTimeInterval = 0
    var enhancedUIWasEnabled = false
    var sizeSamples: [CGSize] = []
    var restoreCount = 0
    var snapTarget: WindowSnapTarget?

    init(windowID: UInt64, initialFrame: CGRect, mouseDown: CGPoint, managed: Bool) {
        self.windowID = windowID
        self.initialFrame = initialFrame
        self.mouseDown = mouseDown
        self.managed = managed
        cursor = mouseDown
        sizeSamples = [initialFrame.size]
    }

    func recordSize(_ size: CGSize) {
        if let previous = sizeSamples.last,
           abs(previous.width - size.width) <= 3, abs(previous.height - size.height) <= 3 { return }
        if sizeSamples.count < 32 { sizeSamples.append(size) }
    }
}

final class WindowService {
    private static let appBundleID = Bundle.main.bundleIdentifier ?? TaskbarConfiguration.appBundleID
    private let queue = DispatchQueue(label: "\(appBundleID).windows", qos: .userInitiated)
    private let logger = Logger(subsystem: appBundleID, category: "Windowing")
    private var environment = WindowEnvironment(displays: [], applications: [], assistiveTechnologyEnabled: false, frontmostPID: nil)
    private var taskbarConfig: TaskbarConfiguration
    private var observations: [pid_t: WindowObservation] = [:]
    private var windows: [UInt64: ObservedWindow] = [:]
    private var stack: [WindowStackEntry] = []
    private var nextWindowID: UInt64 = 0
    private var reconcileWork: DispatchWorkItem?
    private var titleRefreshWork: DispatchWorkItem?
    private var pendingTitleWindows = Set<UInt64>()
    private var pendingPIDs = Set<pid_t>()
    private var dirtyWindows = Set<UInt64>()
    private var lastMissingProbe: [pid_t: CFTimeInterval] = [:]
    private var cachedUsableFrames: [UInt32: CGRect] = [:]
    private var cachedTaskbarFrames: [UInt32: CGRect] = [:]
    private var cachedBadges: [String: String] = [:]
    private var lastBadgeRefresh: CFTimeInterval = 0
    private var focusedWindowID: UInt64?
    private var desktopMinimizedIDs: [UInt64] = []
    private var lastPublished: ServiceSnapshot?
    private var hitVisibility: [UInt64: Bool] = [:]
    private var lastEnumeration: [pid_t: CFTimeInterval] = [:]
    private var drag: WindowDrag?
    private var dragTimer: DispatchSourceTimer?
    private var dragging: Bool { drag?.started == true }
    private var lastDragFrameRead: CFTimeInterval = 0
    private var lastApplicationRefresh: CFTimeInterval = 0
    private var running = false
    private var eventCount = 0
    private var enumerationCount = 0
    private var stackReadCount = 0
    private var trackedFrameReadCount = 0
    private var mouseDownCount = 0
    private var mouseDraggedCount = 0
    private var lastMouseDown: [String: Any] = [:]
    private var lastDrag: [String: Any] = [:]
    private var inputReady = false
    private var maxEnumerationMilliseconds = 0.0
    private var actionCount = 0
    private var lastAction: [String: Any] = [:]
    private var lastDiagnosticsWrite: CFTimeInterval = 0
    private let diagnosticsURL: URL?
    var onSnapshot: ((ServiceSnapshot) -> Void)?
    var onDragFrame: ((UInt64, CGRect, WindowSnapTarget?) -> Void)?
    var onActionResult: ((UInt64, Bool) -> Void)?

    init(diagnosticsURL: URL?, taskbarConfiguration: TaskbarConfiguration = TaskbarConfiguration()) {
        self.diagnosticsURL = diagnosticsURL
        self.taskbarConfig = taskbarConfiguration
    }

    func updateTaskbarConfiguration(_ configuration: TaskbarConfiguration) {
        queue.async {
            guard self.taskbarConfig != configuration else { return }
            self.taskbarConfig = configuration
            guard self.running else { return }
            self.readStack()
            self.refreshBadges(force: configuration.showAppBadges)
            self.publish()
        }
    }

    func start(environment: WindowEnvironment) {
        queue.async {
            self.running = true
            self.environment = self.withApplications(environment, refresh: true)
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2)
            self.reconcile(force: true)
        }
    }

    func update(environment: WindowEnvironment, force: Bool = false, changedPID: pid_t? = nil) {
        queue.async {
            guard self.running else { return }
            let oldInfo = Dictionary(
                self.environment.applications.map { ($0.pid, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            self.environment = self.withApplications(environment, refresh: changedPID != nil || force)
            if let changedPID, changedPID > 0 { self.pendingPIDs.insert(changedPID) }
            for window in self.windows.values {
                if let info = self.environment.applications.first(where: { $0.pid == window.info.pid }) {
                    if info.hidden, oldInfo[info.pid]?.hidden != true { self.cancel(window) }
                    window.info = info
                }
            }
            self.reconcile(force: force)
        }
    }

    func requestStackRefresh() {
        queue.async { self.scheduleReconcile() }
    }

    func requestApplicationRefresh(bundleID: String? = nil) {
        queue.async {
            guard self.running else { return }
            self.environment = self.withApplications(self.environment, refresh: true)
            if let bundleID {
                let key = bundleID.lowercased()
                for app in self.environment.applications where app.bundleID.lowercased() == key {
                    self.pendingPIDs.insert(app.pid)
                }
            }
            self.reconcile(force: false)
        }
    }

    func inputObservationReady(_ ready: Bool) {
        queue.async {
            self.inputReady = ready
            self.logger.info("Mouse observation ready=\(ready)")
            self.publish()
        }
    }

    func mouseDown(at point: CGPoint, eventWindowID: CGWindowID? = nil,
                   managedWindowID: UInt64? = nil) {
        queue.async {
            guard self.running else { return }
            if let eventWindowID, AXAccess.isOwnProcessWindow(windowID: eventWindowID) {
                self.endDrag()
                return
            }
            self.mouseDownCount += 1
            self.readStack()
            var window = managedWindowID.flatMap { self.windows[$0] }
                ?? eventWindowID.flatMap { id in self.windows.values.first { $0.windowID == id } }
            if window == nil {
                let hit = AXAccess.hitWindow(at: point)
                window = self.windows.values.first { $0.info.pid == hit?.pid && $0.windowID == hit?.window }
            }
            self.lastMouseDown = ["x": point.x, "y": point.y, "eventWindowID": eventWindowID ?? 0,
                                  "resolvedWindowID": window?.windowID ?? 0, "window": window?.id ?? 0,
                                  "managed": managedWindowID != nil]
            guard let window else {
                self.endDrag()
                self.publish()
                return
            }
            self.endDrag()
            self.drag = WindowDrag(windowID: window.id,
                                   initialFrame: window.windowID.flatMap(WindowEnvironment.frame) ?? window.frame,
                                   mouseDown: point, managed: managedWindowID != nil)
            if managedWindowID != nil {
                AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
                DispatchQueue.main.async { NSRunningApplication(processIdentifier: window.info.pid)?.activate(options: []) }
            }
        }
    }

    func mouseDragged(at point: CGPoint) {
        queue.async {
            self.mouseDraggedCount += 1
            guard self.running, let drag = self.drag, let window = self.windows[drag.windowID] else { return }
            drag.cursor = point
            guard hypot(point.x - drag.mouseDown.x, point.y - drag.mouseDown.y) >= 4 else { return }
            if self.dragging {
                self.trackDraggedWindow(force: false)
                return
            }
            drag.started = true
            self.reconcileWork?.cancel()
            self.reconcileWork = nil
            self.cancel(window)
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / 60.0, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.trackDraggedWindow(force: false) }
            self.dragTimer = timer
            timer.resume()
            self.trackDraggedWindow(force: true)
        }
    }

    func mouseUp(at point: CGPoint) {
        queue.async {
            self.drag?.cursor = point
            if self.dragging { self.trackDraggedWindow(force: true) }
            let finishedDrag = self.drag
            let finishedWindow = finishedDrag.flatMap { self.windows[$0.windowID] }
            let pendingSnap = finishedDrag?.snapTarget
            let preDragFrame = finishedDrag?.initialFrame
            if let drag = self.drag, let window = self.windows[drag.windowID] {
                _ = self.updateAttributes(window)
                drag.recordSize(window.frame.size)
                if pendingSnap == nil, let usable = self.usableFrame(for: window.frame) {
                    window.session.observe(frame: window.frame, usableFrame: usable, visible: true, userDragging: drag.changed)
                }
            }
            self.endDrag()
            if let window = finishedWindow, let target = pendingSnap {
                self.beginSnap(window, target: target, preDragFrame: preDragFrame)
            } else {
                self.publish()
                self.scheduleReconcile()
            }
        }
    }

    func cancelDrag() {
        queue.async {
            if let drag = self.drag, let window = self.windows[drag.windowID] { self.cancel(window) }
            self.endDrag()
            self.scheduleReconcile()
        }
    }

    private func endDrag() {
        if let drag, let window = windows[drag.windowID] {
            lastDrag = ["window": drag.windowID, "app": window.info.name, "managed": drag.managed,
                        "restores": drag.restoreCount, "before": rectJSON(drag.initialFrame),
                        "after": rectJSON(window.frame),
                        "sizes": drag.sizeSamples.map { ["width": $0.width, "height": $0.height] }]
        }
        if let drag, drag.enhancedUIWasEnabled, let window = windows[drag.windowID] {
            AXAccess.set(window.application, AXAccess.enhancedUI, true)
        }
        dragTimer?.cancel()
        dragTimer = nil
        drag = nil
        lastDragFrameRead = 0
    }

    func perform(_ command: WindowCommand, windowID: UInt64) {
        queue.async {
            guard self.running, let window = self.windows[windowID], !window.info.hidden,
                  self.updateAttributes(window), !window.minimized, !window.fullScreen else {
                self.report(windowID, succeeded: false)
                return
            }
            self.executeCommand(command, on: window)
        }
    }

    func activate(windowID: UInt64) {
        queue.async {
            guard self.running, let window = self.windows[windowID] else { return }
            self.activateWindow(window)
        }
    }

    func activateOrMinimize(windowID: UInt64, frontmostPID: pid_t?) {
        queue.async {
            guard self.running, let window = self.windows[windowID] else { return }
            self.readStack()
            _ = self.updateAttributes(window)
            let activeID = self.resolveFocusedWindowID(frontmostPID: frontmostPID ?? self.environment.frontmostPID)
            let isCurrentlyActive = activeID == window.id && !window.minimized && !window.info.hidden && self.isOnScreen(window)
            if isCurrentlyActive {
                self.executeCommand(.minimize, on: window)
            } else {
                self.activateWindow(window)
            }
        }
    }

    func closeAllWindows(bundleID: String) {
        queue.async {
            guard self.running else { return }
            let key = bundleID.lowercased()
            let targets = self.windows.values.filter { $0.info.bundleID.lowercased() == key }
            for window in targets {
                self.executeCommand(.close, on: window, notifyFailure: false)
            }
        }
    }

    func toggleShowDesktop(displayID: UInt32?) {
        queue.async {
            guard self.running else { return }
            self.readStack()
            let candidates = self.windows.values.filter { window in
                guard !window.minimized, !window.fullScreen, !window.info.hidden, self.isOnScreen(window) else { return false }
                if let displayID {
                    return self.displayID(for: window.frame) == displayID
                }
                return true
            }
            if !candidates.isEmpty {
                self.desktopMinimizedIDs = candidates.map(\.id)
                for window in candidates {
                    self.executeCommand(.minimize, on: window, notifyFailure: false)
                }
            } else if !self.desktopMinimizedIDs.isEmpty {
                let restoreIDs = self.desktopMinimizedIDs
                self.desktopMinimizedIDs.removeAll()
                for id in restoreIDs {
                    if let window = self.windows[id], window.minimized {
                        self.activateWindow(window)
                    }
                }
            }
        }
    }

    func quitApplication(pid: pid_t) {
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.terminate()
        }
    }

    func stop() {
        queue.async {
            self.running = false
            self.reconcileWork?.cancel()
            self.reconcileWork = nil
            self.titleRefreshWork?.cancel()
            self.titleRefreshWork = nil
            self.pendingTitleWindows.removeAll()
            self.endDrag()
            for window in self.windows.values { self.cancel(window) }
            for observation in self.observations.values { observation.stop() }
            self.observations.removeAll()
            self.windows.removeAll()
            self.publish()
        }
    }

    private func scheduleReconcile(pid: pid_t? = nil) {
        guard running else { return }
        if let pid { pendingPIDs.insert(pid) }
        guard !dragging else { return }
        guard reconcileWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconcileWork = nil
            self.reconcile(force: false)
        }
        reconcileWork = work
        queue.asyncAfter(deadline: .now() + 0.025, execute: work)
    }

    private func withApplications(_ context: WindowEnvironment, refresh: Bool) -> WindowEnvironment {
        let now = CACurrentMediaTime()
        let applications: [ApplicationInfo]
        if refresh || environment.applications.isEmpty || now - lastApplicationRefresh >= 30 {
            applications = WindowEnvironment.applications()
            lastApplicationRefresh = now
        } else {
            applications = environment.applications
        }
        return WindowEnvironment(displays: context.displays, applications: applications,
                                 assistiveTechnologyEnabled: context.assistiveTechnologyEnabled,
                                 frontmostPID: context.frontmostPID)
    }

    private func reconcile(force: Bool) {
        guard running else { return }
        guard !dragging else { return }
        readStack()
        let dirty = dirtyWindows
        dirtyWindows.removeAll()
        for id in dirty {
            if let window = windows[id], window.activeOperation == nil { _ = updateAttributes(window) }
        }
        let visibleEntries = stack.filter { $0.layer == 0 && $0.frame.width >= 160 && $0.frame.height >= 100 }
        let knownAppPIDs = Set(environment.applications.map(\.pid))
        if visibleEntries.contains(where: { !knownAppPIDs.contains($0.pid) }) {
            environment = withApplications(environment, refresh: true)
        }
        let livePIDs = Set(environment.applications.map(\.pid))
        for pid in observations.keys.filter({ !livePIDs.contains($0) }) {
            observations.removeValue(forKey: pid)?.stop()
            for id in windows.keys.filter({ windows[$0]?.info.pid == pid }) { removeWindow(id) }
            lastEnumeration.removeValue(forKey: pid)
            lastMissingProbe.removeValue(forKey: pid)
        }
        let visiblePIDs = Set(visibleEntries.map(\.pid))
        let trackedCGIDs = Set(windows.values.compactMap(\.windowID))
        var requestedPIDs = pendingPIDs
        pendingPIDs.removeAll()
        let now = CACurrentMediaTime()
        for entry in visibleEntries where !trackedCGIDs.contains(entry.id) {
            if now - (lastMissingProbe[entry.pid] ?? 0) >= 1.0 {
                requestedPIDs.insert(entry.pid)
                lastMissingProbe[entry.pid] = now
            }
        }
        for info in environment.applications where info.regular || visiblePIDs.contains(info.pid) {
            guard info.bundleID != Self.appBundleID, !info.name.localizedCaseInsensitiveContains("taskbar") else { continue }
            if let existing = observations[info.pid],
               let old = windows.values.first(where: { $0.info.pid == info.pid }),
               old.info.launchTime != info.launchTime {
                existing.stop()
                observations.removeValue(forKey: info.pid)
                for id in windows.keys.filter({ windows[$0]?.info.pid == info.pid }) { removeWindow(id) }
            }
            let needsEnumeration = force || observations[info.pid] == nil || requestedPIDs.contains(info.pid)
                || (!info.hidden && visiblePIDs.contains(info.pid) && now - (lastEnumeration[info.pid] ?? 0) >= 30)
            guard needsEnumeration else { continue }
            let observation: WindowObservation
            if let existing = observations[info.pid] {
                observation = existing
            } else {
                observation = WindowObservation(pid: info.pid)
                observation.onEvent = { [weak self] pid, element, name in
                    self?.queue.async { [weak self] in self?.received(pid: pid, element: element, name: name) }
                }
                observations[info.pid] = observation
            }
            enumerate(info: info, observation: observation)
            lastEnumeration[info.pid] = now
        }
        mapWindowIDs()
        for window in windows.values where window.minimized && window.hasAuthoritativeWindowID && isOnScreen(window) {
            _ = updateAttributes(window)
        }
        focusedWindowID = resolveFocusedWindowID(frontmostPID: environment.frontmostPID)
        refreshBadges(force: false)
        for window in windows.values {
            if window.minimized || window.fullScreen || window.info.hidden || !isOnScreen(window) {
                cancel(window)
                window.failedVisibleFrameClamp = false
            } else if let usable = usableFrame(for: window.frame) {
                window.session.observe(frame: window.frame, usableFrame: usable, visible: true)
            }
        }
        constrainVisibleFrameMaximizedWindowsIfNeeded()
        publish()
    }

    private func constrainVisibleFrameMaximizedWindowsIfNeeded() {
        guard taskbarConfig.enabled, !taskbarConfig.autoHide,
              taskbarConfig.constrainVisibleFrameWindows, !dragging else { return }
        let now = CACurrentMediaTime()
        for window in windows.values {
            guard window.activeOperation == nil,
                  !window.minimized, !window.fullScreen, !window.info.hidden,
                  isOnScreen(window),
                  let display = WindowGeometry.display(for: window.frame, among: environment.displays),
                  let usable = cachedUsableFrames[display.id],
                  usable.maxY < display.visibleFrame.maxY - 4 else { continue }
            let visible = display.visibleFrame
            let fillsVisibleOverTaskbar =
                abs(window.frame.minX - visible.minX) <= 8
                && abs(window.frame.minY - visible.minY) <= 8
                && abs(window.frame.width - visible.width) <= 8
                && window.frame.maxY > usable.maxY + 8
                && abs(window.frame.maxY - visible.maxY) <= 12
            guard fillsVisibleOverTaskbar else {
                window.failedVisibleFrameClamp = false
                continue
            }
            guard window.canResize, window.canMove else {
                window.failedVisibleFrameClamp = true
                continue
            }
            guard now - window.lastVisibleFrameClamp >= 2.5 else { continue }
            window.lastVisibleFrameClamp = now
            let target = WindowSnapTarget(zone: .maximize, displayID: display.id, frame: usable)
            beginSnap(window, target: target, preDragFrame: nil)
        }
    }

    private func enumerate(info: ApplicationInfo, observation: WindowObservation) {
        let start = CACurrentMediaTime()
        guard let list = AXAccess.value(observation.application, kAXWindowsAttribute) as? [AXUIElement] else { return }
        enumerationCount += 1
        var seen = Set<UInt64>()
        for element in list {
            if let existing = windows.values.first(where: { $0.info.pid == info.pid && CFEqual($0.element, element) }) {
                existing.info = info
                if updateAttributes(existing) || isOnScreen(existing) { seen.insert(existing.id) }
                continue
            }
            guard let attributes = AXAccess.values(element, [kAXRoleAttribute, kAXSubroleAttribute,
                                                              kAXPositionAttribute, kAXSizeAttribute]),
                  (attributes[0] as? String) == kAXWindowRole,
                  let origin = AXAccess.point(attributes[2]), let size = AXAccess.size(attributes[3]),
                  size.width >= 160, size.height >= 100 else { continue }
            let role = attributes[1] as? String ?? ""
            guard role.isEmpty || role == kAXStandardWindowSubrole || role == kAXDialogSubrole
                    || role == "AXFloatingWindow" else { continue }
            let frame = CGRect(origin: origin, size: size)
            if info.bundleID == "com.apple.finder",
               environment.displays.contains(where: { WindowGeometry.close(frame, to: $0.bounds, tolerance: 4) }) { continue }
            nextWindowID &+= 1
            let window = ObservedWindow(id: nextWindowID, element: element, application: observation.application, info: info, frame: frame)
            window.subrole = role
            window.windowID = AXAccess.windowID(element)
            window.hasAuthoritativeWindowID = window.windowID != nil
            guard updateAttributes(window) else { continue }
            window.closeButton = AXAccess.element(AXAccess.value(element, kAXCloseButtonAttribute))
            window.minimizeButton = AXAccess.element(AXAccess.value(element, kAXMinimizeButtonAttribute))
            window.zoomButton = AXAccess.element(AXAccess.value(element, kAXZoomButtonAttribute))
            window.canResize = AXAccess.settable(element, kAXSizeAttribute)
            window.canMove = AXAccess.settable(element, kAXPositionAttribute)
            guard window.closeButton != nil || window.minimizeButton != nil || window.canResize else { continue }
            windows[window.id] = window
            seen.insert(window.id)
            observation.observe(element)
        }
        for id in windows.keys.filter({ windows[$0]?.info.pid == info.pid && !seen.contains($0) }) { removeWindow(id) }
        maxEnumerationMilliseconds = max(maxEnumerationMilliseconds, (CACurrentMediaTime() - start) * 1000)
    }

    @discardableResult private func updateAttributes(_ window: ObservedWindow) -> Bool {
        guard let values = AXAccess.values(window.element, [kAXPositionAttribute, kAXSizeAttribute,
                                                           kAXMinimizedAttribute, AXAccess.fullScreen,
                                                           kAXMainAttribute, kAXTitleAttribute]),
              let point = AXAccess.point(values[0]), let size = AXAccess.size(values[1]),
              point.x.isFinite, point.y.isFinite, size.width >= 160, size.height >= 100 else { return false }
        window.frame = CGRect(origin: point, size: size)
        window.minimized = AXAccess.boolean(values[2]) ?? false
        window.fullScreen = AXAccess.boolean(values[3]) ?? false
        window.main = AXAccess.boolean(values[4]) ?? false
        window.title = values[5] as? String ?? window.title
        return true
    }

    private func received(pid: pid_t, element: AXUIElement, name: String) {
        guard running else { return }
        eventCount += 1
        if let window = windows.values.first(where: { $0.info.pid == pid && CFEqual($0.element, element) }) {
            if name == kAXUIElementDestroyedNotification {
                removeWindow(window.id)
                scheduleReconcile()
                return
            }
            if name == kAXTitleChangedNotification {
                pendingTitleWindows.insert(window.id)
                scheduleTitleRefresh()
                return
            }
            if name == kAXWindowMiniaturizedNotification {
                window.minimized = true
                if focusedWindowID == window.id { focusedWindowID = nil }
                cancel(window)
                publish()
                return
            }
            if name == kAXWindowDeminiaturizedNotification { window.minimized = false }
            dirtyWindows.insert(window.id)
            scheduleReconcile()
        } else {
            scheduleReconcile(pid: pid)
        }
    }

    private func scheduleTitleRefresh() {
        guard running, !dragging, titleRefreshWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.titleRefreshWork = nil
            guard self.running, !self.dragging else { return }
            let ids = self.pendingTitleWindows
            self.pendingTitleWindows.removeAll()
            var changed = false
            for id in ids {
                guard let window = self.windows[id],
                      let title = AXAccess.value(window.element, kAXTitleAttribute) as? String,
                      title != window.title else { continue }
                window.title = title
                changed = true
            }
            if changed { self.publish() }
        }
        titleRefreshWork = work
        queue.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func readStack() {
        stack = WindowEnvironment.windowStack()
        stackReadCount += 1
        hitVisibility.removeAll(keepingCapacity: true)
        var overlays = stack.filter { $0.owner.localizedCaseInsensitiveContains("taskbar") }.map(\.frame)
        let builtInOverlays = TaskbarGeometry.reservationOverlays(for: environment.displays, configuration: taskbarConfig)
        overlays.append(contentsOf: builtInOverlays)
        cachedTaskbarFrames = Dictionary(environment.displays.compactMap { display -> (UInt32, CGRect)? in
            guard taskbarConfig.enabled, !taskbarConfig.autoHide else { return nil }
            return (display.id, TaskbarGeometry.barFrame(on: display, configuration: taskbarConfig))
        }, uniquingKeysWith: { _, latest in latest })
        cachedUsableFrames = Dictionary(environment.displays.map {
            ($0.id, $0.usableFrame(reserving: overlays))
        }, uniquingKeysWith: { _, latest in latest })
    }

    private func mapWindowIDs() {
        var used = Set<CGWindowID>()
        let ordered = windows.values.sorted {
            let lhsVisible = !$0.minimized && !$0.info.hidden
            let rhsVisible = !$1.minimized && !$1.info.hidden
            if lhsVisible != rhsVisible { return lhsVisible }
            return $0.main && !$1.main
        }
        // First bind exact CGWindowIDs for non-minimized, non-hidden windows so minimized windows
        // can never hijack same-PID transparent overlay windows.
        for window in ordered where !window.minimized && !window.info.hidden {
            guard let current = window.windowID,
                  let exact = stack.first(where: { $0.id == current && $0.pid == window.info.pid && $0.layer == 0 && !used.contains($0.id) }) else {
                continue
            }
            used.insert(exact.id)
            if window.activeOperation == nil { window.frame = exact.frame }
        }
        // Fall back to geometry matching only for visible windows without an authoritative _AXUIElementGetWindow ID.
        for window in ordered where !window.minimized && !window.info.hidden && !window.hasAuthoritativeWindowID {
            if let current = window.windowID, used.contains(current) { continue }
            let entries = stack.filter { $0.pid == window.info.pid && $0.layer == 0 && !used.contains($0.id) }
            let match = entries.min { score($0.frame, window.frame) < score($1.frame, window.frame) }
            if let match, score(match.frame, window.frame) <= 160 {
                window.windowID = match.id
                used.insert(match.id)
                if window.activeOperation == nil { window.frame = match.frame }
            }
        }
    }

    private func score(_ first: CGRect, _ second: CGRect) -> CGFloat {
        abs(first.minX - second.minX) + abs(first.minY - second.minY)
            + abs(first.width - second.width) + abs(first.height - second.height)
    }

    private func isOnScreen(_ window: ObservedWindow) -> Bool {
        guard let id = window.windowID else { return false }
        return stack.contains { $0.id == id }
    }

    private func usableFrame(for frame: CGRect) -> CGRect? {
        guard let display = WindowGeometry.display(for: frame, among: environment.displays) else { return nil }
        return cachedUsableFrames[display.id] ?? display.visibleFrame
    }

    private func isVisible(_ window: ObservedWindow) -> Bool {
        guard !window.minimized, !window.fullScreen, !window.info.hidden,
              let id = window.windowID, let index = stack.firstIndex(where: { $0.id == id }) else { return false }
        let area = WindowGeometry.controlsFrame(in: window.frame)
        guard environment.displays.contains(where: { $0.bounds.contains(area) }) else { return false }
        if let display = WindowGeometry.display(for: area, among: environment.displays),
           let barFrame = cachedTaskbarFrames[display.id],
           barFrame.intersects(area) {
            return false
        }
        let occluders = stack.prefix(index).filter { entry in
            guard entry.frame.intersects(area) else { return false }
            if entry.pid == window.info.pid,
               WindowGeometry.close(entry.frame, to: window.frame, tolerance: 8),
               !windows.values.contains(where: { $0.windowID == entry.id && !$0.minimized && !$0.info.hidden }) {
                return false
            }
            return true
        }
        if occluders.contains(where: { $0.layer == 0 }) { return false }
        guard !occluders.isEmpty else { return true }
        if let cached = hitVisibility[window.id] { return cached }
        if dragging { return drag?.windowID == window.id }
        guard let hit = AXAccess.hitWindow(at: CGPoint(x: area.midX, y: area.midY)) else {
            return true
        }
        let visible = hit.pid == window.info.pid || hit.pid == getpid()
        hitVisibility[window.id] = visible
        return visible
    }

    private func trackDraggedWindow(force: Bool) {
        guard let drag, drag.started, let window = windows[drag.windowID],
              let cgID = window.windowID, !window.minimized, !window.fullScreen, !window.info.hidden else { return }
        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = (!drag.managed && !drag.changed && drag.unchangedReadCount >= 4) ? 0.08 : (1.0 / 60.0)
        guard force || now - lastDragFrameRead >= minInterval else { return }
        lastDragFrameRead = now
        trackedFrameReadCount += 1
        if drag.managed, let grabOffset = drag.grabOffset {
            if let targetSize = drag.expectedRestoredSize,
               drag.sizeRetryCount < 5,
               now - drag.lastSizeRetryTime >= 0.06,
               let actual = AXAccess.frame(window.element) {
                drag.lastSizeRetryTime = now
                if abs(actual.width - targetSize.width) > 12 || abs(actual.height - targetSize.height) > 12 {
                    drag.sizeRetryCount += 1
                    AXAccess.size(window.element, targetSize)
                } else {
                    drag.expectedRestoredSize = nil
                    window.frame = CGRect(origin: window.frame.origin, size: actual.size)
                }
            }
            let origin = CGPoint(x: round(drag.cursor.x - grabOffset.x), y: round(drag.cursor.y - grabOffset.y))
            if abs(window.frame.minX - origin.x) > 0.5 || abs(window.frame.minY - origin.y) > 0.5 {
                AXAccess.position(window.element, origin)
                window.frame = CGRect(origin: origin, size: window.frame.size)
                if let index = stack.firstIndex(where: { $0.id == cgID }) { stack[index].frame = window.frame }
            }
            updateSnapPreview(for: drag, window: window)
            publishDragFastPath(windowID: window.id, frame: window.frame, snap: drag.snapTarget)
            return
        }
        guard let frame = WindowEnvironment.frame(of: cgID) else { return }
        drag.recordSize(frame.size)
        let changed = !WindowGeometry.close(frame, to: window.frame, tolerance: 0.25)
        if changed {
            drag.unchangedReadCount = 0
            if abs(frame.width - drag.initialFrame.width) > 4 || abs(frame.height - drag.initialFrame.height) > 4 {
                drag.resizedDuringDrag = true
            }
            drag.changed = true
            window.frame = frame
            if let index = stack.firstIndex(where: { $0.id == cgID }) { stack[index].frame = frame }
        } else {
            drag.unchangedReadCount += 1
        }
        let initial = drag.initialFrame
        let mouseDown = drag.mouseDown
        let shouldManagedRestore = drag.managed && drag.restoreCount == 0
            && mouseDown.y >= initial.minY && mouseDown.y <= initial.minY + 68
            && hypot(drag.cursor.x - mouseDown.x, drag.cursor.y - mouseDown.y) >= 4
        let shouldUnmanagedRestore = !drag.managed && drag.restoreCount == 0
            && changed && !drag.resizedDuringDrag
            && mouseDown.y >= initial.minY && mouseDown.y <= initial.minY + 68
            && hypot(frame.minX - initial.minX, frame.minY - initial.minY) >= 12
        if (shouldManagedRestore || shouldUnmanagedRestore),
           let display = WindowGeometry.display(for: initial, among: environment.displays),
           let usable = usableFrame(for: initial) {
            let currentForRestore: CGRect
            if drag.managed {
                currentForRestore = CGRect(
                    origin: CGPoint(x: initial.minX + drag.cursor.x - mouseDown.x,
                                    y: initial.minY + drag.cursor.y - mouseDown.y),
                    size: frame.size
                )
            } else {
                currentForRestore = frame
            }
            if let token = window.session.beginDragRestore(initial: initial,
                                                           current: currentForRestore,
                                                           mouseDown: mouseDown,
                                                           usableFrame: usable,
                                                           visibleFrame: display.visibleFrame) {
                drag.changed = true
                let operation = FrameOperation(token: token, bounds: usable)
                window.activeOperation = operation
                prepareFrameAdjustment(window, operation: operation)
                applyFrame(window, operation: operation)
                _ = updateAttributes(window)
                drag.recordSize(window.frame.size)
                drag.restoreCount += 1
                let requested = token.requested ?? window.frame
                let alreadyMatched = WindowGeometry.close(window.frame, to: requested, tolerance: 8)
                let appliedFrame = alreadyMatched ? window.frame : requested
                window.frame = appliedFrame
                if drag.managed {
                    let offsetX = min(max(drag.cursor.x - appliedFrame.minX, 20), max(appliedFrame.width - 20, 20))
                    let offsetY = min(max(drag.cursor.y - appliedFrame.minY, 8), 52)
                    drag.grabOffset = CGPoint(x: offsetX, y: offsetY)
                }
                drag.enhancedUIWasEnabled = operation.enhancedUIWasEnabled
                operation.enhancedUIWasEnabled = false
                if !alreadyMatched {
                    drag.expectedRestoredSize = requested.size
                }
                finish(window, operation: operation, succeeded: true, overrideActual: appliedFrame)
                return
            }
        }
        let snapChanged = updateSnapPreview(for: drag, window: window)
        guard changed || snapChanged else { return }
        if let usable = usableFrame(for: frame) {
            window.session.observe(frame: frame, usableFrame: usable, visible: true, userDragging: true)
        }
        publishDragFastPath(windowID: window.id, frame: window.frame, snap: drag.snapTarget)
    }

    private func publishDragFastPath(windowID: UInt64, frame: CGRect, snap: WindowSnapTarget?) {
        DispatchQueue.main.async { [weak self] in
            self?.onDragFrame?(windowID, frame, snap)
        }
    }

    @discardableResult
    private func updateSnapPreview(for drag: WindowDrag, window: ObservedWindow) -> Bool {
        let previous = drag.snapTarget
        guard drag.changed, !drag.resizedDuringDrag, window.canResize, window.canMove else {
            drag.snapTarget = nil
            return previous != nil
        }
        let next = WindowGeometry.snapTarget(at: drag.cursor, among: environment.displays) { displayID in
            cachedUsableFrames[displayID]
                ?? environment.displays.first(where: { $0.id == displayID })?.visibleFrame
                ?? .zero
        }
        drag.snapTarget = next
        return previous != next
    }

    private func beginSnap(_ window: ObservedWindow, target: WindowSnapTarget, preDragFrame: CGRect? = nil) {
        guard window.activeOperation == nil, window.canResize, window.canMove else {
            publish()
            scheduleReconcile()
            return
        }
        readStack()
        let usable = cachedUsableFrames[target.displayID]
            ?? environment.displays.first(where: { $0.id == target.displayID })?.visibleFrame
            ?? target.frame
        guard let token = window.session.beginSnap(frame: window.frame, preDragFrame: preDragFrame,
                                                   target: target, usableFrame: usable) else {
            publish()
            return
        }
        let operation = FrameOperation(token: token, bounds: usable)
        window.activeOperation = operation
        prepareFrameAdjustment(window, operation: operation)
        logger.info("Begin snap \(target.zone.rawValue, privacy: .public) window=\(window.id)")
        publish()
        applyFrame(window, operation: operation)
        scheduleVerification(window, operation: operation, delay: 0.12)
    }

    private func beginZoom(_ window: ObservedWindow) {
        guard window.activeOperation == nil else { return }
        readStack()
        guard let usable = usableFrame(for: window.frame),
              let token = window.session.beginZoom(frame: window.frame, usableFrame: usable) else { return }
        let operation = FrameOperation(token: token, bounds: usable)
        window.activeOperation = operation
        prepareFrameAdjustment(window, operation: operation)
        logger.info("Begin \(token.command.rawValue, privacy: .public) window=\(window.id) enhancedUI=\(operation.enhancedUIWasEnabled)")
        publish()
        if token.command == .restore, let action = window.nativeZoomAction {
            applyNativeZoom(window, operation: operation, action: action)
        } else if window.canResize && window.canMove {
            applyFrame(window, operation: operation)
            scheduleVerification(window, operation: operation, delay: 0.06)
        } else if let action = nativeZoomAction(for: window) {
            applyNativeZoom(window, operation: operation, action: action)
        } else {
            finish(window, operation: operation, succeeded: false)
        }
    }

    private func prepareFrameAdjustment(_ window: ObservedWindow, operation: FrameOperation) {
        if !environment.assistiveTechnologyEnabled,
           AXAccess.boolean(AXAccess.value(window.application, AXAccess.enhancedUI)) == true,
           AXAccess.set(window.application, AXAccess.enhancedUI, false) == .success {
            operation.enhancedUIWasEnabled = true
        }
    }

    private func valid(_ window: ObservedWindow, operation: FrameOperation) -> Bool {
        running && window.activeOperation === operation && window.session.accepts(operation.token)
            && !window.minimized && !window.fullScreen && !window.info.hidden
            && CACurrentMediaTime() - operation.started < 1.0
    }

    private func applyFrame(_ window: ObservedWindow, operation: FrameOperation) {
        guard valid(window, operation: operation), let requested = operation.token.requested else { return }
        let before = AXAccess.frame(window.element) ?? window.frame
        let sizeFirst = WindowGeometry.resizeFirst(from: before, to: requested, within: operation.bounds)
        if sizeFirst && before.size != requested.size { AXAccess.size(window.element, requested.size) }
        if before.origin != requested.origin { AXAccess.position(window.element, requested.origin) }
        if before.size != requested.size { AXAccess.size(window.element, requested.size) }
        if let actual = AXAccess.frame(window.element) {
            // If the app enforced a minimum window size larger than requested (e.g. minWidth > half-screen),
            // keep the clamped window strictly inside operation.bounds (above the taskbar and on-screen).
            let desiredOrigin: CGPoint
            if actual.width > requested.width + 3 || actual.height > requested.height + 3 {
                desiredOrigin = WindowGeometry.constrained(
                    CGRect(origin: requested.origin, size: actual.size),
                    to: operation.bounds
                ).origin
            } else {
                desiredOrigin = requested.origin
            }
            if abs(actual.minX - desiredOrigin.x) > 1 || abs(actual.minY - desiredOrigin.y) > 1 {
                AXAccess.position(window.element, desiredOrigin)
            }
        }
    }

    private func scheduleVerification(_ window: ObservedWindow, operation: FrameOperation, delay: Double) {
        let work = DispatchWorkItem { [weak self, weak window, weak operation] in
            guard let self, let window, let operation, window.activeOperation === operation else { return }
            operation.completion = nil
            guard self.valid(window, operation: operation) else {
                self.cancel(window)
                self.publish()
                return
            }
            self.verify(window, operation: operation)
        }
        operation.completion = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func verify(_ window: ObservedWindow, operation: FrameOperation) {
        guard updateAttributes(window), !window.minimized, !window.fullScreen,
              let requested = operation.token.requested else {
            cancel(window)
            publish()
            return
        }
        if WindowGeometry.close(window.frame, to: requested, tolerance: 4) {
            finish(window, operation: operation, succeeded: true)
            return
        }
        // Respect app-enforced minimum sizes cleanly: if the app clamped width/height larger than requested
        // while staying strictly bounded within usableFrame (e.g. half/quarter snap on a wide-min-size window),
        // align it neatly inside usableFrame and treat the snap/restore as succeeded instead of beeping or failing.
        let clampedLarger = window.frame.width > requested.width + 4 || window.frame.height > requested.height + 4
        if clampedLarger, operation.token.command != .maximize {
            let fitted = WindowGeometry.constrained(
                CGRect(origin: requested.origin, size: window.frame.size),
                to: operation.bounds
            )
            if WindowGeometry.close(window.frame, to: fitted, tolerance: 6) {
                finish(window, operation: operation, succeeded: true)
                return
            }
            if operation.correctionCount < 2 && window.canMove {
                operation.correctionCount += 1
                AXAccess.position(window.element, fitted.origin)
                scheduleVerification(window, operation: operation, delay: 0.08)
                return
            }
        }
        if operation.correctionCount < 2 && window.canMove && window.canResize {
            operation.correctionCount += 1
            applyFrame(window, operation: operation)
            scheduleVerification(window, operation: operation, delay: operation.correctionCount == 1 ? 0.10 : 0.16)
        } else if operation.nativeAction == nil, operation.token.command == .maximize,
                  WindowGeometry.close(window.frame, to: operation.token.before, tolerance: 6),
                  let action = nativeZoomAction(for: window) {
            applyNativeZoom(window, operation: operation, action: action)
        } else {
            finish(window, operation: operation, succeeded: false)
        }
    }

    private func nativeZoomAction(for window: ObservedWindow) -> String? {
        guard let button = window.zoomButton else { return nil }
        var raw: CFArray?
        guard AXUIElementCopyActionNames(button, &raw) == .success, let names = raw as? [String] else { return nil }
        if names.contains("AXZoomWindow") { return "AXZoomWindow" }
        let role = AXAccess.value(button, kAXSubroleAttribute) as? String
        return names.contains(kAXPressAction) && role == kAXZoomButtonSubrole ? kAXPressAction : nil
    }

    private func applyNativeZoom(_ window: ObservedWindow, operation: FrameOperation, action: String) {
        guard valid(window, operation: operation), let button = window.zoomButton,
              operation.nativeAction == nil else { return }
        operation.nativeAction = action
        let result = AXUIElementPerformAction(button, action as CFString)
        guard result == .success || result == .cannotComplete else {
            finish(window, operation: operation, succeeded: false)
            return
        }
        scheduleVerification(window, operation: operation, delay: 0.18)
    }

    private func finish(_ window: ObservedWindow, operation: FrameOperation, succeeded: Bool, overrideActual: CGRect? = nil) {
        guard window.activeOperation === operation else { return }
        operation.completion?.cancel()
        operation.completion = nil
        restoreEnhancedUI(window, operation: operation)
        _ = updateAttributes(window)
        if let overrideActual { window.frame = overrideActual }
        window.session.finish(operation.token, actual: window.frame, usableFrame: operation.bounds, succeeded: succeeded)
        if succeeded, operation.token.command == .maximize { window.nativeZoomAction = operation.nativeAction }
        if succeeded, operation.token.command == .restore { window.nativeZoomAction = nil }
        window.activeOperation = nil
        lastAction = ["window": window.id, "app": window.info.name, "command": operation.token.command.rawValue,
                      "success": succeeded, "before": rectJSON(operation.token.before), "after": rectJSON(window.frame),
                      "requested": operation.token.requested.map(rectJSON) ?? [:],
                      "nativeAction": operation.nativeAction ?? "none", "corrections": operation.correctionCount,
                      "milliseconds": (CACurrentMediaTime() - operation.started) * 1000]
        logger.info("End \(operation.token.command.rawValue, privacy: .public) window=\(window.id) success=\(succeeded) corrections=\(operation.correctionCount)")
        readStack()
        mapWindowIDs()
        publish()
        report(window.id, succeeded: succeeded)
    }

    private func restoreEnhancedUI(_ window: ObservedWindow, operation: FrameOperation) {
        if operation.enhancedUIWasEnabled {
            AXAccess.set(window.application, AXAccess.enhancedUI, true)
            operation.enhancedUIWasEnabled = false
        }
    }

    private func cancel(_ window: ObservedWindow) {
        if let operation = window.activeOperation {
            operation.completion?.cancel()
            operation.completion = nil
            restoreEnhancedUI(window, operation: operation)
            window.activeOperation = nil
            logger.info("Cancelled action window=\(window.id)")
        }
        window.session.suspend()
    }

    private func removeWindow(_ id: UInt64) {
        guard let window = windows.removeValue(forKey: id) else { return }
        cancel(window)
        observations[window.info.pid]?.forget(window.element)
    }

    private func executeCommand(_ command: WindowCommand, on window: ObservedWindow, notifyFailure: Bool = true) {
        actionCount += 1
        switch command {
        case .maximize, .restore:
            beginZoom(window)
        case .snap:
            break
        case .minimize, .close:
            cancel(window)
            let token = window.session.begin(command, frame: window.frame)
            let error: AXError
            if command == .minimize, AXAccess.settable(window.element, kAXMinimizedAttribute) {
                error = AXAccess.set(window.element, kAXMinimizedAttribute, true)
            } else {
                error = AXAccess.press(command == .close ? window.closeButton : window.minimizeButton)
            }
            let success = error == .success || error == .cannotComplete
            if command == .minimize, success {
                window.minimized = true
                if focusedWindowID == window.id { focusedWindowID = nil }
            }
            window.session.suspend()
            lastAction = ["window": window.id, "command": token.command.rawValue, "success": success,
                          "error": error.rawValue]
            logger.info("Action \(command.rawValue, privacy: .public) window=\(window.id) result=\(error.rawValue)")
            publish()
            if notifyFailure || success { report(window.id, succeeded: success) }
            scheduleReconcile(pid: window.info.pid)
        }
    }

    private func activateWindow(_ window: ObservedWindow) {
        cancel(window)
        desktopMinimizedIDs.removeAll()
        let wasMinimized = window.minimized
        let wasHidden = window.info.hidden
        window.activatingUntil = CACurrentMediaTime() + 0.75
        if wasMinimized {
            _ = AXAccess.set(window.element, kAXMinimizedAttribute, false)
            window.minimized = false
        }
        if AXAccess.settable(window.element, kAXMainAttribute) {
            _ = AXAccess.set(window.element, kAXMainAttribute, true)
        }
        _ = AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        let pid = window.info.pid
        DispatchQueue.main.async {
            if let app = NSRunningApplication(processIdentifier: pid) {
                if app.isHidden { app.unhide() }
                app.activate(options: [.activateIgnoringOtherApps])
            }
        }
        focusedWindowID = window.id
        publish()
        if wasMinimized || wasHidden {
            let windowID = window.id
            queue.asyncAfter(deadline: .now() + 0.09) { [weak self] in
                guard let self, self.running, let target = self.windows[windowID] else { return }
                _ = AXUIElementPerformAction(target.element, kAXRaiseAction as CFString)
                self.scheduleReconcile(pid: target.info.pid)
            }
        } else {
            scheduleReconcile(pid: pid)
        }
    }

    private func resolveFocusedWindowID(frontmostPID: pid_t?) -> UInt64? {
        guard let pid = frontmostPID else { return nil }
        let appWindows = windows.values.filter { $0.info.pid == pid && !$0.minimized && !$0.info.hidden }
        guard !appWindows.isEmpty else { return nil }
        if let appElement = observations[pid]?.application {
            if let focused = AXAccess.element(AXAccess.value(appElement, kAXFocusedWindowAttribute))
                ?? AXAccess.element(AXAccess.value(appElement, kAXMainWindowAttribute)),
               let match = appWindows.first(where: { CFEqual($0.element, focused) }) {
                return match.id
            }
        }
        for entry in stack where entry.pid == pid && entry.layer == 0 {
            if let match = appWindows.first(where: { $0.windowID == entry.id }) { return match.id }
        }
        return appWindows.first(where: \.main)?.id ?? appWindows.first?.id
    }

    private func refreshBadges(force: Bool) {
        guard taskbarConfig.enabled, taskbarConfig.showAppBadges else {
            cachedBadges = [:]
            return
        }
        guard !dragging else { return }
        let now = CACurrentMediaTime()
        guard force || now - lastBadgeRefresh >= 5.0 else { return }
        lastBadgeRefresh = now
        cachedBadges = WindowEnvironment.dockBadges()
    }

    private func displayID(for frame: CGRect) -> UInt32 {
        WindowGeometry.display(for: frame, among: environment.displays)?.id
            ?? environment.displays.first?.id ?? 0
    }

    private func fullScreenDisplayIDs() -> Set<UInt32> {
        var ids = Set<UInt32>()
        let appsByPID = Dictionary(environment.applications.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })
        for window in windows.values where window.fullScreen && !window.minimized && !window.info.hidden && isOnScreen(window) {
            ids.insert(displayID(for: window.frame))
        }
        // Also yield the taskbar on a display if the active frontmost window still covers the entire visibleFrame
        // underneath our taskbar (e.g. a non-resizable full-screen meeting window or app that refused resizing).
        if let activeID = focusedWindowID,
           let activeWindow = windows[activeID],
           !activeWindow.minimized, !activeWindow.info.hidden, isOnScreen(activeWindow),
           let display = WindowGeometry.display(for: activeWindow.frame, among: environment.displays),
           let usable = cachedUsableFrames[display.id],
           usable.maxY < display.visibleFrame.maxY - 4 {
            let visible = display.visibleFrame
            let coversUnderTaskbar =
                abs(activeWindow.frame.minX - visible.minX) <= 8
                && abs(activeWindow.frame.minY - visible.minY) <= 8
                && abs(activeWindow.frame.width - visible.width) <= 8
                && activeWindow.frame.maxY > usable.maxY + 8
                && abs(activeWindow.frame.maxY - visible.maxY) <= 12
            if coversUnderTaskbar && (activeWindow.failedVisibleFrameClamp || !taskbarConfig.constrainVisibleFrameWindows) {
                ids.insert(display.id)
            }
        }
        for display in environment.displays where !ids.contains(display.id) {
            let hasFullScreenCover = stack.contains { entry in
                guard entry.layer == 0,
                      entry.frame.width >= display.bounds.width - 6,
                      entry.frame.height >= display.bounds.height - 6,
                      entry.frame.minY <= display.bounds.minY + 4,
                      entry.owner != "Window Server", entry.owner != "Dock" else { return false }
                if let app = appsByPID[entry.pid] {
                    if app.bundleID == "com.apple.finder" || app.hidden { return false }
                }
                return true
            }
            if hasFullScreenCover { ids.insert(display.id) }
        }
        return ids
    }

    private func publish() {
        let activeID = focusedWindowID
        let now = CACurrentMediaTime()
        let snapshots = windows.values.sorted { $0.id < $1.id }.map { window in
            let usable = usableFrame(for: window.frame) ?? window.frame
            let onScreen = isOnScreen(window) || now < window.activatingUntil
            return ControlSnapshot(id: window.id, windowID: window.windowID, pid: window.info.pid,
                                   bundleID: window.info.bundleID, appName: window.info.name,
                                   title: window.title, subrole: window.subrole, regularApp: window.info.regular,
                                   frame: window.frame, usableFrame: usable,
                                   displayID: displayID(for: window.frame),
                                   visible: isVisible(window), onScreen: onScreen,
                                   minimized: window.minimized, appHidden: window.info.hidden,
                                   fullScreen: window.fullScreen,
                                   active: activeID == window.id && onScreen && !window.minimized && !window.info.hidden,
                                   restore: window.session.showsRestore(frame: window.frame, usableFrame: usable),
                                   snapped: window.session.isSnapped,
                                   busy: window.activeOperation != nil,
                                   canMinimize: window.minimizeButton != nil, canResize: window.canResize || window.zoomButton != nil,
                                   canClose: window.closeButton != nil)
        }
        let result = ServiceSnapshot(windows: snapshots, displays: environment.displays,
                                     badges: cachedBadges, fullScreenDisplayIDs: fullScreenDisplayIDs(),
                                     snapPreview: dragging ? drag?.snapTarget : nil)
        if lastPublished != result {
            lastPublished = result
            DispatchQueue.main.async { [weak self] in self?.onSnapshot?(result) }
        }
        writeDiagnostics(snapshots)
    }

    private func report(_ id: UInt64, succeeded: Bool) {
        DispatchQueue.main.async { [weak self] in self?.onActionResult?(id, succeeded) }
    }

    private func rectJSON(_ frame: CGRect) -> [String: Double] {
        ["x": Double(frame.minX), "y": Double(frame.minY), "width": Double(frame.width), "height": Double(frame.height)]
    }

    private func writeDiagnostics(_ snapshots: [ControlSnapshot]) {
        guard let diagnosticsURL, !dragging, CACurrentMediaTime() - lastDiagnosticsWrite > 1.0 else { return }
        lastDiagnosticsWrite = CACurrentMediaTime()
        let result: [String: Any] = [
            "version": 2, "running": running, "timestamp": Date().timeIntervalSince1970,
            "events": eventCount, "enumerations": enumerationCount, "stackReads": stackReadCount,
            "dragFrameReads": trackedFrameReadCount, "dragging": dragging,
            "mouseDowns": mouseDownCount, "mouseDrags": mouseDraggedCount, "lastMouseDown": lastMouseDown,
            "inputReady": inputReady, "lastDrag": lastDrag,
            "maxEnumerationMilliseconds": maxEnumerationMilliseconds, "actions": actionCount,
            "lastAction": lastAction,
            "displays": environment.displays.map { ["id": $0.id, "bounds": rectJSON($0.bounds),
                                                      "usable": rectJSON(usableFrame(for: $0.bounds) ?? $0.visibleFrame)] as [String: Any] },
            "taskbar": ["enabled": taskbarConfig.enabled, "barHeight": Double(taskbarConfig.clampedBarHeight),
                        "autoHide": taskbarConfig.autoHide, "badges": cachedBadges],
            "windows": snapshots.map { ["id": $0.id, "cgWindowID": $0.windowID ?? 0, "pid": $0.pid,
                                         "app": $0.appName, "bundleID": $0.bundleID, "title": $0.title,
                                         "frame": rectJSON($0.frame), "visible": $0.visible, "onScreen": $0.onScreen,
                                         "active": $0.active, "minimized": $0.minimized, "fullScreen": $0.fullScreen,
                                         "restore": $0.restore, "busy": $0.busy] as [String: Any] }
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? FileManager.default.createDirectory(at: diagnosticsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: diagnosticsURL, options: .atomic)
        }
    }
}
