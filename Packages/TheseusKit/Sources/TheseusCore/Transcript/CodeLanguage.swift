import Foundation

/// File extensions highlight.js does not take as language names or aliases.
private let languageExtensions = ["h": "objectivec", "m": "objectivec", "command": "bash", "entitlements": "xml", "htm": "xml"]

/// The name highlight.js may know a file's language by: its extension, or the language that extension stands for.
public func codeLanguage(ofFile path: String) -> String? {
  let ext = URL(filePath: path).pathExtension.lowercased()
  return ext.isEmpty ? nil : languageExtensions[ext] ?? ext
}

/// The language an output reads as: JSON that parses, a unified diff, an XML document, or else the output grammar's errors, warnings and paths.
public func codeLanguage(ofOutput text: String) -> String? {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard let first = trimmed.first, let last = trimmed.last else { return nil }

  if (first == "{" && last == "}") || (first == "[" && last == "]") {
    do {
      _ = try JSONSerialization.jsonObject(with: Data(trimmed.utf8))
      return "json"
    } catch {
      // Bracketed text that isn't JSON is an expected miss; the checks below read it.
    }
  }

  if trimmed.hasPrefix("diff --git ") || trimmed.contains("\ndiff --git ") || (trimmed.contains("\n+++ ") && trimmed.contains("\n@@ -")) { return "diff" }

  let start = trimmed.prefix(9).lowercased()

  if ["<?xml", "<!doctype", "<html", "<svg", "<plist"].contains(where: start.hasPrefix) { return "xml" }

  return "output"
}
