import AppKit
import Testing

@MainActor
struct CodeHighlighterTests {
  func color(of word: String, in text: NSAttributedString) -> NSColor? {
    text.attribute(.foregroundColor, at: (text.string as NSString).range(of: word).location, effectiveRange: nil) as? NSColor
  }

  func colored(_ code: String, _ language: String?) -> NSAttributedString {
    let lines = CodeHighlighter.lines(code.components(separatedBy: "\n"), language: language, font: .monospacedSystemFont(ofSize: 12, weight: .regular), color: .labelColor)
    let text = NSMutableAttributedString()

    for (index, line) in lines.enumerated() {
      if index > 0 { text.append(NSAttributedString(string: "\n")) }

      text.append(line)
    }

    return text
  }

  @Test func filesAreKnownByExtensionOrAlias() {
    #expect(CodeHighlighter.language(ofFile: "/tmp/a.py") == "py")
    #expect(CodeHighlighter.language(ofFile: "Theseus.h") == "objectivec")
    #expect(CodeHighlighter.language(ofFile: "Makefile") == nil)
    #expect(colored("def run():\n  pass", "py").attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != .labelColor)
  }

  @Test func outputsReadAsJSONDiffXMLOrOutput() {
    #expect(CodeHighlighter.language(ofOutput: "  {\"a\": [1, 2]}\n") == "json")
    #expect(CodeHighlighter.language(ofOutput: "[1/3] Compiling [debug]") == "output")
    #expect(CodeHighlighter.language(ofOutput: "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b") == "diff")
    #expect(CodeHighlighter.language(ofOutput: "<?xml version=\"1.0\"?><plist/>") == "xml")
    #expect(CodeHighlighter.language(ofOutput: "\n") == nil)
  }

  @Test func codeIsColoredAndPlainTextKeepsItsColor() {
    let text = colored("let name = \"x\" // note", "swift")

    #expect(color(of: "let", in: text) != .labelColor)
    #expect(color(of: "name", in: text) == .labelColor)
    #expect(color(of: "note", in: text) != color(of: "let", in: text))
    #expect(color(of: "let", in: colored("let a", "no-such-language")) == .labelColor)
  }

  @Test func outputColorsErrorsWarningsAndPaths() {
    let text = colored("Sources/App.swift:12:3: error: no member\nwarning: unused\nsee /tmp/log.txt", "output")

    #expect(color(of: "error", in: text) != .labelColor)
    #expect(color(of: "warning", in: text) != color(of: "error", in: text))
    #expect(color(of: "/tmp/log.txt", in: text) != .labelColor)
    #expect(color(of: "Sources", in: text) != .labelColor)
    #expect(color(of: "no member", in: text) == .labelColor)
  }

  @Test func eachSideOfADiffIsColoredOnItsOwn() {
    let body = TranscriptRenderer().permissionBody(.diff([" a = 1", "-s = \"open", "+t = 2"], language: "python"))

    #expect(color(of: "t =", in: body) == .labelColor)
    #expect(color(of: "2", in: body) != .labelColor)
  }
}
