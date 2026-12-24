import AppKit
import ClaudeEngine
import TheseusUI

/// A page Claude's page tools drive: a web page in the Viewer, or an applet's scene. It holds only what differs between
/// the two; `PageTools` decodes the arguments, runs the actions and writes the replies around what the page returns.
@MainActor
package protocol ToolPage {
  /// The first line of read_page and get_page_text.
  var heading: String { get }
  var wording: PageWording { get }

  /// The elements as read_page prints them, `depth` levels below `ref` or the top, and whether they were cut at `limit` characters.
  func tree(interactiveOnly: Bool, depth: Int?, under ref: Int?, limit: Int) async throws -> (text: String, isCut: Bool)
  /// One line for each element whose name holds `query`.
  func find(_ query: String) async throws -> [String]
  /// The readable text, and whether it was cut at `limit` characters.
  func pageText(limit: Int) async throws -> (text: String, isCut: Bool)
  /// Runs an input and returns its summary followed by what it changed.
  func acting(_ input: () async throws -> String) async throws -> String
  /// Clicks an element or a point and says what was clicked, or answers in a sentence of its own.
  func click(_ target: PageTarget, clicks: Int, isRight: Bool, modifiers: NSEvent.ModifierFlags) async throws -> PageClick
  func press(_ strokes: [KeyStroke]) async throws
  func drag(from start: CGPoint, to end: CGPoint) async throws
  /// Scrolls what is under `point`, or what the page scrolls without one, and says how it went.
  func scroll(at point: CGPoint?, by offset: CGVector) async throws -> String
  /// Scrolls an element into view.
  func reveal(_ ref: Int) async throws
  /// The page, or `region` of it, as `PageTools.png` makes it.
  func picture(of region: CGRect?, scale: Double) async throws -> (image: HostToolImage, size: NSSize, scale: Double)
  /// Sets a control by ref and says what it holds now.
  func setControl(_ ref: Int, to value: JSONValue) async throws -> String
  /// The newest `limit` lines of the console.
  func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) async throws -> String
}

/// The words of the replies that differ between page kinds.
package struct PageWording {
  /// The unit of coordinates and regions, and what a scaled screenshot's pixels are multiplied into: "page px" or "the tab's points".
  package let units: String
  /// What a screenshot's reply calls the picture, such as "Tab 3 as shown".
  package let pictured: String
  /// What follows a screenshot's width and height: "page px" or "in the tab's points".
  package let sized: String
  /// The subject of find's reply when nothing matches, such as "Nothing visible".
  package let unmatched: String
  /// The subject of the reply to a hover, such as "The browser".
  package let hoverer: String

  package init(units: String, pictured: String, sized: String, unmatched: String, hoverer: String) {
    self.units = units
    self.pictured = pictured
    self.sized = sized
    self.unmatched = unmatched
    self.hoverer = hoverer
  }
}

/// What a page says of a click: what it clicked, which `PageTools` writes after the click's verb, or a whole reply of its own.
package enum PageClick {
  case clicked(String)
  case said(String)
}

/// What a click names: an element by ref, or a point.
package enum PageTarget {
  case ref(Int)
  case point(CGPoint)
}
