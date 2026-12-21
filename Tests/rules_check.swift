// Self-check for the unapproved-app, clock activity and menu bar list rules. Run:
// cp Tests/rules_check.swift /tmp/main.swift && clang -fobjc-arc -c Sources/MenuBarVisibilityShim.m -o /tmp/shim.o && swiftc -o /tmp/rules -import-objc-header Sources/MenuBarVisibilityShim.h /tmp/shim.o Sources/{MenuBarRules,ProtectionOverrideManager,FallbackIcon,NativeMenuBarHider}.swift /tmp/main.swift && /tmp/rules
import AppKit
let d = UserDefaults.standard
d.removeObject(forKey: "approvedControllerIDs"); d.removeObject(forKey: "alertOnUnapprovedControllers")
MenuBarRules.registerDefaults()
let po = MenuBarRules.protectionOverrideID
assert(MenuBarRules.effectivePolicy(for: po) == .hide)
MenuBarRules.alertOnUnapproved = true                      // seeds approved with current apps
assert(MenuBarRules.unapprovedControllers().isEmpty)
assert(MenuBarRules.effectivePolicy(for: po) == .hide)
let one = MenuBarRules.approved.first!
MenuBarRules.approved.remove(one)                          // simulate a new, unapproved app
assert(MenuBarRules.effectivePolicy(for: po) == .show, "icon should come back")
print("ok: unapproved", one, "brings icon back")
d.removeObject(forKey: "approvedControllerIDs"); d.removeObject(forKey: "alertOnUnapprovedControllers")

func timers(_ states: Int...) -> [String: Any] { ["MTTimers": states.map { ["$MTTimer": ["MTTimerState": $0]] }] }
assert(!MenuBarRules.hasActiveEntry("MTTimers", in: nil))
assert(!MenuBarRules.hasActiveEntry("MTTimers", in: timers(1, 1)))
assert(MenuBarRules.hasActiveEntry("MTTimers", in: timers(1, 2)), "paused timer keeps its pill")
assert(MenuBarRules.hasActiveEntry("MTTimers", in: timers(3)))
func finished(_ dismissed: Date?) -> [String: Any] {
    var t: [String: Any] = ["MTTimerState": 1, "MTTimerFiredDate": Date(timeIntervalSince1970: 100)]
    t["MTTimerDismissedDate"] = dismissed
    return ["MTTimers": [["$MTTimer": t]]]
}
assert(MenuBarRules.hasActiveEntry("MTTimers", in: finished(nil)), "undismissed timer keeps its pill")
assert(!MenuBarRules.hasActiveEntry("MTTimers", in: finished(Date(timeIntervalSince1970: 101))))
func stopwatch(_ state: Int) -> [String: Any] { ["MTStopwatches": [["$MTStopwatch": ["MTStopwatchState": state]]]] }
assert(!MenuBarRules.hasActiveEntry("MTStopwatches", in: stopwatch(0)))
assert(MenuBarRules.hasActiveEntry("MTStopwatches", in: stopwatch(1)), "paused stopwatch counts")
print("ok: clock activity rule; live now:", MenuBarRules.clockActivityIsLive)

MainActor.assumeIsolated {
let m = LiveActivityMonitor()
@MainActor func start(_ id: String, _ app: String) { m.consume("x Starting activity: id: \(id); state: active; contentSources: [process(\(app)), sync]") }
start("A.768", po)
assert(!m.hasVisibleActivity, "hidden activity doesn't pause hiding")
start("B", "com.apple.Sharing.AirDropUI")
assert(m.hasVisibleActivity, "AirDrop pauses hiding")
m.consume("x Ending activity B with payload C for XPC participant")
assert(!m.hasVisibleActivity)
start("B", "com.apple.Sharing.AirDropUI")
assert(!m.hasVisibleActivity, "ended stays ended")
print("ok: live activity rule")
}

let clockKey: [String: Any] = ["bundle": ["_0": "clock"]]
let list: [Any] = [clockKey, ["isAllowed": true, "other": 1] as [String: Any]]
let blocked = FallbackIcon.entries(list, setting: po, allowed: false)!
assert(blocked.count == 4 && (blocked[1] as! NSDictionary) == (list[1] as! NSDictionary), "other entries untouched")
assert((blocked[3] as! [String: Any])["isAllowed"] as? Bool == false)
let again = FallbackIcon.entries(blocked, setting: po, allowed: true)!
assert(again.count == 4 && (again[3] as! [String: Any])["isAllowed"] as? Bool == true, "updates in place")
assert(FallbackIcon.entries([clockKey], setting: po, allowed: false) == nil, "unknown format is left alone")
print("ok: menu bar list rule")
