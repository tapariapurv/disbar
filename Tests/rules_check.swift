// Self-check for the unapproved-app rule. Run:
// swiftc -o /tmp/rules Sources/MenuBarRules.swift Sources/ProtectionOverrideManager.swift Tests/rules_check.swift && /tmp/rules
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
