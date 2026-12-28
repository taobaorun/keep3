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

  func animation(reduceMotion: Bool, expanding: Bool = true) -> Animation? {
    guard !reduceMotion else {
      return nil
    }
    switch self {
    case .none:
      return nil
    case .level:
      return expanding
        ? .spring(duration: 0.40, bounce: 0.24) : .spring(response: 0.33, dampingFraction: 0.95)
    case .mediaTransient:
      return .spring(duration: 0.32, bounce: 0.1)
    }
  }
}

enum TopSurfacePanelContent: Equatable {
  case focus(TopSurfaceContent)
  case media(MediaSurfacePayload)
  case calendar(CalendarSurfacePayload)
  case pair(MediaSurfacePayload, CalendarSurfacePayload)
  case notice(IslandNotice)
  indirect case applications(returningTo: TopSurfacePanelContent)

  var isApplications: Bool {
    if case .applications = self { return true }
    return false
  }

  var expandedPlayer: MediaSurfacePayload? {
    switch self {
    case .media(let player), .pair(let player, _):
      player.isExpanded && player.level == .expanded ? player : nil
    default: nil
    }
  }

  fileprivate var progressSample: MediaProgressSample? {
    switch self {
    case .media(let media), .pair(let media, _): MediaProgressSample(media)
    default: nil
    }
  }

  var isNotice: Bool {
    if case .notice = self { return true }
    return false
  }

  var identity: String {
    switch self {
    case .focus: "focus"
    case .calendar: "calendar"
    case .media: "media"
    case .pair: "pair"
    case .applications: "applications"
    case .notice: "notice"
    }
  }

  var transitionIdentity: String {
    if case .media(let player) = self, player.isExpanded {
      return "media.expanded." + player.sessionID
    }
    return identity + (level == .expanded ? ".expanded" : ".closed")
  }

  var containerIdentity: String {
    // The media view owns the accessibility focus that survives a level change.
    if case .media = self { return identity }
    return transitionIdentity
  }

  var level: SurfaceLevel {
    switch self {
    case .focus(let content): content.level
    case .media(let payload): payload.level
    case .calendar(let payload): payload.level
    case .pair, .applications: .expanded
    case .notice: .compact
    }
  }

  private var component: SurfaceComponentID? {
    switch self {
    case .focus: .priorities
    case .media, .pair: .media
    case .calendar: .calendar
    case .applications: nil
    case .notice: .priorities
    }
  }

  private var transitionCause: SurfaceTransitionCause {
    switch self {
    case .focus(let content): content.navigationContext.transitionCause
    case .media(let payload): payload.navigationContext.transitionCause
    case .calendar(let payload): payload.navigationContext.transitionCause
    case .pair(let media, _): media.navigationContext.transitionCause
    case .applications: .gesture
    case .notice: .contentUpdate
    }
  }

  func frameAnimation(
    from previous: Self, keyboardNavigationActive: Bool
  ) -> SurfaceFrameAnimationKind {
    guard !keyboardNavigationActive else { return .none }
    if previous.isNotice != isNotice { return .mediaTransient }
    if previous.identity != identity, previous.level == .expanded && level == .expanded {
      return .level
    }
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
    case .pair, .notice, .applications: false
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
    case .applications:
      return .init(accessibilityInstructions: "左右翻页，Escape 返回原来的内容")
    case .notice:
      return .init(accessibilityInstructions: "点按查看，Escape 关闭")
    case .media(let payload), .pair(let payload, _):
      return TopSurfaceKeyboardNavigationGuidance.media(
        capabilities: payload.transportCapabilities,
        level: payload.level,
        hasAlternativeComponents: payload.playerSelection != nil
          || payload.navigationContext.hasAlternative(to: .media)
      )
    case .calendar(let payload):
      return TopSurfaceKeyboardNavigationGuidance.calendar(
        level: payload.level,
        hasAlternativeComponents: payload.navigationContext
          .hasAlternative(to: .calendar),
        showingMonth: payload.agenda.month != nil
      )
    }
  }
}

