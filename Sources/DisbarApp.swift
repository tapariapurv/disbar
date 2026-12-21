import AppKit
import ApplicationServices
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum LoginItemManager {
    private static let label = "com.stuible.Disbar"

    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) {
        if !enabled {
            try? FileManager.default.removeItem(at: plistURL)
            return
        }

        guard let execPath = Bundle.main.executablePath else { return }
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [execPath, "--background"],
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        let dir = plistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
            try? data.write(to: plistURL, options: .atomic)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isBackgroundLaunch = CommandLine.arguments.contains("--background")

        if NativeMenuBarHider.shared.isEnabled {
            NativeMenuBarHider.shared.start()
        }

        if !isBackgroundLaunch {
            showSettingsWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NativeMenuBarHider.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettingsWindow()
        return true
    }

    func showSettingsWindow() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = ContentView()
        let hosting = NSHostingController(rootView: contentView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Disbar"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.settingsWindow = window

        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if !NativeMenuBarHider.shared.isEnabled {
            NSApp.terminate(nil)
        }
    }
}

@main
struct DisbarMain {
    static func main() {
        MenuBarRules.registerDefaults()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

struct ContentView: View {
    @State private var clients: [DetectedClient] = []
    @State private var hideIconEnabled = NativeMenuBarHider.shared.isEnabled
    @State private var startAtLogin = LoginItemManager.isEnabled
    @State private var axTrusted = AXIsProcessTrusted()
    @State private var listAccess = FallbackIcon.hasAccess
    @State private var hiderError: String?
    @State private var menuItems: [MenuBarRules.Item] = []
    @State private var defaultPolicy = MenuBarRules.defaultPolicy
    @State private var rulesVersion = 0
    @State private var alertOnUnapproved = MenuBarRules.alertOnUnapproved
    @State private var controllers: [(id: String, name: String)] = []

    private let trustPollTimer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    private var allLiveActivitiesHidden: Bool {
        !clients.isEmpty && clients.allSatisfy(\.isLiveActivityHidden)
    }

    private var hiddenCount: Int {
        clients.filter(\.isLiveActivityHidden).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Disbar")
                        .font(.headline)
                    Text("Hide macOS 27.3+ Protection Override Live Activity & Menu Bar Icon")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Option 1: Hide Live Activity immediately for all detected apps
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { allLiveActivitiesHidden },
                        set: { toggleAllLiveActivities($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Live Activity (All Detected Apps)")
                                .font(.body.weight(.medium))
                            Text("Immediately hides the Dynamic Island / Live Activity pill without admin prompts.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(!ProtectionOverrideManager.isPrivateAPIAvailable || clients.isEmpty)

                    if !ProtectionOverrideManager.isPrivateAPIAvailable {
                        Text("Private Accessibility API unavailable on this macOS version.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if clients.isEmpty {
                        Text("No Protection Override apps detected yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(hiddenCount) of \(clients.count) apps hidden: \(clients.map(\.displayName).joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(4)
            }

            // Option 2: Natively hide the fallback menu bar icon via MenuBarClientCore
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { hideIconEnabled },
                        set: { toggleHideIcon($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Fallback Menu Bar Icon")
                                .font(.body.weight(.medium))
                            Text("Natively hides the Protection Override icon across all displays and reflows the menu bar.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(!NativeMenuBarHider.shared.isAvailable)

                    if !NativeMenuBarHider.shared.isAvailable {
                        Text("MenuBarClientCore is unavailable on this macOS version.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if let hiderError {
                        Text(hiderError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if !listAccess {
                        HStack {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.secondary)
                            Text("Allow access to menu bar settings to keep the icon hidden while Clock, AirDrop or another Live Activity is showing.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Allow Access...") {
                                FallbackIcon.requestAccess()
                                refreshState()
                            }
                            .controlSize(.small)
                        }
                    }

                    if !axTrusted {
                        HStack {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.secondary)
                            Text("Grant Accessibility so clicking the clock still opens Notification Center.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Grant Access...") {
                                requestAccessibility()
                            }
                            .controlSize(.small)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { alertOnUnapproved },
                        set: { val in
                            alertOnUnapproved = val
                            MenuBarRules.alertOnUnapproved = val
                            rulesChanged()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show Icon When a New App Takes Control")
                            Text("Keeps the icon hidden for apps you've approved, and brings it back if any other app starts using Protection Override.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .controlSize(.small)

                    if alertOnUnapproved {
                        ForEach(controllers, id: \.id) { c in
                            let ok = MenuBarRules.approved.contains(c.id)
                            HStack {
                                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(ok ? .green : .orange)
                                Text(c.name).help(c.id)
                                Spacer()
                                Button(ok ? "Revoke" : "Approve") {
                                    var a = MenuBarRules.approved
                                    if ok { a.remove(c.id) } else { a.insert(c.id) }
                                    MenuBarRules.approved = a
                                    rulesChanged()
                                }
                                .controlSize(.small)
                            }
                            .font(.caption)
                            .padding(.leading, 20)
                        }
                    }

                    Toggle("Start Invisibly at Login", isOn: Binding(
                        get: { startAtLogin },
                        set: { val in
                            startAtLogin = val
                            LoginItemManager.setEnabled(val)
                        }
                    ))
                    .controlSize(.small)
                }
                .padding(4)
            }

            // Option 3: choose which menu bar items stay visible
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Menu Bar Items")
                                .font(.body.weight(.medium))
                            Text(defaultPolicy == .show
                                 ? "Blocklist: everything shows except what you hide."
                                 : "Allowlist: only what you show stays visible.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { defaultPolicy },
                            set: { newValue in
                                defaultPolicy = newValue
                                MenuBarRules.defaultPolicy = newValue
                                rulesChanged()
                            }
                        )) {
                            Text("Blocklist").tag(MenuBarRules.Policy.show)
                            Text("Allowlist").tag(MenuBarRules.Policy.hide)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(menuItems) { item in
                                menuItemRow(item)
                                if item.id != menuItems.last?.id { Divider() }
                            }
                        }
                    }
                    .frame(height: 230)
                    .background(.background.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                    .id(rulesVersion)

                    HStack {
                        Text("System alerts like AirDrop stay visible unless you hide them.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Add App…") { addApp() }
                            .controlSize(.small)
                    }
                }
                .padding(4)
            }

            HStack {
                Text(hideIconEnabled
                     ? "Closing this window keeps Disbar active invisibly (re-open app anytime to change settings)."
                     : "Closing this window quits Disbar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    refreshState()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh status")
            }
        }
        .padding(18)
        .frame(width: 500)
        .onAppear {
            refreshState()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            menuItems = MenuBarRules.items()
        }
        .onReceive(trustPollTimer) { _ in
            let nowTrusted = AXIsProcessTrusted()
            let nowErr = NativeMenuBarHider.shared.statusError
            if nowTrusted != axTrusted || nowErr != hiderError {
                axTrusted = nowTrusted
                hiderError = nowErr
                refreshState()
            }
        }
    }

    private func refreshState() {
        clients = ProtectionOverrideManager.detectedClients()
        axTrusted = AXIsProcessTrusted()
        listAccess = FallbackIcon.hasAccess
        hideIconEnabled = NativeMenuBarHider.shared.isEnabled
        startAtLogin = LoginItemManager.isEnabled
        hiderError = NativeMenuBarHider.shared.statusError
        menuItems = MenuBarRules.items()
        defaultPolicy = MenuBarRules.defaultPolicy
        alertOnUnapproved = MenuBarRules.alertOnUnapproved
        controllers = ProtectionOverrideManager.activeClients()
            .filter { $0.key != Bundle.main.bundleIdentifier }
            .map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @ViewBuilder
    private func menuItemRow(_ item: MenuBarRules.Item) -> some View {
        HStack(spacing: 8) {
            Group {
                if let icon = item.icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: item.isSystem ? "apple.logo" : "app").foregroundStyle(.secondary)
                }
            }
            .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1)
                if item.outsideApplications && MenuBarRules.policy(for: item.id) == .show {
                    Text("Not in /Applications, so macOS hides it anyway. Move it to /Applications.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .help(item.id)

            Spacer()

            Picker("", selection: Binding(
                get: { MenuBarRules.policy(for: item.id) },
                set: { MenuBarRules.setPolicy($0, for: item.id); rulesChanged() }
            )) {
                Text("Show").tag(MenuBarRules.Policy.show)
                Text("Hide").tag(MenuBarRules.Policy.hide)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func rulesChanged() {
        refreshState()
        rulesVersion += 1
        NativeMenuBarHider.shared.rulesDidChange()
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let policy: MenuBarRules.Policy = defaultPolicy == .show ? .hide : .show
        for url in panel.urls {
            if let id = MenuBarRules.bundleID(ofAppAt: url) {
                MenuBarRules.setPolicy(policy, for: id)
            }
        }
        menuItems = MenuBarRules.items()
        rulesChanged()
    }

    private func toggleAllLiveActivities(_ hidden: Bool) {
        ProtectionOverrideManager.setLiveActivityHiddenForAllDetected(hidden)
        refreshState()
    }

    private func toggleHideIcon(_ enabled: Bool) {
        hideIconEnabled = enabled
        NativeMenuBarHider.shared.isEnabled = enabled
        if enabled && ProtectionOverrideManager.isPrivateAPIAvailable {
            ProtectionOverrideManager.setLiveActivityHiddenForAllDetected(true)
            if let bid = Bundle.main.bundleIdentifier {
                ProtectionOverrideManager.setLiveActivityHidden(true, forClient: bid)
            }
        }
        refreshState()
    }

    private func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            refreshState()
        }
    }
}
