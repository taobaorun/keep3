import AppKit
import SwiftUI

enum TopSurfaceKeyboardCommand: Equatable, Sendable {
  case previous
  case next
  case surfaceUp
  case surfaceDown
  case dismiss
  case openItem

  init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
    let meaningfulModifiers = modifiers.intersection(
      .deviceIndependentFlagsMask
    ).subtracting([.capsLock, .numericPad, .function])
    guard meaningfulModifiers.isEmpty else {
      return nil
    }

    switch keyCode {
    case 123:
      self = .previous
    case 124:
      self = .next
    case 126:
      self = .surfaceUp
    case 125:
      self = .surfaceDown
    case 53:
      self = .dismiss
    case 36, 76:
      self = .openItem
    default:
      return nil
    }
  }
}

enum SurfaceFrameAnimationKind: Equatable, Sendable {
  case none
  case level
  case mediaTransient

  func animation(reduceMotion: Bool) -> Animation? {
    guard !reduceMotion else {
      return nil
    }
    switch self {
    case .none:
      return nil
    case .level, .mediaTransient:
      return .easeInOut(duration: 0.22)
    }
  }
}

enum TopSurfacePanelContent: Equatable {
  case focus(TopSurfaceContent)
  case media(MediaSurfacePayload)
  case calendar(CalendarSurfacePayload)

  var level: SurfaceLevel {
    switch self {
    case .focus(let content): content.level
    case .media(let payload): payload.level
    case .calendar(let payload): payload.level
    }
  }

  private var component: SurfaceComponentID {
    switch self {
    case .focus: .priorities
    case .media: .media
    case .calendar: .calendar
    }
  }

  private var transitionCause: SurfaceTransitionCause {
    switch self {
    case .focus(let content): content.navigationContext.transitionCause
    case .media(let payload): payload.navigationContext.transitionCause
    case .calendar(let payload): payload.navigationContext.transitionCause
    }
  }

  func frameAnimation(
    from previous: Self, keyboardNavigationActive: Bool
  ) -> SurfaceFrameAnimationKind {
    guard !keyboardNavigationActive else { return .none }
    if [.pointer, .gesture].contains(transitionCause),
      previous.level != level || previous.component != component
    {
      return .level
    }
    if case .media(let old) = previous, case .media(let new) = self,
      old.trackChangeDirection != new.trackChangeDirection || old.trackPeek != new.trackPeek
    {
      return .mediaTransient
    }
    return .none
  }

  var showsHoverEffect: Bool {
    switch self {
    case .focus(let content): content.isHovered && content.level != .expanded
    case .media(let payload): payload.isHovered && payload.level != .expanded
    case .calendar(let payload): payload.isHovered && payload.level != .expanded
    }
  }

  var keyboardNavigationGuidance: TopSurfaceKeyboardNavigationGuidance {
    switch self {
    case .focus(let content):
      return TopSurfaceKeyboardNavigationGuidance.priorities(
        itemCount: content.itemCount,
        level: content.level,
        hasAlternativeComponents: content.navigationContext
          .hasAlternative(to: .priorities)
      )
    case .media(let payload):
      return TopSurfaceKeyboardNavigationGuidance.media(
        capabilities: payload.session?.capabilities ?? [],
        level: payload.level,
        hasAlternativeComponents: payload.navigationContext
          .hasAlternative(to: .media)
      )
    case .calendar(let payload):
      return TopSurfaceKeyboardNavigationGuidance.calendar(
        level: payload.level,
        hasAlternativeComponents: payload.navigationContext
          .hasAlternative(to: .calendar)
      )
    }
  }
}

@MainActor
struct TopSurfaceActions {
  var onHoverChanged: (Bool) -> Void = { _ in }
  var onScroll: (SurfaceScrollEvent) -> Void = { _ in }
  var onActivateSurface: () -> Void = {}
  var onRequestKeyboardNavigation: () -> Void = {}
  var onSurfaceNavigation: (SurfaceGestureIntent) -> Void = { _ in }
  var onDismiss: () -> Void = {}
  var onBrowse: (TopSurfaceBrowseDirection) -> Void = { _ in }
  var onOpenItem: () -> Void = {}
  var onOpenKeep3: () -> Void = {}
  var onShowPriorities: () -> Void = {}
  var onHideTitle: () -> Void = {}
  var onMediaAction: (MediaSurfaceAction) -> Void = { _ in }

