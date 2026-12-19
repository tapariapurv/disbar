import AppKit
import CoreFoundation
import Darwin
import Foundation

struct DetectedClient: Identifiable, Hashable {
    let id: String // Client identifier passed to _AXAPIUsage* (bundle ID or executable path)
    let displayName: String
    var isLiveActivityHidden: Bool
}

enum ProtectionOverrideManager {
    private static let universalAccessDomain = "com.apple.universalaccess" as CFString

    private typealias GetHiddenFn = @convention(c) (CFString) -> Bool
    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Void

    private static let libAccessibilityHandle: UnsafeMutableRawPointer? = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY)

    private static let getHiddenSymbol: GetHiddenFn? = {
        guard let handle = libAccessibilityHandle,
              let sym = dlsym(handle, "_AXAPIUsageLiveActivityHiddenForClient") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetHiddenFn.self)
    }()

    private static let setHiddenSymbol: SetHiddenFn? = {
        guard let handle = libAccessibilityHandle,
              let sym = dlsym(handle, "_AXAPIUsageSetLiveActivityHiddenForClient") else {
            return nil
        }
        return unsafeBitCast(sym, to: SetHiddenFn.self)
    }()

    static var isPrivateAPIAvailable: Bool {
        getHiddenSymbol != nil && setHiddenSymbol != nil
    }

    static func isLiveActivityHidden(forClient clientID: String) -> Bool {
        guard let fn = getHiddenSymbol else { return false }
        return fn(clientID as CFString)
    }

    static func setLiveActivityHidden(_ hidden: Bool, forClient clientID: String) {
        guard let fn = setHiddenSymbol else { return }
        fn(clientID as CFString, hidden)
    }

    static func hiddenClientsList() -> [String] {
        CFPreferencesAppSynchronize(universalAccessDomain)
        guard let raw = CFPreferencesCopyValue(
            "APIUsageLiveActivityHiddenClients" as CFString,
            universalAccessDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [String] else {
            return []
        }
        return raw
    }

    /// Apps currently using System & App Protection Override (ID -> display name).
    static func activeClients() -> [String: String] {
        CFPreferencesAppSynchronize(universalAccessDomain)
        var clientsByID: [String: String] = [:]
        if let stateData = CFPreferencesCopyValue(
            "DisplayInUseState" as CFString,
            universalAccessDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? Data,
           let plist = try? PropertyListSerialization.propertyList(from: stateData, options: [], format: nil) as? [String: Any],
           let entries = plist["clients"] as? [[String: Any]] {
            for entry in entries {
                guard let clientDict = entry["client"] as? [String: Any],
                      let identityKey = clientDict["identityKey"] as? String else {
                    continue
                }
                let clientID = normalizeIdentityKey(identityKey)
                clientsByID[clientID] = (clientDict["displayName"] as? String) ?? clientID
            }
        }
        return clientsByID
    }

    static func detectedClients() -> [DetectedClient] {
        var clientsByID = activeClients()

        // 2. Include any already-hidden clients from APIUsageLiveActivityHiddenClients
        for hiddenID in hiddenClientsList() where clientsByID[hiddenID] == nil {
            clientsByID[hiddenID] = friendlyName(for: hiddenID)
        }

        return clientsByID.map { id, name in
            DetectedClient(
                id: id,
                displayName: name,
                isLiveActivityHidden: isLiveActivityHidden(forClient: id)
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    static func setLiveActivityHiddenForAllDetected(_ hidden: Bool) {
        for client in detectedClients() {
            setLiveActivityHidden(hidden, forClient: client.id)
        }
    }

    private static func normalizeIdentityKey(_ key: String) -> String {
        if key.hasPrefix("bundle:") {
            return String(key.dropFirst("bundle:".count))
        }
        if key.hasPrefix("path:") {
            return String(key.dropFirst("path:".count))
        }
        return key
    }

    private static func friendlyName(for clientID: String) -> String {
        if clientID.hasPrefix("/") {
            return URL(fileURLWithPath: clientID).lastPathComponent
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: clientID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return clientID
    }
}
