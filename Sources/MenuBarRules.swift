import AppKit
import ApplicationServices

/// Decides which menu bar items stay visible while Disbar's restriction is on.
/// Each app is either explicitly shown, explicitly hidden, or follows the default
/// policy ("show" = blocklist mode, "hide" = allowlist mode).
enum MenuBarRules {
    enum Policy: String { case show, hide }

    static let protectionOverrideID = "com.apple.accessibility.AXVisualSupportAgent"

    /// System services that post Live Activities / menu bar pills but never appear in
    /// NSWorkspace.runningApplications. Without these, things like AirDrop requests vanish.
    static let systemHosts: [String: String] = [
        "com.apple.Sharing.AirDropUI": "AirDrop",
        "com.apple.MediaRemoteUIService": "Now Playing",
        "com.apple.mobiletimerd": "Timers & Alarms",
        "com.apple.chrono.WidgetRenderer-Activities": "App Live Activities",
        "com.apple.airplay.receiver": "AirPlay Receiver",
        "com.apple.WorkflowKit.ShortcutsViewService": "Shortcuts",
        "com.apple.controlcenter": "Control Center",
        protectionOverrideID: "Protection Override icon",
    ]

    private static let defaultPolicyKey = "menuBarDefaultPolicy"
    private static let shownKey = "menuBarShownBundleIDs"
    private static let hiddenKey = "menuBarHiddenBundleIDs"
    private static let alertKey = "alertOnUnapprovedControllers"
    private static let approvedKey = "approvedControllerIDs"

    /// When on, the Protection Override icon comes back while an app you haven't approved is using it.
    static var alertOnUnapproved: Bool {
        get { UserDefaults.standard.bool(forKey: alertKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: alertKey)
            if newValue && UserDefaults.standard.object(forKey: approvedKey) == nil {
                approved = Set(ProtectionOverrideManager.activeClients().keys) // first time: trust what's there now
            }
        }
    }

    static var approved: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: approvedKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: approvedKey) }
    }

    /// Apps using Protection Override right now that aren't approved (ID -> name).
    static func unapprovedControllers() -> [String: String] {
        let selfID = Bundle.main.bundleIdentifier
        return ProtectionOverrideManager.activeClients().filter { $0.key != selfID && !approved.contains($0.key) }
    }

    /// The policy actually applied, including the unapproved-app override.
    static func effectivePolicy(for id: String) -> Policy {
        if id == protectionOverrideID, alertOnUnapproved, !unapprovedControllers().isEmpty { return .show }
        return policy(for: id)
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            defaultPolicyKey: Policy.show.rawValue,
            shownKey: [String](),
            hiddenKey: [protectionOverrideID],
        ])
    }

    static var defaultPolicy: Policy {
        get { Policy(rawValue: UserDefaults.standard.string(forKey: defaultPolicyKey) ?? "") ?? .show }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultPolicyKey) }
    }

    static var shown: Set<String> { Set(UserDefaults.standard.stringArray(forKey: shownKey) ?? []) }
    static var hidden: Set<String> { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }

    static func policy(for id: String) -> Policy {
        if hidden.contains(id) { return .hide }
        if shown.contains(id) { return .show }
        // System alerts (AirDrop etc.) stay visible unless explicitly hidden, even in allowlist mode.
        if systemHosts[id] != nil { return .show }
        return defaultPolicy
    }

    static func setPolicy(_ policy: Policy, for id: String) {
        var s = shown, h = hidden
        s.remove(id); h.remove(id)
        if policy == .show { s.insert(id) } else { h.insert(id) }
        UserDefaults.standard.set(s.sorted(), forKey: shownKey)
        UserDefaults.standard.set(h.sorted(), forKey: hiddenKey)
    }

    /// Every identifier the restriction should consider.
    static func knownIdentifiers() -> Set<String> {
        var ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        ids.formUnion(systemHosts.keys)
        ids.formUnion(liveActivityClients())
        ids.formUnion(shown)
        return ids
    }

    /// Clients that have posted Live Activities, as recorded by liveactivitiesd.
    static func liveActivityClients() -> [String] {
        (CFPreferencesCopyValue("KnownClients" as CFString, "com.apple.liveactivitiesd" as CFString,
                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]) ?? []
    }

    /// True while Clock has a running, paused or finished-but-undismissed timer, or an active stopwatch. macOS drops Clock's Live Activity
    /// under any restriction, whatever the allowlist says, so the restriction has to be lifted for it.
    static var clockActivityIsLive: Bool {
        let domain = "com.apple.mobiletimerd" as CFString
        CFPreferencesAppSynchronize(domain)
        return ["MTTimers", "MTStopwatches"].contains {
            hasActiveEntry($0, in: CFPreferencesCopyAppValue($0 as CFString, domain))
        }
    }

    /// `stored` is mobiletimerd's {"MTTimers": [{"$MTTimer": {"MTTimerState": n}}]}, or the MTStopwatches equivalent.
    /// Timers are stopped at 1, paused at 2, running at 3; stopwatches are stopped at 0, paused at 1, running at 2.
    static func hasActiveEntry(_ list: String, in stored: Any?) -> Bool {
        let (kind, stopped) = list == "MTTimers" ? ("MTTimer", 1) : ("MTStopwatch", 0)
        let entries = (stored as? [String: Any])?[list] as? [[String: Any]] ?? []
        return entries.contains {
            guard let entry = $0["$\(kind)"] as? [String: Any] else { return false }
            if entry["\(kind)State"] as? Int ?? 0 > stopped { return true }
            // A finished timer is saved as stopped but keeps its 0:00 pill until dismissed.
            guard let fired = entry["\(kind)FiredDate"] as? Date else { return false }
            return (entry["\(kind)DismissedDate"] as? Date ?? .distantPast) < fired
        }
    }

    // MARK: - Rows for the settings window

    struct Item: Identifiable, Hashable {
        let id: String
        let name: String
        let icon: NSImage?
        let isSystem: Bool
        /// macOS ignores the allowlist for apps outside /Applications, so they get hidden regardless.
        let outsideApplications: Bool
    }

    static func items() -> [Item] {
        let selfID = Bundle.main.bundleIdentifier
        let trusted = AXIsProcessTrusted()
        var byID: [String: Item] = [:]

        for (id, name) in systemHosts {
            byID[id] = Item(id: id, name: name, icon: nil, isSystem: true, outsideApplications: false)
        }

        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, id != selfID, byID[id] == nil else { continue }
            let listed = shown.contains(id) || hidden.contains(id)
            guard listed || app.activationPolicy == .accessory && !(app.bundleURL?.path.hasPrefix("/System") ?? true)
                    || (trusted && hasMenuBarExtra(app)) else { continue }
            byID[id] = Item(id: id, name: app.localizedName ?? id, icon: app.icon, isSystem: false,
                            outsideApplications: isOutsideApplications(app.bundleURL))
        }

        // Listed apps that aren't running right now.
        for id in shown.union(hidden) where byID[id] == nil && id != selfID {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            byID[id] = Item(id: id, name: url?.deletingPathExtension().lastPathComponent ?? id,
                            icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) }, isSystem: false,
                            outsideApplications: isOutsideApplications(url))
        }

        return byID.values.sorted {
            $0.isSystem != $1.isSystem ? $0.isSystem : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func bundleID(ofAppAt url: URL) -> String? {
        Bundle(url: url)?.bundleIdentifier
    }

    private static func isOutsideApplications(_ url: URL?) -> Bool {
        guard let path = url?.resolvingSymlinksInPath().path else { return false }
        return !path.hasPrefix("/Applications/") && !path.hasPrefix("/System/")
    }

    private static func hasMenuBarExtra(_ app: NSRunningApplication) -> Bool {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.1)
        var bar: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, "AXExtrasMenuBar" as CFString, &bar) == .success
    }
}

