import Foundation
import Testing

struct DesktopPictureFrameTests {
  let laptop = NSRect(x: 0, y: 0, width: 1728, height: 1117)
  let external = NSRect(x: -3200, y: 0, width: 3200, height: 1800)
  let visible = NSRect(x: 0, y: 70, width: 1728, height: 1014)
  let bench = CGSize(width: 1920, height: 1080)

  @Test func startsWhereThePictureWasLastTime() {
    let last = NSRect(x: -3180, y: 20, width: 917, height: 516)
    #expect(DesktopPictureFrame.start(last: last, screens: [laptop, external], visible: visible, desktop: bench) == last)
  }

  @Test func startsInTheMainScreensCornerWhenTheLastScreenIsGone() {
    let last = NSRect(x: -3180, y: 20, width: 917, height: 516)
    let start = DesktopPictureFrame.start(last: last, screens: [laptop], visible: visible, desktop: bench)
    #expect(start == NSRect(x: 1276, y: 90, width: 432, height: 243))
    #expect(visible.contains(start))
  }

  @Test func firstShowingTakesTheDesktopsShape() {
    let start = DesktopPictureFrame.start(last: nil, screens: [laptop], visible: visible, desktop: CGSize(width: 1920, height: 1200))
    #expect(start.size == CGSize(width: 432, height: 270))
    #expect(start.maxX == visible.maxX - 20 && start.minY == visible.minY + 20)
  }

  @Test func neverStartsEmpty() {
    let unknown = DesktopPictureFrame.start(last: nil, screens: [laptop], visible: visible, desktop: nil)
    let broken = DesktopPictureFrame.start(last: .zero, screens: [laptop], visible: visible, desktop: .zero)
    #expect(unknown.size == CGSize(width: 432, height: 243))
    #expect(broken == unknown)
  }
}
