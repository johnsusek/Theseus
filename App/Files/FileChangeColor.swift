import AppKit
import TheseusCore

extension FileChange {
  var color: NSColor {
    switch self {
      case .added: .systemGreen
      case .modified: .systemBlue
      case .deleted: .systemRed
      case .renamed: .systemPurple
    }
  }
}