/// Tracks the Live Activities macOS is showing, from any app. There is no public API for this, so it reads
/// liveactivitiesd's start/end log lines (needs an admin account; otherwise only the Clock check applies).
// ponytail: looks back 6 h at launch and doesn't restart `log` if it dies; extend if long-lived pills get missed.
@MainActor
final class LiveActivityMonitor {
    private var owners: [String: Set<String>] = [:]
    private var ended: Set<String> = []
    private var processes: [Process] = []

    /// True while an activity the user hasn't hidden is live.
    var hasVisibleActivity: Bool {
        owners.contains { id, apps in
            !ended.contains(id) && apps.isDisjoint(with: MenuBarRules.hidden)
                && apps.contains { MenuBarRules.policy(for: $0) == .show }
        }
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        guard processes.isEmpty else { return }
        let predicate = #"process == "liveactivitiesd" AND category == "activityManager" AND (eventMessage BEGINSWITH "Starting activity" OR eventMessage BEGINSWITH "Ending activity" OR eventMessage BEGINSWITH "Stopping activity")"#
        for mode in [["stream"], ["show", "--last", "6h"]] {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
            process.arguments = mode + ["--style", "compact", "--predicate", predicate]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { continue }
            processes.append(process)
            Task { @MainActor [weak self] in
                do {
                    for try await line in pipe.fileHandleForReading.bytes.lines where self?.consume(line) == true { onChange() }
                } catch {}
            }
        }
    }

    func stop() {
        processes.forEach { $0.terminate() }
        processes = []
        owners = [:]
        ended = []
    }

    /// Order doesn't matter: IDs are unique, so an ended one stays ended.
    @discardableResult
    func consume(_ line: String) -> Bool {
        if let m = line.firstMatch(of: #/Starting activity: id: ([^;\s]+);/#) {
            owners[String(m.1)] = Set(line.matches(of: #/process\(([^)]+)\)/#).map { String($0.1) })
            return true
        }
        if let m = line.firstMatch(of: #/(?:Ending|Stopping) activity:? (\S+)/#) {
            return ended.insert(String(m.1)).inserted
        }
        return false
    }
}
