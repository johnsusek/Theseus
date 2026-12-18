import ClaudeEngine
import ClaudeWorkspace
import SwiftUI

/// Where a pane's controls send what the user does.
struct ModContext {
  let surface: ModSurface?
  let paneId: String
}

/// One node of a mod's tree, drawn as the desktop surface draws it, with stock controls. An element Theseus does not draw shows a
/// placeholder naming it.
struct ModNodeView: View {
  let node: ModNode
  let context: ModContext

  var body: some View {
    if node["display"]?.string != "none" {
      element
        // An Svg's width and height are points, which it sets itself.
        .modifier(ModFrame(props: node.type == "Svg" ? node.props.filter { !["width", "height"].contains($0.key) } : node.props))
        .layoutValue(key: FlexItemKey.self, value: flexItem)
    }
  }

  @ViewBuilder private var element: some View {
    switch node.type {
    case "Box": ModBox(node: node, context: context)
    case "Text", "span", "b", "div": ModTextNode(node: node, context: context)
    case "Button": ModButton(node: node, context: context)
    case "Input": ModInput(node: node, context: context)
    case "Select": ModSelect(node: node, context: context)
    case "Link": ModLink(node: node, context: context)
    case "Code": ModCode(node: node)
    case "Markdown": ModMarkdown(node: node, context: context)
    case "Svg": ModSvg(node: node)
    case "Progress": ModProgress(node: node)
    default: ModPlaceholder(type: node.type)
    }
  }

  private var flexItem: FlexItem {
    var item = FlexItem(grow: node["flexGrow"]?.number ?? 0, shrink: node["flexShrink"]?.number ?? 1, alignSelf: node["alignSelf"]?.string, width: ModStyle.percent(node["width"]), height: ModStyle.percent(node["height"]))

    if node["position"]?.string == "absolute" { item.absolute = FlexItem.Offsets(left: ModStyle.across(node["left"]), top: ModStyle.down(node["top"]), right: ModStyle.across(node["right"]), bottom: ModStyle.down(node["bottom"])) }

    return item
  }
}

/// Sizes and outer margin, which any element may set.
private struct ModFrame: ViewModifier {
  let props: [String: JSONValue]

  func body(content: Content) -> some View {
    content
      .frame(width: ModStyle.across(props["width"]), height: ModStyle.down(props["height"]))
      .frame(minWidth: ModStyle.across(props["minWidth"]), maxWidth: ModStyle.across(props["maxWidth"]), minHeight: ModStyle.down(props["minHeight"]), maxHeight: ModStyle.down(props["maxHeight"]), alignment: .topLeading)
      .padding(ModStyle.edges(props, "margin"))
  }
}

/// A flex container with its padding, background and border.
struct ModBox: View {
  let node: ModNode
  let context: ModContext

  var body: some View {
    let direction = node["flexDirection"]?.string ?? "row"
    let isRow = direction.hasPrefix("row")
    let gap = node["gap"]
    let columnGap = ModStyle.across(node["columnGap"] ?? gap, steps: ModStyle.gapSteps)
    let rowGap = ModStyle.down(node["rowGap"] ?? gap, steps: ModStyle.gapSteps)
    // Desktop spaces a row of buttons that sets no gap.
    let buttonRow = isRow && gap == nil && node["columnGap"] == nil && node.children.contains { if case .node(let child) = $0 { child.type == "Button" } else { false } }
    let mainGap = isRow ? (buttonRow ? ModStyle.gapSteps["xs"] ?? 0 : columnGap ?? 0) : rowGap ?? 0
    let layout = FlexLayout(isRow: isRow, isReversed: direction.hasSuffix("-reverse"), mainGap: mainGap, crossGap: (isRow ? rowGap : columnGap) ?? 0, justify: node["justifyContent"]?.string ?? "flex-start", align: node["alignItems"]?.string ?? "stretch", wraps: node["flexWrap"]?.string == "wrap")
    let border = node["borderStyle"]?.string
    let shape = RoundedRectangle(cornerRadius: border == "round" ? 8 : border == nil ? 0 : 4)

    scrolled(layout {
      ForEach(node.children.indices, id: \.self) { index in
        switch node.children[index] {
        case .text(let text): Text(text)
        case .node(let child): ModNodeView(node: child, context: context)
        }
      }
    })
    .padding(ModStyle.edges(node.props, "padding"))
    .background(ModStyle.color(node["backgroundColor"]) ?? .clear, in: shape)
    .overlay {
      if border != nil { shape.strokeBorder(node["borderDimColor"]?.bool == true ? Color(nsColor: .tertiaryLabelColor) : ModStyle.color(node["borderColor"]) ?? Color(nsColor: .separatorColor), lineWidth: 1) }
    }
    .clips(node["overflow"]?.string == "hidden")
  }

  @ViewBuilder private func scrolled(_ content: some View) -> some View {
    if node["overflowX"]?.string == "scroll" {
      ScrollView(.horizontal) { content }
    } else {
      content
    }
  }
}

private extension View {
  @ViewBuilder func clips(_ clips: Bool) -> some View {
    if clips { clipped() } else { self }
  }
}

/// A Text element: its strings and nested text elements as one `Text`, so wrapping runs across them. A Text holding anything else
/// lays its children out as a row.
struct ModTextNode: View {
  let node: ModNode
  let context: ModContext

  var body: some View {
    if ModRichText.isText(node) {
      let text = Text(ModRichText.attributed(node, style: ModRichText.Style()))

      switch node["wrap"]?.string {
      case "truncate", "truncate-end": text.lineLimit(1).truncationMode(.tail)
      case "truncate-middle": text.lineLimit(1).truncationMode(.middle)
      case "truncate-start": text.lineLimit(1).truncationMode(.head)
      default: text.lineLimit(node["maxLines"]?.int)
      }
    } else {
      ModBox(node: ModNode(type: "Box", children: node.children), context: context)
    }
  }
}

/// What Theseus draws for an element it can't draw yet.
struct ModPlaceholder: View {
  let type: String

  var body: some View {
    Text(String(localized: .modUnsupported(element: type)))
      .foregroundStyle(.secondary)
      .padding(8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
  }
}
