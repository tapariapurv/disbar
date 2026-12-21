import AppKit
import ApplicationServices

/// Blocks only the Protection Override icon, through Control Center's own "Allow in the Menu Bar" list.
/// Unlike the MenuBarClientCore restriction, this leaves Live Activities alone.
/// Approach from stuible/disbar v1.2.0+.
@MainActor
enum FallbackIcon {
    private static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
    private static let blockedKey = "fallbackIconBlocked"
    private static var retryAfter = Date.distantPast
    private static var isFlipping = false

    static var hasAccess: Bool {
        FileManager.default.isReadableFile(atPath: folder.appendingPathComponent("group.com.apple.controlcenter.plist").path)
    }

    /// Blocks or unblocks the icon. Kept in defaults so a crash can't leave it blocked for good.
    static func setBlocked(_ blocked: Bool) {
        guard blocked != UserDefaults.standard.bool(forKey: blockedKey), !isFlipping else { return }
        if write(allowed: !blocked) { UserDefaults.standard.set(blocked, forKey: blockedKey) }
    }

    /// MenuBarAgent only drops an icon that is already showing when it sees allowed change to not allowed.
    static func removeIfVisible() {
        guard UserDefaults.standard.bool(forKey: blockedKey), !isFlipping, Date() > retryAfter, isVisible else { return }
        setBlocked(false)
        isFlipping = true
        retryAfter = Date().addingTimeInterval(10)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            isFlipping = false
            if NativeMenuBarHider.shared.isEnabled { setBlocked(true) }
        }
    }

    /// Choosing the folder in an Open panel gives Disbar access to that folder only.
    static func requestAccess() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = folder
        panel.prompt = "Allow"
        panel.message = "Click Allow to choose this “Preferences” folder. Disbar changes only the Protection Override entry in Control Center’s menu bar list."
        _ = panel.runModal()
    }

    // MARK: - Control Center's list

    /// The list alternates keys and values: [{"bundle": {"_0": id}}, {"isAllowed": Bool, …}, …].
    /// Returns nil for a format Disbar doesn't recognise, so it is never overwritten.
    nonisolated static func entries(_ entries: [Any], setting id: String, allowed: Bool) -> [Any]? {
        guard entries.count.isMultiple(of: 2) else { return nil }
        var updated = entries
        let index = stride(from: 0, to: entries.count, by: 2).first {
            ((entries[$0] as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String == id
        }
        if let index {
            guard var value = entries[index + 1] as? [String: Any] else { return nil }
            value["isAllowed"] = allowed
            updated[index + 1] = value
        } else {
            let key = ["bundle": ["_0": id]]
            updated += [key, ["isAllowed": allowed, "location": key, "menuItemLocations": [key]] as [String: Any]]
        }
        return updated
    }

    private static func write(allowed: Bool) -> Bool {
        guard hasAccess else { return false }
        let domain = folder.appendingPathComponent("group.com.apple.controlcenter").path as CFString
        let key = "trackedApplications" as CFString
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        // A missing list is treated as unreadable, never as empty.
        guard let data = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data,
              let current = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any],
              let updated = entries(current, setting: MenuBarRules.protectionOverrideID, allowed: allowed),
              let output = try? PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0)
        else { return false }
        CFPreferencesSetValue(key, output as CFData, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    // MARK: - Is it on screen? (needs Protection Override permission)

    private static var isVisible: Bool {
        guard AXIsProcessTrusted(),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarRules.protectionOverrideID).first?.processIdentifier
        else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar = attribute(app, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let items = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        let screen = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(screen, 0.2)
        return items.contains { item in
            guard let position = attribute(item, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
                  let extent = attribute(item, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID() else { return false }
            var origin = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(extent as! AXValue, .cgSize, &size)
            guard size.width > 4, size.height > 4 else { return false }
            // A blocked icon keeps its frame, so check what is really drawn there.
            var hit: AXUIElement?
            var owner: pid_t = 0
            guard AXUIElementCopyElementAtPosition(screen, Float(origin.x + size.width / 2), Float(origin.y + size.height / 2), &hit) == .success,
                  let hit, AXUIElementGetPid(hit, &owner) == .success else { return false }
            return owner == pid
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