  func navigate(_ direction: TopSurfaceBrowseDirection, in content: TopSurfacePanelContent) {
    switch content {
    case .focus: onBrowse(direction)
    case .media: onMediaAction(direction == .previous ? .previous : .next)
    case .calendar: break
    }
  }

  func openItem(in content: TopSurfacePanelContent) {
    if case .focus = content { onOpenItem() }
    onDismiss()
  }
}

@MainActor
final class TopSurfaceKeyboardSession: ObservableObject {
  @Published private(set) var isActive = false
  private var restoration: TopSurfaceApplicationRestoration?

  func begin(restoration: TopSurfaceApplicationRestoration?) {
    guard !isActive else { return }
    self.restoration = restoration
    isActive = true
  }

  func finish(restoringApplication: Bool) -> TopSurfaceApplicationRestoration? {
    guard isActive else { return nil }
    let target = restoration
    restoration = nil
    isActive = false
    return restoringApplication ? target : nil
  }
}

struct TopSurfacePanelState: Equatable {
  let layout: SurfaceLayout
  let content: TopSurfacePanelContent
  let frameAnimationKind: SurfaceFrameAnimationKind

  var presentationStyle: TopSurfacePresentationStyle {
    layout.presentationStyle
  }
}

@MainActor
private final class TopSurfacePanelPresentation: ObservableObject {
  @Published private(set) var state: TopSurfacePanelState
  let actions: TopSurfaceActions
  let keyboard = TopSurfaceKeyboardSession()

  init(layout: SurfaceLayout, content: TopSurfacePanelContent, actions: TopSurfaceActions) {
    state = TopSurfacePanelState(layout: layout, content: content, frameAnimationKind: .none)
    self.actions = actions
  }

  func update(layout: SurfaceLayout, content: TopSurfacePanelContent) {
    let animation = content.frameAnimation(
      from: state.content, keyboardNavigationActive: keyboard.isActive
    )
    let next = TopSurfacePanelState(
      layout: layout, content: content, frameAnimationKind: animation
    )
    if state != next { state = next }
  }
}

@MainActor
final class TopSurfacePanel: NSPanel {
  override var canBecomeKey: Bool { isKeyboardNavigationActive }
  override var canBecomeMain: Bool { false }

  private let eventView: TopSurfaceEventView
  private let presentation: TopSurfacePanelPresentation
  private var keyboardEventMonitor: Any?

  var rendered: TopSurfacePanelState { presentation.state }
  var isKeyboardNavigationActive: Bool { presentation.keyboard.isActive }
  var renderedKeyboardNavigationGuidance: TopSurfaceKeyboardNavigationGuidance? {
    isKeyboardNavigationActive ? rendered.content.keyboardNavigationGuidance : nil
  }

  init(
    layout: SurfaceLayout,
    content: TopSurfacePanelContent,
    actions: TopSurfaceActions = .init()
  ) {
    presentation = TopSurfacePanelPresentation(layout: layout, content: content, actions: actions)
    eventView = TopSurfaceEventView(presentation: presentation)

    super.init(
      contentRect: layout.panelFrame,
      styleMask: [
        .borderless,
        .nonactivatingPanel,
        .utilityWindow,
        .hudWindow,
      ],
      backing: .buffered,
      defer: false
    )

    isFloatingPanel = true
    level = .mainMenu + 3
    collectionBehavior = [
      .canJoinAllSpaces,
      .fullScreenAuxiliary,
      .stationary,
      .ignoresCycle,
    ]
    becomesKeyOnlyIfNeeded = true
    hidesOnDeactivate = false
    canHide = false
    canBecomeVisibleWithoutLogin = false
    isReleasedWhenClosed = false
    isMovable = false
    isOpaque = false
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    backgroundColor = .clear
    hasShadow = rendered.presentationStyle.hasPanelShadow
    animationBehavior = .none

    eventView.autoresizingMask = [.width, .height]
    contentView = eventView
    sharingType = .readOnly
  }

