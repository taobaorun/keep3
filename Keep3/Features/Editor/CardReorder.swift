import AppKit
import SwiftUI

struct CardLayout: Equatable {
  static let spacing: CGFloat = 11
  let height: CGFloat
  let expanded: Int?
  var slots = Keep3State.maximumItemCount

  func height(at index: Int) -> CGFloat {
    let others = CGFloat(slots - 1)
    let total = max(0, height - Self.spacing * others)
    let compact = min(78, total * 0.2)
    guard let expanded else { return total / CGFloat(slots) }
    return expanded == index ? total - compact * others : compact
  }

  func top(at index: Int) -> CGFloat {
    (0..<index).reduce(CGFloat.zero) { $0 + height(at: $1) + Self.spacing }
  }

  // The card keeps its own height. Moving down crosses the trailing edges of
  // its neighbours, while moving up crosses their leading edges.
  func landingOffset(from source: Int, to target: Int) -> CGFloat {
    let delta = top(at: target) - top(at: source)
    return target > source ? delta + height(at: target) - height(at: source) : delta
  }
}

/// One drag uses the original geometry throughout. Only mouse-up changes the document.
struct CardReorder {
  let id: UUID
  let source: Int
  let count: Int
  let layout: CardLayout
  private(set) var destination: Int
  private(set) var offset: CGFloat = 0

  init(id: UUID, source: Int, count: Int, layout: CardLayout) {
    self.id = id
    self.source = source
    self.count = count
    self.layout = layout
    destination = source
  }

  func displacement(at index: Int) -> CGFloat {
    if index == source { return offset }
    let distance = layout.height(at: source) + CardLayout.spacing
    if index > source && index <= destination { return -distance }
    if index < source && index >= destination { return distance }
    return 0
  }

  @discardableResult
  mutating func track(_ translation: CGFloat) -> Bool {
    let before = destination
    // Hysteresis keeps a stationary hand near the midpoint from flipping slots.
    let slop: CGFloat = 4
    while destination + 1 < count && translation > midpoint(after: destination) + slop {
      destination += 1
    }
    while destination > 0 && translation < midpoint(after: destination - 1) - slop {
      destination -= 1
    }
    let limited = translation.clamped(to: landingOffset(0)...landingOffset(count - 1))
    let extra = translation - limited
    offset = limited + extra / (3 + abs(extra) / 12)
    return before != destination
  }

  private func midpoint(after index: Int) -> CGFloat {
    (landingOffset(index) + landingOffset(index + 1)) / 2
  }

  private func landingOffset(_ index: Int) -> CGFloat {
    layout.landingOffset(from: source, to: index)
  }
}

enum CardDragAxis {
  case horizontal
  case vertical

  // Ambiguous diagonals need a little more travel. Favour sorting over an accidental archive.
  static func lock(for offset: CGSize) -> Self? {
    let x = abs(offset.width)
    let y = abs(offset.height)
    guard max(x, y) >= 5 else { return nil }
    if x > y * 1.3 { return .horizontal }
    if y > x * 1.3 || max(x, y) >= 14 { return .vertical }
    return nil
  }
}

/// A horizontal pull can always be reversed before the pointer is released.
struct CardPull {
  let id: UUID
  let source: Int
  let width: CGFloat
  private(set) var offset: CGFloat = 0
  private var signalled = false

  var threshold: CGFloat { (width * 0.25).clamped(to: 132...220) }
  var progress: CGFloat { min(1, abs(offset) / threshold) }
  var ready: Bool { abs(offset) >= threshold }
  var direction: CGFloat { offset < 0 ? -1 : 1 }
  var exitEdge: Edge { offset < 0 ? .leading : .trailing }
  var angle: Double { Double(direction * progress) * 1.6 }

  init(id: UUID, source: Int, width: CGFloat) {
    self.id = id
    self.source = source
    self.width = width
  }

  @discardableResult
  mutating func track(_ translation: CGFloat) -> Bool {
    offset = translation.clamped(to: -width...width)
    guard ready, !signalled else { return false }
    signalled = true
    return true
  }

  func shouldArchive(onRelease translation: CGFloat) -> Bool {
    ready && translation * direction >= threshold
  }
}

enum CardDrag {
  case reorder(CardReorder)
  case pull(CardPull)

  var reorder: CardReorder? {
    if case .reorder(let value) = self { return value }
    return nil
  }

  var pull: CardPull? {
    if case .pull(let value) = self { return value }
    return nil
  }
}

/// Track in window coordinates so the card can move underneath the pointer.
/// Only non-editing regions install a handle.
struct CardDragHandle: NSViewRepresentable {
  enum Change {
    case click
    case move(CardDragAxis, CGFloat)
    case release(CardDragAxis, CGFloat)
    case cancel
  }

  let onChange: (Change) -> Void

  func makeNSView(context: Context) -> HandleView {
    let view = HandleView()
    view.onChange = onChange
    return view
  }

  func updateNSView(_ view: HandleView, context: Context) {
    view.onChange = onChange
  }

  final class HandleView: NSView {
    var onChange: ((Change) -> Void)?
    private var origin: CGPoint?
    private var axis: CardDragAxis?
    private var escapeMonitor: Any?
    private static let cancellationEvents = [
      NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
      NSWindow.willStartLiveResizeNotification,
    ]

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
      addCursorRect(bounds, cursor: axis != nil ? .closedHand : .openHand)
    }

    override func mouseDown(with event: NSEvent) {
      if origin != nil { cancelOperation(nil) }
      origin = event.locationInWindow
    }

    private func translation(from origin: CGPoint, to event: NSEvent) -> CGSize {
      CGSize(
        width: event.locationInWindow.x - origin.x, height: origin.y - event.locationInWindow.y)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let origin else { return }
      let delta = translation(from: origin, to: event)
      if axis == nil {
        guard let locked = CardDragAxis.lock(for: delta) else { return }
        axis = locked
        beginTracking()
      }
      guard let axis else { return }
      onChange?(.move(axis, axis == .horizontal ? delta.width : delta.height))
    }

    override func mouseUp(with event: NSEvent) {
      guard let origin else { return }
      let delta = translation(from: origin, to: event)
      let change: Change
      if let axis {
        change = .release(axis, axis == .horizontal ? delta.width : delta.height)
      } else {
        change = max(abs(delta.width), abs(delta.height)) < 5 ? .click : .cancel
      }
      finishTracking()
      onChange?(change)
    }

    override func cancelOperation(_ sender: Any?) {
      guard origin != nil else { return }
      finishTracking()
      onChange?(.cancel)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil { cancelOperation(nil) }
      super.viewWillMove(toWindow: newWindow)
    }

    private func beginTracking() {
      guard let window else { return }
      window.invalidateCursorRects(for: self)
      NSCursor.closedHand.push()
      escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, event.keyCode == 53, event.window === self.window else { return event }
        self.cancelOperation(nil)
        return nil
      }
      for name in Self.cancellationEvents {
        NotificationCenter.default.addObserver(
          self, selector: #selector(cancelOperation(_:)), name: name, object: window)
      }
    }

    private func finishTracking() {
      origin = nil
      axis = nil
      guard let escapeMonitor else { return }
      NSEvent.removeMonitor(escapeMonitor)
      self.escapeMonitor = nil
      for name in Self.cancellationEvents {
        NotificationCenter.default.removeObserver(self, name: name, object: window)
      }
      NSCursor.pop()
      window?.invalidateCursorRects(for: self)
    }
  }
}
