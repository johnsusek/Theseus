import ClaudeEngine
import ClaudeWorkspace
import SwiftUI

/// A tree with every element the desktop table lists, in the shape Claude Code 2.1.327 sends, for drawing without a CLI.
private let sampleTree = #"""
{"type":"Box","props":{"flexDirection":"column","gap":1,"padding":1},"children":[
  {"type":"Text","children":["Plain, ",{"type":"Text","props":{"bold":true,"weight":"semibold"},"children":["bold"]},", ",{"type":"Text","props":{"italic":true},"children":["italic"]}," and ",{"type":"Text","props":{"color":"claude"},"children":["claude"]}," runs that wrap when the pane is narrow."]},
  {"type":"Box","props":{"flexDirection":"row","gap":1,"alignItems":"center"},"children":[
    {"type":"Button","props":{"key":"inc","label":"Count","variant":"primary"},"press":{"plugin":"demo","handle":1}},
    {"type":"Button","props":{"key":"reset","label":"Reset"},"press":{"plugin":"demo","handle":2}},
    {"type":"Text","props":{"color":"green"},"children":["count ","3"]}]},
  {"type":"Input","props":{"key":"name","placeholder":"Your name, then Return"},"press":{"plugin":"demo","handle":3}},
  {"type":"Select","props":{"key":"flavor","options":[{"value":"vanilla","label":"Vanilla"},{"value":"mint","label":"Mint"}],"value":"mint"},"press":{"plugin":"demo","handle":4}},
  {"type":"Markdown","props":{"text":"Hello **stranger**, you picked *mint*."}},
  {"type":"Code","props":{"source":"func greet() -> String {\n  \"Hello\"\n}","language":"swift","path":"Greeting.swift"}},
  {"type":"Code","props":{"source":" let count = 0\n-let flavor = \"vanilla\"\n+let flavor = \"mint\"","format":"diff"}},
  {"type":"Svg","props":{"source":"<svg xmlns='http://www.w3.org/2000/svg' width='120' height='40'><rect width='120' height='40' rx='8' fill='#d97757'/></svg>","alt":"Badge","width":120,"height":40}},
  {"type":"Progress","props":{"label":"Upload","value":4,"max":10,"valueText":"4 of 10"}},
  {"type":"Box","props":{"borderStyle":"round","borderColor":"blue","padding":1,"justifyContent":"space-between"},"children":[{"type":"Text","children":["Bordered box"]},{"type":"Text","props":{"color":"warning"},"children":["right edge"]}]},
  {"type":"Link","props":{"href":"https://code.claude.com","label":"Claude Code"}},
  {"type":"Client","props":{}}
]}
"""#

#Preview("Mod elements") {
  let node: ModNode? = {
    do {
      return ModNode(try JSONValue(parsing: Data(sampleTree.utf8)))
    } catch {
      print("The sample tree did not parse: \(error)")
      return nil
    }
  }()

  ScrollView {
    if let node { ModNodeView(node: node, context: ModContext(surface: nil, paneId: "preview")).padding(16) }
  }
  .frame(width: 420, height: 640)
}
