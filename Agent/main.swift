import Foundation

// launchd keeps this process alive; it lives inside Theseus.app, so notifications come from Theseus.
let agent = Agent(store: .standard)
Task { await agent.start() }
dispatchMain()