  func update(layout: SurfaceLayout, content: TopSurfacePanelContent) {
    setFrame(layout.panelFrame, display: true)
    presentation.update(layout: layout, content: content)
    hasShadow = rendered.presentationStyle.hasPanelShadow
    // Updating the tracking area may synchronously request a new presentation.
    eventView.updateActiveFrame(layout.surfaceFrameInPanel)
  }

  func beginKeyboardNavigation(
    restoration: TopSurfaceApplicationRestoration? = nil,
    activateApplication: Bool = true
  ) {
    guard !isKeyboardNavigationActive else { return }
    presentation.keyboard.begin(restoration: restoration)
    becomesKeyOnlyIfNeeded = false
    if activateApplication {
      NSApp.activate()
    }
    if let guidance = renderedKeyboardNavigationGuidance {
      postKeyboardNavigationAnnouncement("键盘导航已启用。\(guidance.accessibilityInstructions)")
    }
    if keyboardEventMonitor == nil {
      keyboardEventMonitor = NSEvent.addLocalMonitorForEvents(
        matching: .keyDown
      ) { [weak self] event in
        guard let self else {
          return event
        }
        return self.routeKeyboardEvent(event) ? nil : event
      }
    }
    makeFirstResponder(eventView)
    makeKeyAndOrderFront(nil)
    Task { @MainActor [weak self] in
      guard let self, self.isKeyboardNavigationActive else {
        return
      }
      self.makeFirstResponder(self.eventView)
    }
  }

  func endKeyboardNavigation(restoringPreviousApplication: Bool = true) {
    guard isKeyboardNavigationActive else { return }
    let restoration = finishKeyboardSession(
      restoringApplication: restoringPreviousApplication && isKeyWindow
    )
    if isKeyWindow {
      resignKey()
    }
    orderFrontRegardless()
    restoration?.restoreIfAvailable()
  }

  override func resignKey() {
    super.resignKey()
    // The user chose another window. Discard the old target before a later teardown.
    if isKeyboardNavigationActive {
      _ = finishKeyboardSession(restoringApplication: false)
    }
  }

  private func finishKeyboardSession(
    restoringApplication: Bool
  ) -> TopSurfaceApplicationRestoration? {
    let restoration = presentation.keyboard.finish(restoringApplication: restoringApplication)
    if let keyboardEventMonitor {
      NSEvent.removeMonitor(keyboardEventMonitor)
      self.keyboardEventMonitor = nil
    }
    becomesKeyOnlyIfNeeded = true
    postKeyboardNavigationAnnouncement(
      restoration != nil ? "已退出键盘导航，正在返回上一个应用" : "已退出键盘导航"
    )
    return restoration
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, routeKeyboardEvent(event) {
      return
    }
    super.sendEvent(event)
  }

  private func routeKeyboardEvent(_ event: NSEvent) -> Bool {
    guard isKeyboardNavigationActive, isKeyWindow,
      firstResponder === eventView
    else {
      return false
    }
    return eventView.handleKeyboardEvent(event)
  }

  private func postKeyboardNavigationAnnouncement(_ announcement: String) {
    guard let application = NSApp else {
      return
    }
    NSAccessibility.post(
      element: application,
      notification: .announcementRequested,
      userInfo: [
        .announcement: announcement,
        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ]
    )
  }
}

extension SurfaceLayout {
  var centerInSwiftUICoordinates: CGPoint {
    CGPoint(
      x: surfaceFrameInPanel.midX,
      y: panelFrame.height - surfaceFrameInPanel.midY
    )
  }
}

