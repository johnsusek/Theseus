import Foundation

/// A line on standard error, which the tab keeps as the artifact's console.
func report(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
