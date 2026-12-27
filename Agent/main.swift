import AppKit
import UserNotifications

// launchd keeps this helper app alive. It is in Theseus.app's Contents/Library/LoginItems with Theseus's name and icon, so its
// notifications read as Theseus's.
let app = NSApplication.shared
let agent = Agent(store: .standard)
let stats = Stats()
let usageProbe = UsageProbe()
let clicks = NotificationClicks(theseus: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
UNUserNotificationCenter.current().delegate = clicks
Task { await agent.start() }
Task { await stats.start() }
Task { await usageProbe.start() }
app.run()