@MainActor
struct TopSurfaceActions {
  var supportsPlayerSpace = false
  var onHoverChanged: (Bool) -> Void = { _ in }
  var onScroll: (SurfaceScrollEvent) -> Void = { _ in }
  var onActivateSurface: () -> Void = {}
  var onRequestKeyboardNavigation: () -> Void = {}
  var onSurfaceNavigation: (SurfaceGestureIntent) -> Void = { _ in }
  var onDismiss: () -> Void = {}
  var onBrowse: (TopSurfaceBrowseDirection) -> Void = { _ in }
  var onOpenItem: () -> Void = {}
  var onOpenKeep3: () -> Void = {}
  var onHideTitle: () -> Void = {}
  var onMediaAction: (MediaSurfaceAction) -> Void = { _ in }
  var onCardAction: ((MediaSurfacePayload, MediaSurfaceAction) -> Void)?
  var onProgressCommand: MediaProgressHandler?

  var onCycle: () -> Void = {}
  var onApplicationPage: (TopSurfaceBrowseDirection) -> Void = { _ in }
  var onOpenApplication: (MenuBarIcon) -> Void = { _ in }
  var onTopEdge: () -> Void = {}
  var onSelectExpanded: (ExpandedSurfaceChoice) -> Void = { _ in }
  var onOpenCalendar: (CalendarEvent?) -> Void = { _ in }
  var onJoinMeeting: (CalendarEvent) -> Void = { _ in }
  var onCalendarAgenda: (CalendarAgendaAction) -> Void = { _ in }
  var onOpenNotice: () -> Void = {}
  var onLeftHover: (Bool) -> Void = { _ in }
  var onChangeVolume: (Double) -> Void = { _ in }
  var onInteractionScreenChanged: () -> Void = {}
  var onInteractionScreenLost: () -> Void = {}

  /// Jump buttons can fall back to absolute seeks. Share the slider's draft,
  /// confirmation deadline and ordering for all seeks originating in this panel.
  func routingSeeks(for content: TopSurfacePanelContent, through scrubber: MediaScrubState)
    -> Self
  {
    var routed = self
    switch content {
    case .media(let card), .pair(let card, _):
      if let onCardAction { routed.onMediaAction = { onCardAction(card, $0) } }
      if card.isBrowsingPlayer { return routed }
    default: break
    }
    guard let identity = content.progressSample?.identity, let onProgressCommand else {
      return routed
    }
    routed.onMediaAction = { [weak scrubber, onMediaAction = routed.onMediaAction] action in
      switch action {
      case .seek(let seconds):
        scrubber?.seek(to: seconds, for: identity) { await onProgressCommand(identity, action, {}) }
      case .openPlayer, .copySource, .hideSource:
        onMediaAction(action)
      default:
        scrubber?.afterSeeks { [weak scrubber] in
          guard let scrubber, scrubber.sample?.identity == identity else { return }
          if !scrubber.sendFollowingSkip(action, for: identity, send: onProgressCommand) {
            onMediaAction(action)
          }
        }
      }
    }
    return routed
  }

  func togglePlayback(in content: TopSurfacePanelContent, through scrubber: MediaScrubState) {
    guard let player = content.expandedPlayer, player.areControlsEnabled,
      player.transportCapabilities.contains(.playPause)
    else { return }
    routingSeeks(for: content, through: scrubber).onMediaAction(.togglePlayPause)
  }

  func navigate(_ direction: TopSurfaceBrowseDirection, in content: TopSurfacePanelContent) {
    switch content {
    case .applications: onApplicationPage(direction)
    case .focus: onBrowse(direction)
    case .media, .pair: onMediaAction(direction == .previous ? .previous : .next)
    case .calendar(let calendar):
      guard calendar.level == .expanded, let month = calendar.agenda.month,
        let target = month.calendar.date(
          byAdding: .day, value: direction == .previous ? -1 : 1, to: month.selection)
      else { return }
      onCalendarAgenda(.select(target))
    case .notice: break
    }
  }

