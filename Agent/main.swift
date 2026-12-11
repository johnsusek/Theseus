import Foundation

// launchd keeps this process alive; it lives inside Theseus.app, so notifications come from Theseus.
let agent = Agent(store: .standard)
let stats = Stats()
Task { await agent.start() }
Task { await stats.start() }
dispatchMain()
