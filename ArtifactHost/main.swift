import AppKit
import ArtifactWire

// Usage: ArtifactHost <frame memory file>
// Runs one native artifact for a Viewer tab: loads the dylibs Theseus compiles, draws the view into the frame memory and replays the
// tab's input. Messages arrive as JSON lines on standard input and leave on standard output.

guard CommandLine.arguments.count == 2 else {
  FileHandle.standardError.write(Data("usage: ArtifactHost <frame memory file>\n".utf8))
  exit(64)
}

// The artifact's own prints join the helper's on standard error, so standard output carries messages alone.
let messages = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
dup2(STDERR_FILENO, STDOUT_FILENO)
setlinebuf(stdout)

let memory: FrameMemory

do {
  memory = try FrameMemory(path: CommandLine.arguments[1])
} catch {
  report("The frame memory could not be mapped: \(error.localizedDescription)")
  exit(1)
}

let app = HelperApplication.shared
app.setActivationPolicy(.accessory)

let stage = Stage(memory: memory) { message in
  do {
    try messages.write(contentsOf: try wireLine(message))
  } catch {
    report("A message to Theseus could not be written: \(error.localizedDescription)")
  }
}

// A control that tracks the mouse holds the main thread until the button comes up, so the lines are read on a thread of their own.
Thread.detachNewThread {
  let decoder = JSONDecoder()

  while let line = readLine() {
    let message: HostMessage

    do {
      message = try decoder.decode(HostMessage.self, from: Data(line.utf8))
    } catch {
      report("An unreadable message was skipped: \(error.localizedDescription)")
      continue
    }

    DispatchQueue.main.async { MainActor.assumeIsolated { stage.handle(message) } }
  }

  // Theseus closed the pipe or quit.
  exit(0)
}

stage.announce()
app.run()
