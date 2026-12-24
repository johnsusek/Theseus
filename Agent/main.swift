import AppKit
import AppletConversations
import UserNotifications

// launchd keeps this helper app alive. It is in Theseus.app's Contents/Library/LoginItems with Theseus's name and icon, so its
// notifications read as Theseus's, and it hosts the applets in the Dock and their Claude panels.
let app = NSApplication.shared
let agent = Agent(store: .standard)
let stats = Stats()
let usageProbe = UsageProbe()
let applets = AppletAgent(helper: Bundle.main.bundleURL)
let clicks = NotificationClicks(theseus: applets.theseus)
UNUserNotificationCenter.current().delegate = clicks
app.mainMenu = applets.mainMenu
applets.start()
Task { await agent.start() }
Task { await stats.start() }
Task { await usageProbe.start() }
app.run()
