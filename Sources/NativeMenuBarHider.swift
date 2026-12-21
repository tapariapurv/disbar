import AppKit
import ApplicationServices
import Foundation

@MainActor
final class NativeMenuBarHider {
    static let shared = NativeMenuBarHider()

    private static let enabledKey = "coverMenuBarIconEnabled"
    private static let systemItemsToKeep: [NSNumber] = (0..<64).map { NSNumber(value: $0) }

    private var activeAssertion: AnyObject?
    private var currentBundles: [String] = []
    private var generation: Int = 0
    private var isTemporarilyLifted = false
    private let activities = LiveActivityMonitor()

    private var workspaceObservers: [NSObjectProtocol] = []
    private var clockMonitor: Any?
    private var clickedClockFrame: CGRect?
    private var replayingClockClick = false
    private var lastError: String?

    var isAvailable: Bool {
        DisbarNativeVisibilityIsAvailable()
    }

    var statusError: String? {
        lastError
    }

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if newValue {
                start()
            } else {
                stop()
            }
        }
    }

    private init() {}

    func start() {
        guard isAvailable else {
            lastError = "MenuBarClientCore is unavailable on this macOS version."
            return
        }
        lastError = nil
        installWorkspaceObservers()
        installClockClickMonitor()
        updateControllerPoll()
        activities.start { [weak self] in self?.applyRestriction() }
        applyRestriction(force: true)
    }

    func stop() {
        activities.stop()
        generation += 1
        isTemporarilyLifted = false
        replayingClockClick = false
        clickedClockFrame = nil

        removeClockClickMonitor()
        removeWorkspaceObservers()
        controllerPoll?.invalidate()
        controllerPoll = nil

        if let assertion = activeAssertion {
            DisbarNativeVisibilityInvalidate(assertion)
            activeAssertion = nil
        }
        currentBundles = []
        FallbackIcon.setBlocked(false)
    }

    // MARK: - Native MenuBarClientCore Restriction

    private func allowedBundleIdentifiers() -> [String] {
        var ids = Set(MenuBarRules.knownIdentifiers().filter { MenuBarRules.effectivePolicy(for: $0) == .show })
        if let selfID = Bundle.main.bundleIdentifier {
            ids.insert(selfID)
        }
        return ids.sorted()
    }

    /// Re-applies the restriction after the show/hide rules change.
    func rulesDidChange() {
        updateControllerPoll()
        applyRestriction(force: true)
    }

    // Watches for unapproved controllers and Clock timers.
    // ponytail: 2 s poll of a prefs read; switch to a distributed notification if one turns up.
    private var controllerPoll: Timer?

    private func updateControllerPoll() {
        controllerPoll?.invalidate()
        controllerPoll = nil
        guard isEnabled else { return }
        controllerPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.applyRestriction(force: false) }
        }
    }

    private func applyRestriction(force: Bool = false) {
        guard isEnabled, !isTemporarilyLifted else { return }

        FallbackIcon.setBlocked(MenuBarRules.effectivePolicy(for: MenuBarRules.protectionOverrideID) == .hide)

        // The restriction removes every Live Activity, so it can't be held while one should be visible.
        let clockIsLive = MenuBarRules.policy(for: "com.apple.mobiletimerd") == .show && MenuBarRules.clockActivityIsLive
        if clockIsLive || activities.hasVisibleActivity {
            generation += 1 // discard any activation still in flight
            DisbarNativeVisibilityInvalidate(activeAssertion)
            activeAssertion = nil
            FallbackIcon.removeIfVisible()
            return
        }

        let bundles = allowedBundleIdentifiers()
        if !force, activeAssertion != nil, bundles == currentBundles {
            return
        }

        generation += 1
        let expectedGeneration = generation
        let previousAssertion = activeAssertion

        DisbarNativeVisibilityActivate(Self.systemItemsToKeep, bundles) { [weak self] newAssertion, error in
            guard let self else {
                if let newAssertion {
                    DisbarNativeVisibilityInvalidate(newAssertion)
                }
                return
            }

            // If stopped, temporarily lifted, or superseded by a newer update, discard this late result.
            guard self.isEnabled, !self.isTemporarilyLifted, self.generation == expectedGeneration else {
                if let newAssertion {
                    DisbarNativeVisibilityInvalidate(newAssertion)
                }
                return
            }

            if let newAssertion {
                self.activeAssertion = newAssertion as AnyObject
                self.currentBundles = bundles
                self.lastError = nil
                // Invalidate previous assertion only after the new one is active (zero flicker).
                if let previousAssertion, previousAssertion !== (newAssertion as AnyObject) {
                    DisbarNativeVisibilityInvalidate(previousAssertion)
                }
            } else if let error {
                self.lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Workspace Observers

    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didWakeNotification
        ]
        for name in names {
            let obs = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.applyRestriction(force: false)
                }
            }
            workspaceObservers.append(obs)
        }
    }

    private func removeWorkspaceObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            ws.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    // MARK: - Clock Click → Notification Center Passthrough

    private func installClockClickMonitor() {
        guard clockMonitor == nil else { return }
        clockMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            Task { @MainActor in
                self?.handleGlobalMouseEvent(event)
            }
        }
    }

    private func removeClockClickMonitor() {
        if let clockMonitor {
            NSEvent.removeMonitor(clockMonitor)
            self.clockMonitor = nil
        }
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard isEnabled, activeAssertion != nil, !replayingClockClick else { return }
        guard AXIsProcessTrusted() else { return }
        guard let location = event.cgEvent?.location else { return }

        switch event.type {
        case .leftMouseDown:
            // Ignore Cmd-drag (rearranging menu bar) and Ctrl-click (context menu).
            let blockedMods: NSEvent.ModifierFlags = [.command, .control]
            guard event.modifierFlags.intersection(blockedMods).isEmpty else {
                clickedClockFrame = nil
                return
            }
            guard Self.isPointInAnyMenuBar(location) else {
                clickedClockFrame = nil
                return
            }

            let clocks = Self.menuBarClockFrames()
            guard let frame = clocks.first(where: { Self.isPointOnClock(location, frame: $0) }) else {
                clickedClockFrame = nil
                return
            }

            // If Notification Center is already open, clicking the clock closes it natively
            // even while the restriction is held — do not replay or it would reopen.
            if Self.isNotificationCenterOpen() {
                clickedClockFrame = nil
                return
            }

            clickedClockFrame = frame

        case .leftMouseUp:
            guard let frame = clickedClockFrame else { return }
            clickedClockFrame = nil
            guard Self.isPointOnClock(location, frame: frame) else { return }
            replayClockClick(at: location, clockFrame: frame)

        default:
            break
        }
    }

    private func replayClockClick(at location: CGPoint, clockFrame: CGRect) {
        guard !replayingClockClick else { return }
        replayingClockClick = true
        isTemporarilyLifted = true
        generation += 1

        // Temporarily drop the assertion so MenuBarAgent accepts the clock click.
        if let assertion = activeAssertion {
            DisbarNativeVisibilityInvalidate(assertion)
            activeAssertion = nil
        }

        let targetPoint: CGPoint
        if let currentPointer = CGEvent(source: nil)?.location, Self.isPointOnClock(currentPointer, frame: clockFrame) {
            targetPoint = currentPointer
        } else {
            targetPoint = CGPoint(x: clockFrame.midX, y: clockFrame.midY)
        }

        // Wait 35ms for MenuBarAgent to process the lifted restriction, then click the clock.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
            guard let self else { return }

            if !Self.isNotificationCenterOpen() {
                Self.postSyntheticLeftClick(at: targetPoint)
            }

            // Wait 45ms for MenuBarAgent to consume the click, then immediately restore hiding.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
                guard let self else { return }
                self.isTemporarilyLifted = false
                self.replayingClockClick = false
                if self.isEnabled {
                    self.applyRestriction(force: true)
                }
            }
        }
    }

    private static func postSyntheticLeftClick(at point: CGPoint) {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            return
        }
        down.flags = []
        up.flags = []
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    // MARK: - Clock Geometry & Notification Center Detection

    private static func isPointInAnyMenuBar(_ point: CGPoint) -> Bool {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return false }
        for screen in NSScreen.screens {
            let minX = screen.frame.minX
            let maxX = screen.frame.maxX
            let topY = primaryHeight - screen.frame.maxY
            let barHeight = max(38.0, screen.frame.maxY - screen.visibleFrame.maxY)
            if point.x >= minX && point.x <= maxX && point.y >= topY && point.y <= topY + barHeight {
                return true
            }
        }
        return false
    }

    private static func isPointOnClock(_ point: CGPoint, frame: CGRect) -> Bool {
        let isLTR = NSApp.userInterfaceLayoutDirection != .rightToLeft
        let leftPad: CGFloat = isLTR ? 6 : 24
        let rightPad: CGFloat = isLTR ? 24 : 6
        let verticalPad: CGFloat = 6
        return point.x >= frame.minX - leftPad
            && point.x <= frame.maxX + rightPad
            && point.y >= frame.minY - verticalPad
            && point.y <= frame.maxY + verticalPad
    }

    private static func menuBarClockFrames() -> [CGRect] {
        guard let agent = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.MenuBarAgent"
        }) else {
            return []
        }

        let appEl = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.3)

        var frames: [CGRect] = []
        var seen = Set<String>()

        func walk(_ element: AXUIElement, depth: Int) {
            if depth > 4 { return }
            var idVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXIdentifier" as CFString, &idVal) == .success,
               let idStr = idVal as? String,
               idStr == "com.apple.menuextra.clock" {
                var posVal: CFTypeRef?
                var sizeVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posVal) == .success,
                   AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeVal) == .success,
                   let posVal, let sizeVal {
                    var pt = CGPoint.zero
                    var sz = CGSize.zero
                    AXValueGetValue(posVal as! AXValue, .cgPoint, &pt)
                    AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)
                    if sz.width > 0 && sz.height > 0 {
                        let key = "\(Int(pt.x))_\(Int(pt.y))_\(Int(sz.width))"
                        if seen.insert(key).inserted {
                            frames.append(CGRect(origin: pt, size: sz))
                        }
                    }
                }
                return
            }

            var childrenVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenVal) == .success,
               let children = childrenVal as? [AXUIElement] {
                for child in children {
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(appEl, depth: 0)
        return frames
    }

    private static func isNotificationCenterOpen() -> Bool {
        guard let ncApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.notificationcenterui"
        }) else {
            return false
        }

        let minHeight = (NSScreen.screens.map(\.frame.height).min() ?? 800) / 2.0
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let hasTallWindow = windows.contains { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ncApp.processIdentifier else {
                return false
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let height = boundsDict["Height"] as? CGFloat else {
                return false
            }
            return height >= minHeight
        }
        guard hasTallWindow else { return false }

        // Distinguish Notification Center panel from a standalone notification banner by checking
        // for the "widget-editor-button" AXIdentifier.
        let axApp = AXUIElementCreateApplication(ncApp.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        var windowsVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsVal) == .success,
              let axWindows = windowsVal as? [AXUIElement] else {
            return true
        }

        func containsWidgetEditorButton(_ element: AXUIElement, depth: Int) -> Bool {
            if depth > 5 { return false }
            var idVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXIdentifier" as CFString, &idVal) == .success,
               let idStr = idVal as? String,
               idStr == "widget-editor-button" {
                return true
            }
            var childrenVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenVal) == .success,
               let children = childrenVal as? [AXUIElement] {
                for child in children {
                    if containsWidgetEditorButton(child, depth: depth + 1) {
                        return true
                    }
                }
            }
            return false
        }

        return axWindows.contains { containsWidgetEditorButton($0, depth: 0) }
    }
}
