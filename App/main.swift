import AppKit

// Open project windows come back on every launch, whatever the system's "Close windows when quitting an application" setting says.
UserDefaults.standard.set(true, forKey: "NSQuitAlwaysKeepsWindows")

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
