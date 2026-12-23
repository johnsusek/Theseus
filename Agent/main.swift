import AppletHost
import Foundation

// launchd keeps this process alive; it lives inside Theseus.app, so notifications come from Theseus.
let agent = Agent(store: .standard)
let stats = Stats()
let usageProbe = UsageProbe()
let applets = AppletHostService(theseus: Bundle.main.bundleURL)
applets.start()
Task { await agent.start() }
Task { await stats.start() }
Task { await usageProbe.start() }
dispatchMain()