private struct TopSurfaceRootView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ObservedObject var presentation: TopSurfacePanelPresentation
  @ObservedObject var keyboard: TopSurfaceKeyboardSession

  var body: some View {
    let state = presentation.state
    let layout = state.layout
    let isHovered = state.content.showsHoverEffect
    let hoverEffect = TopSurfaceHoverEffect(isActive: isHovered)
    ZStack(alignment: .topLeading) {
      content(for: state)
        .transition(.identity)
        .frame(
          width: layout.surfaceFrameInPanel.width,
          height: layout.surfaceFrameInPanel.height
        )
        .position(layout.centerInSwiftUICoordinates)
        .scaleEffect(
          x: hoverEffect.scaleX,
          y: hoverEffect.scaleY,
          anchor: .top
        )
    }
    .frame(
      width: layout.panelFrame.width,
      height: layout.panelFrame.height,
      alignment: .topLeading
    )
    .animation(
      state.frameAnimationKind.animation(reduceMotion: reduceMotion),
      value: layout.surfaceFrameInPanel
    )
    .animation(
      !reduceMotion ? .easeOut(duration: 0.16) : nil,
      value: isHovered
    )
    .environment(
      \.isTopSurfaceKeyboardNavigationActive,
      keyboard.isActive
    )
  }

  @ViewBuilder private func content(for state: TopSurfacePanelState) -> some View {
    let size = state.layout.surfaceFrameInPanel.size
    let actions = presentation.actions
    switch state.content {
    case .focus(let content):
      TopSurfaceView(
        content: content,
        presentationStyle: state.presentationStyle,
        surfaceSize: size,
        onActivateSurface: actions.onActivateSurface,
        onRequestKeyboardNavigation: actions.onRequestKeyboardNavigation,
        onSurfaceNavigation: actions.onSurfaceNavigation,
        onNavigate: actions.onBrowse,
        onOpenItem: actions.onOpenItem,
        onOpenKeep3: actions.onOpenKeep3,
        onHideTitle: actions.onHideTitle
      )
    case .media(let media):
      MediaSurfaceView(
        payload: media,
        presentationStyle: state.presentationStyle,
        surfaceSize: size,
        onAction: actions.onMediaAction,
        onShowPriorities: actions.onShowPriorities,
        onActivateSurface: actions.onActivateSurface,
        onRequestKeyboardNavigation: actions.onRequestKeyboardNavigation,
        onSurfaceNavigation: actions.onSurfaceNavigation
      )
    case .calendar(let calendar):
      CalendarSurfaceView(
        payload: calendar,
        presentationStyle: state.presentationStyle,
        surfaceSize: size,
        onActivateSurface: actions.onActivateSurface,
        onRequestKeyboardNavigation: actions.onRequestKeyboardNavigation,
        onSurfaceNavigation: actions.onSurfaceNavigation
      )
    }
  }
}

struct TopSurfaceHoverEffect: Equatable {
  let scaleX: CGFloat
  let scaleY: CGFloat

  init(isActive: Bool) {
    scaleX = isActive ? 1.02 : 1
    scaleY = isActive ? 1.05 : 1
  }
}

struct TopSurfaceHoverRegion: Equatable {
  private(set) var activeFrame: CGRect
  private(set) var isPointerInside = false

  init(activeFrame: CGRect) {
    self.activeFrame = activeFrame
  }

  mutating func updateActiveFrame(
    _ frame: CGRect,
    pointerLocation: CGPoint?
  ) -> Bool? {
    activeFrame = frame
    return reconcile(pointerLocation: pointerLocation)
  }

  mutating func reconcile(pointerLocation: CGPoint?) -> Bool? {
    guard let pointerLocation else {
      return nil
    }
    let isInside = activeFrame.contains(pointerLocation)
    guard isPointerInside != isInside else {
      return nil
    }
    isPointerInside = isInside
    return isInside
  }
}

@MainActor
private final class TopSurfaceEventView: NSView {
  override var acceptsFirstResponder: Bool { true }

  private let presentation: TopSurfacePanelPresentation
  private var hoverTrackingArea: NSTrackingArea?
  private var hoverRegion: TopSurfaceHoverRegion