  func openItem(in content: TopSurfacePanelContent) {
    if case .focus = content { onOpenItem() }
    if case .calendar(let payload) = content, payload.agenda.month != nil {
      onOpenCalendar(nil)
      return
    }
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

  var playerSpaceFrame: CGRect? {
    guard let player = content.expandedPlayer, player.transportCapabilities.contains(.playPause)
    else { return nil }
    var frame = layout.surfaceFrameInPanel
    if case .pair = content { frame.size.width = (frame.width - 1) / 2 }
    return frame
  }

  func hoverFrame(reduced: Bool) -> CGRect {
    let frame = layout.surfaceFrameInPanel
    guard !reduced, content.showsHoverEffect else { return frame }
    let lift = IslandMotion(
      hovering: true, pressed: false, expanded: false, travel: .zero, reduced: false)
    let floating = TopSurfaceHoverEffect(isActive: true)
    let width = frame.width * (presentationStyle.isAttached ? lift.horizontal : floating.scaleX)
    let height = frame.height * (presentationStyle.isAttached ? lift.vertical : floating.scaleY)
    return CGRect(x: frame.midX - width / 2, y: frame.maxY - height, width: width, height: height)
  }
}

@MainActor
private final class TopSurfacePanelPresentation: ObservableObject {
  @Published private(set) var state: TopSurfacePanelState
  let actions: TopSurfaceActions
  let keyboard = TopSurfaceKeyboardSession()
  @Published var render = IslandRenderOptions()
  var menuBar: MenuBarStore?
  @Published var travel = SurfaceTravel.zero
  @Published var pressed = false
  @Published private(set) var inTransition = false
  private var transition: Task<Void, Never>?
  private var transitionID: UInt64 = 0
  let snapshots = IslandSnapshotStore()
  let scrubber: MediaScrubState

  func prepareTransition(expanding: Bool, animated: Bool) {
    transition?.cancel()
    transitionID &+= 1
    let activeTransitionID = transitionID
    inTransition = animated
    guard animated else { return }
    transition = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(expanding ? 215 : 165))
        guard self?.transitionID == activeTransitionID else { return }
        self?.inTransition = false
      } catch { return }
    }
  }

  func stop() {
    scrubber.receive(nil)
    transition?.cancel()
    transition = nil
    snapshots.clear()
  }

  init(layout: SurfaceLayout, content: TopSurfacePanelContent, actions: TopSurfaceActions) {
    scrubber = MediaScrubState(content.progressSample)
    state = TopSurfacePanelState(layout: layout, content: content, frameAnimationKind: .none)
    self.actions = actions
  }

  func update(layout: SurfaceLayout, content: TopSurfacePanelContent) {
    guard state.content != content || state.layout != layout else { return }
    var animation = content.frameAnimation(
      from: state.content, keyboardNavigationActive: keyboard.isActive
    )
    let sameLevel = state.content.level == content.level
    if !keyboard.isActive, animation == .none, sameLevel,
      layout.panelFrame == state.layout.panelFrame
    {
      if layout.surfaceFrameInPanel == state.layout.surfaceFrameInPanel {
        // A second publication in the same run loop must not cancel a
        // geometry change the first publication is about to render.
        animation = state.frameAnimationKind
      } else if content.level == .expanded || state.content.identity != content.identity {
        animation = .mediaTransient
      }
    }
    let next = TopSurfacePanelState(
      layout: layout, content: content, frameAnimationKind: animation
    )
    if state.content.level != content.level {
      prepareTransition(
        expanding: content.level == .expanded,
        animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
          && !keyboard.isActive && animation != .none)
    }
    scrubber.receive(content.progressSample)
    state = next
  }
}

@MainActor
final class TopSurfacePanel: NSPanel {
  override var canBecomeKey: Bool { isKeyboardNavigationActive }
  override var canBecomeMain: Bool { false }

  private let eventView: TopSurfaceEventView
  private let presentation: TopSurfacePanelPresentation
  private var keyboardEventMonitor: Any?
  private var applicationClick = false
  private var applicationEscape: Any?
  var activeSurfaceFrame: CGRect { rendered.layout.surfaceFrameInPanel }

