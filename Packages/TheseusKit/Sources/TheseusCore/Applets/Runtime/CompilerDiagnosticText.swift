extension [CompilerDiagnostic] {
  /// The compiler's errors as tool text, file:line first.
  package var toolText: String {
    map { error in (error.file.map { "\($0.path)\(error.line.map { ":\($0)" } ?? ""): " } ?? "") + error.message }.joined(separator: "\n")
  }
}
