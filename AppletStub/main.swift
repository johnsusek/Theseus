import AppKit

// An applet bundle's executable: loads the shell from the Theseus that wrote the bundle and hands it the process.
let info = Bundle.main.infoDictionary ?? [:]
let theseus = info["TheseusPath"] as? String ?? ""
let shell = theseus + "/Contents/Frameworks/TheseusAppletShell.framework/TheseusAppletShell"

guard let handle = dlopen(shell, RTLD_NOW), let entry = dlsym(handle, "TheseusAppletShellMain") else {
  NSLog("AppletStub: %@", String(cString: dlerror()))
  NSApplication.shared.setActivationPolicy(.regular)
  NSApp.activate()

  let alert = NSAlert()

  alert.messageText = info["TheseusMissing"] as? String ?? theseus
  alert.runModal()
  exit(1)
}

exit(unsafeBitCast(entry, to: (@convention(c) () -> Int32).self)())