  private var trackingFrame: CGRect {
    if presentation.render.preferences.collectMenuBar && !rendered.content.isNotice {
      return activeSurfaceFrame
    }
    return rendered.hoverFrame(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }

  private func monitorApplicationEscape(_ active: Bool) {
    if !active, let applicationEscape {
      NSEvent.removeMonitor(applicationEscape)
      self.applicationEscape = nil
    } else if active, applicationEscape == nil, AXIsProcessTrusted() {
      applicationEscape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) {
        [weak self] event in
        if event.keyCode == 53 {
          MainActor.assumeIsolated {
            guard let self, self.rendered.content.isApplications else { return }
            self.presentation.actions.onDismiss()
          }
        }
      }
    }
  }

  private var edgePressed = false
  private var trackingScroll = false
  var onPointerActivity: (() -> Void)?
  var displayTop: CGFloat?
  func containsTopEdge(_ point: CGPoint) -> Bool {
    rendered.layout.containsEdge(point, screenTop: displayTop)
  }

  func configure(_ render: IslandRenderOptions) {
    if presentation.render != render { presentation.render = render }
    sharingType = render.preferences.hideInCapture ? .none : .readOnly
  }

  func showTravel(_ travel: SurfaceTravel) {
    guard presentation.travel != travel else { return }
    presentation.travel = travel
  }

  func purgeSnapshots() { presentation.snapshots.clear() }

  override func orderOut(_ sender: Any?) {
    eventView.releaseSpace()
    super.orderOut(sender)
  }

  func retire() {
    monitorApplicationEscape(false)
    applicationClick = false
    endKeyboardNavigation()
    edgePressed = false
    trackingScroll = false
    onPointerActivity = nil
    presentation.stop()
    orderOut(nil)
  }

  var rendered: TopSurfacePanelState { presentation.state }
  var isKeyboardNavigationActive: Bool { presentation.keyboard.isActive }
  var renderedKeyboardNavigationGuidance: TopSurfaceKeyboardNavigationGuidance? {
    isKeyboardNavigationActive ? rendered.content.keyboardNavigationGuidance : nil
  }

  init(
    layout: SurfaceLayout,
    content: TopSurfacePanelContent,
    actions: TopSurfaceActions = .init(),
    menuBar: MenuBarStore? = nil
  ) {
    presentation = TopSurfacePanelPresentation(layout: layout, content: content, actions: actions)
    presentation.menuBar = menuBar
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
    monitorApplicationEscape(content.isApplications)
  }

  func update(layout: SurfaceLayout, content: TopSurfacePanelContent) {
    let staysExpanded = rendered.content.level == .expanded && content.level == .expanded
    if frame != layout.panelFrame { setFrame(layout.panelFrame, display: true) }
    presentation.update(layout: layout, content: content)
    monitorApplicationEscape(content.isApplications)
    hasShadow = rendered.presentationStyle.hasPanelShadow
    // Updating the tracking area may synchronously request a new presentation.
    eventView.updateActiveFrame(
      trackingFrame, preservingHover: staysExpanded)
    eventView.updatePlayerArea()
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
    if event.type == .leftMouseDown || event.type == .otherMouseDown || event.type == .scrollWheel {
      onPointerActivity?()
    }
    if event.type == .scrollWheel,
      routeScroll(event, point: convertPoint(toScreen: event.locationInWindow))
    {
      return
    }
    if handlePointerEvent(event, inScreen: convertPoint(toScreen: event.locationInWindow)) {
      return
    }
    if event.type == .keyDown, routeKeyboardEvent(event) {
      return
    }
    super.sendEvent(event)
  }

