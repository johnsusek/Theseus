import Foundation

/// What Theseus tells a native artifact's helper, one JSON line each on the helper's standard input.
public enum HostMessage: Codable, Sendable {
  /// Loads a compiled artifact and shows its view in place of the one before.
  case load(dylib: String, generation: Int)
  /// The tab's size in points and the scale of the screen it is on.
  case resize(width: Double, height: Double, scale: Double)
  case appearance(isDark: Bool)
  /// Whether anyone can see the tab. A helper nobody sees draws nothing.
  case visible(Bool)
  /// Where the tab is on screen, so menus, popovers and sheets open over it; nil parks the helper window off screen.
  case place(Placement?)
  /// Closes the popovers and menu that are open, as a click in another app would.
  case dismiss
  case mouse(MouseInput)
  case key(KeyInput)
  case scroll(ScrollInput)
  /// Asks for the view's accessibility elements; the answer carries `request`.
  case readTree(request: Int)
  /// Sets the value of the element a tree named by `ref`; the answer carries `request`. For a pop-up button or menu button, the
  /// value is the title of the menu item to pick.
  case setValue(request: Int, ref: Int, value: String)
  /// Presses the element a tree named by `ref`, such as an item of an open menu; the answer is a `valueSet` carrying `request`.
  case press(request: Int, ref: Int)
  /// Asks for a frame of the view as it is now, drawn even while nobody sees the tab; the answer carries `request`.
  case capture(request: Int)
}

/// What the helper tells Theseus, one JSON line each on the helper's standard output.
public enum HelperMessage: Codable, Sendable {
  /// The helper has mapped the frame memory and takes messages.
  case ready
  /// A load ended: the view shows, or `failure` says why it does not.
  case loaded(generation: Int, failure: String?)
  case frame(Frame)
  case tree(request: Int, elements: [TreeElement])
  /// A value was set, or `failure` says why not. `value` is what the element holds now.
  case valueSet(request: Int, value: String, failure: String?)
  case captured(request: Int, frame: Frame)
  /// Whether the right click before it opened a menu of the artifact's own.
  case contextMenu(shown: Bool)
  /// The user clicked a sheet, alert or other window of the artifact's own, which made the helper the active app; it has yielded
  /// activation so Theseus can take the front back.
  case yieldedFront
}

/// The artifact's top left corner in screen points, measured from the bottom left of the main display as AppKit does.
public struct Placement: Codable, Sendable, Equatable {
  public var x: Double
  public var top: Double

  public init(x: Double, top: Double) {
    self.x = x
    self.top = top
  }
}

/// One accessibility element of the view, in reading order. `ref` names it in later messages until the view is loaded again.
public struct TreeElement: Codable, Sendable, Equatable {
  public var ref: Int
  /// How many elements contain it.
  public var depth: Int
  /// The accessibility role without its AX prefix, such as Button or TextField.
  public var role: String
  public var label: String
  public var value: String
  /// Its frame in points, measured from the view's top left corner.
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double
  public var isEnabled: Bool
  public var isFocused: Bool

  public init(ref: Int, depth: Int, role: String, label: String, value: String, x: Double, y: Double, width: Double, height: Double, isEnabled: Bool, isFocused: Bool) {
    self.ref = ref
    self.depth = depth
    self.role = role
    self.label = label
    self.value = value
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.isEnabled = isEnabled
    self.isFocused = isFocused
  }
}

/// A mouse event at a point measured from the view's top left corner.
public struct MouseInput: Codable, Sendable {
  public enum Phase: String, Codable, Sendable {
    case down, dragged, up, moved
  }

  public var phase: Phase
  public var x: Double
  public var y: Double
  public var clicks: Int
  public var isRight: Bool
  /// `NSEvent.ModifierFlags` as its raw value.
  public var modifiers: UInt

  public init(phase: Phase, x: Double, y: Double, clicks: Int = 1, isRight: Bool = false, modifiers: UInt = 0) {
    self.phase = phase
    self.x = x
    self.y = y
    self.clicks = clicks
    self.isRight = isRight
    self.modifiers = modifiers
  }
}

public struct KeyInput: Codable, Sendable {
  public var isDown: Bool
  public var characters: String
  public var charactersIgnoringModifiers: String
  public var keyCode: UInt16
  public var modifiers: UInt
  public var isRepeat: Bool

  public init(isDown: Bool, characters: String, charactersIgnoringModifiers: String, keyCode: UInt16, modifiers: UInt = 0, isRepeat: Bool = false) {
    self.isDown = isDown
    self.characters = characters
    self.charactersIgnoringModifiers = charactersIgnoringModifiers
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.isRepeat = isRepeat
  }
}

/// Moves what scrolls under a point, measured from the view's top left corner, by `deltaX` and `deltaY` points; a positive `deltaY` goes down the document.
public struct ScrollInput: Codable, Sendable {
  public var x: Double
  public var y: Double
  public var deltaX: Double
  public var deltaY: Double

  public init(x: Double, y: Double, deltaX: Double, deltaY: Double) {
    self.x = x
    self.y = y
    self.deltaX = deltaX
    self.deltaY = deltaY
  }
}

/// A rendered frame waiting in one of the two slots of the frame memory.
public struct Frame: Codable, Sendable {
  public var number: Int
  public var slot: Int
  public var width: Int
  public var height: Int
  public var scale: Double
  /// The artifact generation the frame shows.
  public var generation: Int

  public init(number: Int, slot: Int, width: Int, height: Int, scale: Double, generation: Int) {
    self.number = number
    self.slot = slot
    self.width = width
    self.height = height
    self.scale = scale
    self.generation = generation
  }
}

/// One message as a JSON line.
public func wireLine<Message: Encodable>(_ message: Message) throws -> Data {
  var data = try JSONEncoder().encode(message)
  data.append(10)
  return data
}