  init(presentation: TopSurfacePanelPresentation) {
    self.presentation = presentation
    let layout = presentation.state.layout
    hoverRegion = TopSurfaceHoverRegion(activeFrame: layout.surfaceFrameInPanel)
    super.init(frame: CGRect(origin: .zero, size: layout.panelFrame.size))

    let hostingView = NSHostingView(
      rootView: TopSurfaceRootView(presentation: presentation, keyboard: presentation.keyboard)
    )
    hostingView.frame = bounds
    hostingView.autoresizingMask = [.width, .height]
    addSubview(hostingView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func updateActiveFrame(_ frame: CGRect) {
    guard hoverRegion.activeFrame != frame else {
      return
    }
    let hoverChange = hoverRegion.updateActiveFrame(
      frame,
      pointerLocation: currentPointerLocation()
    )
    updateTrackingAreas()
    if let hoverChange {
      presentation.actions.onHoverChanged(hoverChange)
    }
  }

  override func updateTrackingAreas() {
    if let hoverTrackingArea {
      removeTrackingArea(hoverTrackingArea)
    }

    let area = NSTrackingArea(
      rect: hoverRegion.activeFrame,
      options: [.mouseEnteredAndExited, .activeAlways],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    hoverTrackingArea = area
    super.updateTrackingAreas()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard hoverRegion.activeFrame.contains(point) else {
      return nil
    }
    return super.hitTest(point)
  }

  override func mouseEntered(with event: NSEvent) {
    reconcileHover(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseExited(with event: NSEvent) {
    reconcileHover(at: convert(event.locationInWindow, from: nil))
  }

  private func reconcileHover(at point: CGPoint) {
    if let hoverChange = hoverRegion.reconcile(pointerLocation: point) {
      presentation.actions.onHoverChanged(hoverChange)
    }
  }

  private func currentPointerLocation() -> CGPoint? {
    guard let window else {
      return nil
    }
    return convert(window.mouseLocationOutsideOfEventStream, from: nil)
  }

  override func scrollWheel(with event: NSEvent) {
    let locationInScreen = window?.convertPoint(
      toScreen: event.locationInWindow
    )
    presentation.actions.onScroll(
      SurfaceScrollEvent(
        deltaX: event.scrollingDeltaX,
        deltaY: event.scrollingDeltaY,
        isPrecise: event.hasPreciseScrollingDeltas,
        physicalPhase: physicalPhase(for: event.phase),
        momentumPhase: momentumPhase(for: event.momentumPhase),
        locationInScreen: locationInScreen
      )
    )
  }

  override func swipe(with event: NSEvent) {
    guard event.deltaX != 0 else {
      return
    }
    presentation.actions.navigate(
      event.deltaX > 0 ? .previous : .next, in: presentation.state.content
    )
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    true
  }

  func handleKeyboardEvent(_ event: NSEvent) -> Bool {
    guard
      let command = TopSurfaceKeyboardCommand(
        keyCode: event.keyCode,
        modifiers: event.modifierFlags
      )
    else {
      return false
    }

    switch command {
    case .previous:
      presentation.actions.navigate(.previous, in: presentation.state.content)
    case .next:
      presentation.actions.navigate(.next, in: presentation.state.content)
    case .surfaceUp:
      emitVerticalKeyboardGesture(deltaY: -30)
    case .surfaceDown:
      emitVerticalKeyboardGesture(deltaY: 30)
    case .dismiss:
      presentation.actions.onDismiss()
    case .openItem:
      presentation.actions.openItem(in: presentation.state.content)
    }
    return true
  }

  private func emitVerticalKeyboardGesture(deltaY: CGFloat) {
    presentation.actions.onScroll(
      SurfaceScrollEvent(
        deltaX: 0,
        deltaY: deltaY,
        isPrecise: true,
        physicalPhase: .began,
        momentumPhase: .none
      )
    )
    presentation.actions.onScroll(
      SurfaceScrollEvent(
        deltaX: 0,
        deltaY: 0,
        isPrecise: true,
        physicalPhase: .ended,
        momentumPhase: .none
      )
    )
  }

  private func physicalPhase(
    for phase: NSEvent.Phase
  ) -> TopSurfaceGesturePhase {
    if phase.contains(.began) {
      return .began
    }
    if phase.contains(.changed) || phase.contains(.stationary) {
      return .changed
    }
    if phase.contains(.ended) {
      return .ended
    }
    if phase.contains(.cancelled) {
      return .cancelled
    }
    return .none
  }

  private func momentumPhase(
    for phase: NSEvent.Phase
  ) -> SurfaceScrollMomentumPhase {
    if phase.contains(.began) {
      return .began
    }
    if phase.contains(.changed) || phase.contains(.stationary) {
      return .changed
    }
    if phase.contains(.ended) || phase.contains(.cancelled) {
      return .ended
    }
    return .none
  }
}