  /// Accept only the thin central seam here. The outer wings keep their own controls.
  @discardableResult
  func handlePointerEvent(_ event: NSEvent, inScreen point: CGPoint) -> Bool {
    let layout = rendered.layout
    switch event.type {
    case .otherMouseDown where event.buttonNumber == 2:
      guard layout.surfaceFrameInScreen.contains(point), rendered.content.level == .expanded,
        presentation.render.preferences.swipeToCycle
      else { return false }
      presentation.actions.onCycle()
      return true
    case .rightMouseDown, .rightMouseUp:
      return rendered.content.isApplications
    case .leftMouseDown:
      applicationClick =
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .option
        && presentation.render.preferences.collectMenuBar && !rendered.content.isNotice
        && (layout.surfaceFrameInScreen.contains(point) || containsTopEdge(point))
      if applicationClick { return true }
      edgePressed = rendered.content.level != .expanded && containsTopEdge(point)
      presentation.pressed = layout.surfaceFrameInScreen.contains(point)
      return edgePressed
    case .leftMouseUp:
      if applicationClick {
        applicationClick = false
        if layout.surfaceFrameInScreen.contains(point) || containsTopEdge(point) {
          presentation.actions.onSelectExpanded(.applications)
        }
        return true
      }
      presentation.pressed = false
      guard edgePressed else { return false }
      edgePressed = false
      if containsTopEdge(point) { presentation.actions.onTopEdge() }
      return true
    case .leftMouseDragged where applicationClick: return true
    case .leftMouseDragged where edgePressed:
      presentation.pressed = containsTopEdge(point)
      return true
    default: return false
    }
  }

  /// Own the complete sequence even if a SwiftUI control is replaced under
  /// the pointer. An overflowing detail list keeps its own scrolling.
  func routeScroll(_ event: NSEvent, point: CGPoint) -> Bool {
    if event.phase.contains(.began) {
      let horizontal: Bool
      if case .calendar = rendered.content {
        horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
      } else {
        horizontal = false
      }
      trackingScroll =
        event.hasPreciseScrollingDeltas && scrollBounds.contains(point)
        && (horizontal || !eventView.scrollsDetails(at: convertPoint(fromScreen: point)))
    }
    guard trackingScroll else { return false }
    if !event.phase.intersection([.ended, .cancelled]).isEmpty || !event.momentumPhase.isEmpty {
      trackingScroll = false
    }
    forwardScroll(event, point: point)
    return true
  }

