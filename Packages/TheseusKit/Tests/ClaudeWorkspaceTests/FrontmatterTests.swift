import ClaudeWorkspace
import Testing

@Suite struct FrontmatterTests {
  @Test func readsQuotedValuesAndNestedPairs() {
    let fields = frontmatter(of: "---\nname: \"a \\\"b\\\"\"\nother: 'it''s'\nmetadata:\n  type: user\n---\nbody")

    #expect(fields["name"] == "a \"b\"")
    #expect(fields["other"] == "it's")
    #expect(fields["metadata.type"] == "user")
  }

  @Test func readsBlockScalars() {
    let fields = frontmatter(of: "---\nfolded: >\n  one\n  two\n\n  three\nliteral: |\n  first\n  second\nafter: x\n---")

    #expect(fields["folded"] == "one two\nthree")
    #expect(fields["literal"] == "first\nsecond")
    #expect(fields["after"] == "x")
  }

  @Test func readsBothListForms() {
    let fields = frontmatter(of: "---\ninline: [a, \"b\"]\ndashes:\n  - one\n  - 'two'\ntop:\n- three\nafter: y\n---")

    #expect(fields["inline"] == "a, b")
    #expect(fields["dashes"] == "one, two")
    #expect(fields["top"] == "three")
    #expect(fields["after"] == "y")
  }

  @Test func keepsArgumentHintsAsWritten() {
    let fields = frontmatter(of: "---\nargument-hint: [interval] [prompt]\nphrase: [issue number]\nsingle: [file]\n---")

    #expect(fields["argument-hint"] == "[interval] [prompt]")
    #expect(fields["phrase"] == "[issue number]")
    #expect(fields["single"] == "file")
  }
}
