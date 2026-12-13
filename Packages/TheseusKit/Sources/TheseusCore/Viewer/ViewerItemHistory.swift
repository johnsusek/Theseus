import ClaudeWorkspace
import Foundation

/// Entries a conversation keeps even after their pages unload, and the start page's transcript content.
public struct ViewerItemHistory {
  public private(set) var opened: [ViewerEntry] = []
  private var places: [String: ViewerEntry] = [:]
  private var keptItems: [ViewerItem] = []
  private var imageItems: [ViewerImage] = []
  private var keptNeedsUpdate = true
  private var imagesNeedUpdate = true

  public init() {}

  public func place(for id: String) -> ViewerEntry? { places[id] }

  public mutating func setPlace(_ entry: ViewerEntry) { places[entry.id] = entry }

  public mutating func invalidateTranscript() {
    keptNeedsUpdate = true
    imagesNeedUpdate = true
  }

  public mutating func restoreOpened(_ saved: [ViewerEntry]) {
    let savedIds = Set(saved.map(\.id))
    opened = saved + opened.filter { !savedIds.contains($0.id) }
    keptNeedsUpdate = true
  }

  public mutating func kept(in transcript: @autoclosure () -> Transcript?, folder: @autoclosure () -> URL) -> [ViewerItem] {
    if keptNeedsUpdate, let transcript = transcript() {
      keptItems = ViewerItems.kept(in: transcript, opened: opened, folder: folder())
      keptNeedsUpdate = false
    }

    return keptItems
  }

  public mutating func images(in transcript: @autoclosure () -> Transcript?) -> [ViewerImage] {
    if imagesNeedUpdate, let transcript = transcript() {
      imageItems = ViewerItems.images(in: transcript)
      imagesNeedUpdate = false
    }

    return imageItems
  }

  public mutating func item(_ id: String, in transcript: @autoclosure () -> Transcript?, folder: @autoclosure () -> URL) -> ViewerItem? {
    let place = places[id]

    guard var item = kept(in: transcript(), folder: folder()).first(where: { $0.id == id }) else {
      return place.map { ViewerItem(id: id, kind: ViewerItems.kind(of: id), origin: .browser, address: $0.address, title: $0.title) }
    }

    if let place, !place.address.isEmpty {
      item.address = place.address
      item.title = place.title
    }

    return item
  }

  @discardableResult
  public mutating func keep(_ entry: ViewerEntry, in transcript: @autoclosure () -> Transcript?, folder: @autoclosure () -> URL) -> Bool {
    guard !kept(in: transcript(), folder: folder()).contains(where: { $0.id == entry.id }) else { return false }

    opened.append(entry)
    keptItems.append(ViewerItem(id: entry.id, kind: ViewerItems.kind(of: entry.id), origin: .opened, address: entry.address, title: entry.title))
    return true
  }

  public mutating func rename(_ id: String, to entry: ViewerEntry) {
    setPlace(entry)
    ViewerItems.rename(id, to: entry, opened: &opened, kept: &keptItems)
  }

  @discardableResult
  public mutating func remember(_ entry: ViewerEntry) -> Bool {
    let index = opened.firstIndex(where: { $0.id == entry.id })
    guard places[entry.id] != entry || index.map({ opened[$0] != entry }) == true else { return false }

    setPlace(entry)

    if let index { opened[index] = entry }

    return true
  }
}