  var scrollBounds: CGRect {
    let active = rendered.hoverFrame(
      reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    return rendered.layout.scrollFrameInScreen.union(convertToScreen(active))
  }

  func forwardScroll(_ event: NSEvent, point: CGPoint) {
    eventView.handleScroll(event, location: point)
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

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.displayScale) private var scale

  var body: some View {
    let state = presentation.state
    let layout = state.layout
    let content = state.content
    let isHovered = content.showsHoverEffect && !presentation.render.preferences.collectMenuBar
    let expanded = content.level == .expanded
    let travel = presentation.travel
    let options = presentation.render.preferences
    let motion = IslandMotion(
      hovering: isHovered, pressed: presentation.pressed,
      expanded: expanded, travel: travel, reduced: reduceMotion)
    let softHover = TopSurfaceHoverEffect(isActive: isHovered && !reduceMotion)
    let floating = !state.presentationStyle.isAttached && travel == .zero
    let shrink = presentation.pressed && isHovered && !reduceMotion
    let outline = IslandOutline(
      layout: layout, content: content,
      fixedWidth: options.collectMenuBar && !content.isNotice)
    let geometry = layout.surfaceFrameInPanel
    let visible = content.level != .hardware || content.hasPreview
    let animate = !reduceMotion && !keyboard.isActive
    let shapeAnimation: Animation? =
      animate ? state.frameAnimationKind.animation(reduceMotion: false, expanding: expanded) : nil
    let center = layout.centerInSwiftUICoordinates
    let changes = content.transitionIdentity
    let backdrop =
      options.progressiveBlur && expanded && !reduceTransparency
      && !presentation.inTransition
    ZStack(alignment: .top) {
      if backdrop {
        IslandDiffusion()
          .frame(width: geometry.width + 24, height: 56)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
          .position(x: center.x, y: outline.box.maxY - 8)
          .animation(shapeAnimation, value: geometry)
          .transition(.opacity)
      }
      ZStack(alignment: .top) {
        Color.black.opacity(visible ? backgroundOpacity(state) : 0)
          .allowsHitTesting(false)
        ZStack {
          self.content(for: state)
            .frame(width: geometry.width, height: geometry.height)
            .id(content.containerIdentity)
            .transition(animate ? .islandSwap : .identity)
            .contextMenu {
              if !content.isNotice && !content.isApplications {
                if options.collectMenuBar {
                  Button("应用", systemImage: "square.grid.2x2") {
                    presentation.actions.onSelectExpanded(.applications)
                  }
                }
                Button("使用键盘导航", systemImage: "keyboard") {
                  presentation.actions.onRequestKeyboardNavigation()
                }
                if expanded && options.swipeToCycle {
                  Button("切换内容", systemImage: "rectangle.2.swap") { presentation.actions.onCycle() }
                }
                if expanded {
                  Button("收起", systemImage: "chevron.up") { presentation.actions.onDismiss() }
                }
              }
            }
        }
        .frame(
          width: layout.panelFrame.width, height: layout.panelFrame.height, alignment: .top
        )
        .offset(x: center.x - layout.panelFrame.width / 2, y: outline.box.minY)
        .animation(animate ? .easeOut(duration: 0.18) : nil, value: changes)
      }
      .mask {
        outline.fill(.white)
          .animation(shapeAnimation, value: outline.animatableData)
      }
      .overlay {
        if visible && options.contrastOutline {
          outline.stroke(
            LinearGradient(
              colors: [.white.opacity(0), .white.opacity(0.11), .white.opacity(0.20)],
              startPoint: .top,
              endPoint: UnitPoint(x: 0.5, y: geometry.height / layout.panelFrame.height)),
            lineWidth: 1 / max(1, scale)
          )
          .animation(shapeAnimation, value: outline.animatableData)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
    }
    .frame(width: layout.panelFrame.width, height: layout.panelFrame.height, alignment: .top)
    .scaleEffect(
      x: options.collectMenuBar && !content.isNotice
        ? 1 : floating ? softHover.scaleX * (shrink ? 0.96 : 1) : motion.horizontal,
      y: floating ? softHover.scaleY * (shrink ? 0.90 : 1) : motion.vertical, anchor: .top
    )
    .offset(x: motion.offset)
    .animation(
      animate && travel == .zero ? .spring(response: 0.26, dampingFraction: 0.91) : nil,
      value: travel
    )
    .animation(
      animate ? .easeOut(duration: presentation.pressed ? 0.08 : 0.15) : nil,
      value: presentation.pressed
    )
    .animation(animate ? .spring(response: 0.25, dampingFraction: 0.85) : nil, value: isHovered)
    .environment(\.hostedInIsland, true)
    .environment(\.islandOptions, presentation.render)
    .environment(\.islandTransitionInFlight, presentation.inTransition && !expanded)
    .environment(\.islandSnapshots, presentation.snapshots)
    .environment(\.isTopSurfaceKeyboardNavigationActive, keyboard.isActive)
  }

  private func backgroundOpacity(_ state: TopSurfacePanelState) -> Double {
    if state.presentationStyle.isAttached || reduceTransparency { return 1 }
    switch state.content {
    case .focus(let value): return value.appearance.backgroundOpacity
    case .media(let value): return value.appearance.backgroundOpacity
    case .calendar, .notice, .pair, .applications: return 0.96
    }
  }

  @ViewBuilder private func content(for state: TopSurfacePanelState) -> some View {
    let size = state.layout.surfaceFrameInPanel.size
    let actions = presentation.actions.routingSeeks(
      for: state.content, through: presentation.scrubber)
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
    case .applications:
      if let store = presentation.menuBar {
        ApplicationSurface(
          store: store, size: size, camera: state.layout.obstructionSize?.height ?? 0,
          open: actions.onOpenApplication)
      }
    case .notice(let notice):
      IslandNoticeView(
        notice: notice, style: state.presentationStyle,
        size: size, onOpen: actions.onOpenNotice,
        onDismissReminder: { actions.onCalendarAgenda(.dismissReminder($0)) })
    case .pair(let media, let calendar):
      IslandPairView(
        media: media, calendar: calendar,
        style: state.presentationStyle, size: size, actions: actions,
        scrubber: presentation.scrubber)
    case .media(let media):
      MediaSurfaceView(
        payload: media,
        presentationStyle: state.presentationStyle,
        surfaceSize: size,
        onAction: { action in
          if action == .favorite || action == .repeatOne {
            guard case .media(let current) = presentation.state.content,
              media.matchesItemButton(action, current: current)
            else { return }
          }
          actions.onMediaAction(action)
        },
        onActivateSurface: actions.onActivateSurface,
        onRequestKeyboardNavigation: actions.onRequestKeyboardNavigation,
        onSurfaceNavigation: actions.onSurfaceNavigation,
        onLeftHover: actions.onLeftHover, onSelectExpanded: actions.onSelectExpanded,
        onChangeVolume: actions.onChangeVolume, scrubber: presentation.scrubber
      )
    case .calendar(let calendar):
      CalendarSurfaceView(
        payload: calendar,
        presentationStyle: state.presentationStyle,
        surfaceSize: size,
        onActivateSurface: actions.onActivateSurface,
        onRequestKeyboardNavigation: actions.onRequestKeyboardNavigation,
        onSurfaceNavigation: actions.onSurfaceNavigation,
        onLeftHover: actions.onLeftHover, onJoinMeeting: actions.onJoinMeeting,
        onOpenCalendar: actions.onOpenCalendar, onAgenda: actions.onCalendarAgenda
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
  private var retainedFrame: CGRect?
  var trackingFrame: CGRect { retainedFrame ?? activeFrame }

  init(activeFrame: CGRect) {
    self.activeFrame = activeFrame
  }

  mutating func updateActiveFrame(
    _ frame: CGRect,
    pointerLocation: CGPoint?,
    preservingHover: Bool = false
  ) -> Bool? {
    let previous = trackingFrame
    activeFrame = frame
    retainedFrame = nil
    // A switch to a shorter pane isn't a mouse exit. Keep tracking the
    // original position until the pointer either enters the new pane or leaves.
    if preservingHover, isPointerInside, let pointerLocation,
      previous.contains(pointerLocation), !frame.contains(pointerLocation)
    {
      retainedFrame = previous.union(frame)
    }
    return reconcile(pointerLocation: pointerLocation)
  }

  mutating func reconcile(pointerLocation: CGPoint?) -> Bool? {
    guard let pointerLocation else { return nil }
    let isInside = trackingFrame.contains(pointerLocation)
    if activeFrame.contains(pointerLocation) || !isInside { retainedFrame = nil }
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
  private var playerArea: NSTrackingArea?
  private var menuTracking = false
  private lazy var space = MediaSpaceShortcut { [weak self] in self?.pressSpace() }
  private var hoverRegion: TopSurfaceHoverRegion

  init(presentation: TopSurfacePanelPresentation) {
    self.presentation = presentation
    let layout = presentation.state.layout
    hoverRegion = TopSurfaceHoverRegion(activeFrame: layout.surfaceFrameInPanel)
    super.init(frame: CGRect(origin: .zero, size: layout.panelFrame.size))

    if presentation.actions.supportsPlayerSpace {
      NotificationCenter.default.addObserver(
        self, selector: #selector(menuBegan), name: NSMenu.didBeginTrackingNotification, object: nil
      )
      NotificationCenter.default.addObserver(
        self, selector: #selector(menuEnded), name: NSMenu.didEndTrackingNotification, object: nil)
    }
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

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updatePlayerArea()
  }

  @objc private func menuBegan() {
    menuTracking = true
    releaseSpace()
  }

  @objc private func menuEnded() {
    menuTracking = false
    reconcileSpace()
  }

  func releaseSpace() {
    if presentation.actions.supportsPlayerSpace { space.setActive(false) }
  }

  func updatePlayerArea() {
    guard presentation.actions.supportsPlayerSpace else { return }
    let rect = window == nil ? nil : presentation.state.playerSpaceFrame
    if rect != playerArea?.rect {
      if let playerArea { removeTrackingArea(playerArea) }
      playerArea = nil
      if let rect {
        let area = NSTrackingArea(
          rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        playerArea = area
      }
    }
    reconcileSpace()
  }

  private func reconcileSpace() {
    guard presentation.actions.supportsPlayerSpace else { return }
    guard !menuTracking, let window, window.isVisible, window.isOnActiveSpace,
      NSApp.modalWindow == nil, let point = currentPointerLocation(),
      playerArea?.rect.contains(point) == true
    else { return releaseSpace() }
    space.setActive(true)
  }

  private func pressSpace() {
    reconcileSpace()
    guard space.active else { return }
    presentation.actions.togglePlayback(
      in: presentation.state.content, through: presentation.scrubber)
  }

  func updateActiveFrame(_ frame: CGRect, preservingHover: Bool) {
    guard hoverRegion.activeFrame != frame else {
      return
    }
    let hoverChange = hoverRegion.updateActiveFrame(
      frame,
      pointerLocation: currentPointerLocation(), preservingHover: preservingHover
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

    var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
    if hoverRegion.trackingFrame != hoverRegion.activeFrame {
      options.insert(.mouseMoved)
    }
    let area = NSTrackingArea(
      rect: hoverRegion.trackingFrame,
      options: options,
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
    if let playerArea, event.trackingArea === playerArea {
      reconcileSpace()
      return
    }
    reconcileHover(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseExited(with event: NSEvent) {
    if let playerArea, event.trackingArea === playerArea {
      releaseSpace()
      return
    }
    reconcileHover(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseMoved(with event: NSEvent) {
    if hoverRegion.trackingFrame != hoverRegion.activeFrame {
      reconcileHover(at: convert(event.locationInWindow, from: nil))
    }
    super.mouseMoved(with: event)
  }

  private func reconcileHover(at point: CGPoint) {
    let previous = hoverRegion.trackingFrame
    let change = hoverRegion.reconcile(pointerLocation: point)
    if hoverRegion.trackingFrame != previous { updateTrackingAreas() }
    if let change { presentation.actions.onHoverChanged(change) }
  }

  func scrollsDetails(at point: CGPoint) -> Bool {
    let content = presentation.state.content
    guard content.level == .expanded else { return false }
    switch content {
    case .focus, .calendar: break
    case .media, .notice, .pair, .applications: return false
    }
    guard let scroll = hitTest(point)?.enclosingScrollView, let document = scroll.documentView
    else { return false }
    return document.frame.height > scroll.contentSize.height + 1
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
    handleScroll(event, location: locationInScreen)
  }

  func handleScroll(_ event: NSEvent, location locationInScreen: CGPoint?) {
    let dx =
      presentation.render.preferences.followsNaturalScrolling
      ? event.scrollingDeltaX : -event.scrollingDeltaX
    presentation.actions.onScroll(
      SurfaceScrollEvent(
        deltaX: dx,
        deltaY: event.isDirectionInvertedFromDevice
          ? event.scrollingDeltaY : -event.scrollingDeltaY,
        isPrecise: event.hasPreciseScrollingDeltas,
        physicalPhase: physicalPhase(for: event.phase),
        momentumPhase: momentumPhase(for: event.momentumPhase),
        locationInScreen: locationInScreen
      )
    )
  }

  override func swipe(with event: NSEvent) {
    guard event.deltaX != 0, !presentation.state.content.isNotice,
      presentation.state.content.isApplications || presentation.render.preferences.swipeToSkip
    else {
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
        momentumPhase: .none, source: .keyboard
      )
    )
    presentation.actions.onScroll(
      SurfaceScrollEvent(
        deltaX: 0,
        deltaY: 0,
        isPrecise: true,
        physicalPhase: .ended,
        momentumPhase: .none, source: .keyboard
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
