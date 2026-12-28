import AppKit

struct KeyboardSurfaceVisibilityPolicy {
  static func visibleLevel(
    logicalLevel: SurfaceLevel,
    keyboardNavigationActive: Bool
  ) -> SurfaceLevel {
    logicalLevel == .hardware && keyboardNavigationActive
      ? .compact : logicalLevel
  }
}

@MainActor
struct TopSurfaceApplicationRestoration {
  private let restore: () -> Void

  init(restore: @escaping () -> Void) {
    self.restore = restore
  }

  func restoreIfAvailable() {
    restore()
  }

  static func captureFrontmostApplication() -> Self? {
    guard let application = NSWorkspace.shared.frontmostApplication,
      application.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else {
      return nil
    }
    return Self {
      guard !application.isTerminated else {
        return
      }
      application.activate()
    }
  }
}

@MainActor
final class TopSurfaceController {
  private(set) var panel: TopSurfacePanel?
  private var displays: [String: TopSurfacePanel] = [:]
  var displayedIDs: Set<String> { Set(displays.keys) }
  func content(on display: String) -> TopSurfacePanelContent? {
    displays[display]?.rendered.content
  }

  /// A second screen can still be drawing the compact waveform while the
  /// active screen shows a one-row video player or a paired calendar.
  func waveformSource(render: IslandRenderOptions, reducedMotion: Bool) -> String? {
    for window in displays.values where window.isVisible {
      if let source = window.rendered.content.audioSource(
        render: render, visible: true, reducedMotion: reducedMotion)
      {
        return source
      }
    }
    return nil
  }
  private let menuBar: MenuBarStore?
  var showingApplications: Bool { panel?.rendered.content.isApplications == true }

  func pageApplications(_ direction: TopSurfaceBrowseDirection) {
    guard let panel, panel.rendered.content.isApplications else { return }
    menuBar?.pageApplications(direction, width: panel.activeSurfaceFrame.width)
  }
  private var localMonitor: Any?
  private var monitor: Any?
  private weak var edgeOwner: TopSurfacePanel?
  private weak var scrollOwner: TopSurfacePanel?
  private let actions: TopSurfaceActions
  private let captureApplicationRestoration: () -> TopSurfaceApplicationRestoration?

  init(
    actions: TopSurfaceActions = .init(),
    menuBar: MenuBarStore? = nil,
    captureApplicationRestoration:
      @escaping () -> TopSurfaceApplicationRestoration? = {
        TopSurfaceApplicationRestoration.captureFrontmostApplication()
      }
  ) {
    self.actions = actions
    self.menuBar = menuBar
    self.captureApplicationRestoration = captureApplicationRestoration
  }

  var visibleInteractionFrameInScreen: CGRect? {
    guard let panel, panel.isVisible else {
      return nil
    }
    return panel.convertToScreen(panel.activeSurfaceFrame)
  }

  var isKeyboardNavigationActive: Bool {
    panel?.isKeyboardNavigationActive == true
  }

  var visibleScrollFrameInScreen: CGRect? {
    guard let panel, panel.isVisible else { return nil }
    return panel.scrollBounds
  }

  func showTravel(_ travel: SurfaceTravel) {
    panel?.showTravel(travel)
  }

  func purgeSnapshots() {
    for display in displays.values { display.purgeSnapshots() }
    panel?.purgeSnapshots()
  }

  func showOnDisplays(
    _ content: TopSurfacePanelContent,
    render: IslandRenderOptions,
    visibility: IslandVisibility,
    screens connected: [IslandDisplay] = IslandDisplay.current(),
    inactiveCalendar: CalendarSessionState = .disabled,
    showsFocusTitle: Bool = true,
    focusMetrics: (DisplayDescriptor) -> SurfaceMetrics
  ) {
    let options = render.preferences
    let screens = IslandDisplay.selected(connected, options: options)
      .filter { visibility.allows($0.descriptor, options: options) }
    let targets = Set(screens.map(\.id))
    var activeContent = content
    for id in Array(displays.keys) where !targets.contains(id) {
      if panel === displays[id] {
        panel = nil
        edgeOwner = nil
        scrollOwner = nil
        // A retiring window never sends a pointer exit. Sanitize this render
        // as well as the navigation state used by subsequent renders.
        activeContent = content.atRest(
          calendar: inactiveCalendar, showsFocusTitle: showsFocusTitle)
        actions.onInteractionScreenLost()
      }
      displays.removeValue(forKey: id)?.retire()
    }
    guard !screens.isEmpty else {
      remove()
      return
    }

    menuBar?.setSurfaceAvailable(true)
    let primaryID = displays.first(where: { $0.value === panel })?.key ?? screens.first?.id
    for screen in screens {
      let display = screen.descriptor.adjusted(options)
      let content =
        screen.id == primaryID
        ? activeContent
        : activeContent.atRest(calendar: inactiveCalendar, showsFocusTitle: showsFocusTitle)
      let focus = focusMetrics(display)
      var layout = content.layout(
        on: display, focusMetrics: focus,
        keyboardNavigationActive: displays[screen.id]?.isKeyboardNavigationActive == true)
      if case .media(let media) = content, media.level == .expanded,
        options.showOutputSlider, render.outputLevel != nil
      {
        layout = layout.addingBottomSpace(32, on: display.frame)
      }
      if case .calendar(let calendar) = content, calendar.level == .expanded {
        let month = calendar.agenda.month
        let count = month == nil ? calendar.state.events.count : calendar.agenda.dayEvents.count
        let rows = calendar.agenda.details == nil ? count : max(3, count)
        let height = IslandLayoutLimits.calendarHeight(
          rows: rows, inset: layout.obstructionSize?.height ?? 0,
          month: month != nil, weeks: month?.weekCount ?? 0)
        layout = layout.fittingHeight(height, on: display.frame)
      }
      layout = layout.reservingMotionSpace(on: display)
      if options.collectMenuBar, !content.isNotice {
        layout = MenuBarGeometry.aligned(
          layout, level: content.level, display: display, focus: focus)
      }
      var displayTop = display.frame.maxY
      #if DEBUG
        // A fixture may share the desktop with the installed copy during XCUITest.
        // Translate the window, keeping its local coordinates and hit targets intact.
        if ProcessInfo.processInfo.environment["KEEP3_UI_TEST_STATE_PATH"] != nil,
          ProcessInfo.processInfo.environment["KEEP3_UI_TEST_SEPARATE_SURFACE"] == "true"
        {
          displayTop -= 242
          layout = SurfaceLayout(
            panelFrame: layout.panelFrame.offsetBy(dx: 0, dy: -242),
            surfaceFrameInPanel: layout.surfaceFrameInPanel,
            obstructionSize: layout.obstructionSize
          )
        }
      #endif
      let window: TopSurfacePanel
      if let visible = displays[screen.id] {
        window = visible
        window.configure(render)
        window.update(layout: layout, content: content)
      } else {
        var routed = actions
        let id = screen.id
        routed.onHoverChanged = { [weak self] entered in
          guard let self, let origin = self.displays[id] else { return }
          if entered { self.select(origin) }
          guard self.panel === origin else { return }
          self.actions.onHoverChanged(entered)
        }
        routed.onScroll = { [weak self] event in
          guard let self, let origin = self.displays[id], self.panel === origin else { return }
          self.actions.onScroll(event)
        }
        window = TopSurfacePanel(
          layout: layout, content: content, actions: routed, menuBar: menuBar)
        displays[id] = window
        window.configure(render)
        window.onPointerActivity = { [weak self, weak window] in
          if let window { self?.select(window) }
        }
      }
      window.displayTop = displayTop
      if panel == nil { panel = window }
      if !window.isVisible { window.orderFrontRegardless() }
    }
    installMonitorIfNeeded()
  }

  private func select(_ origin: TopSurfacePanel) {
    guard panel !== origin else { return }
    let wasExpanded = panel?.rendered.content.level == .expanded
    panel?.showTravel(.zero)
    panel?.endKeyboardNavigation(restoringPreviousApplication: false)
    panel = origin
    if wasExpanded { actions.onInteractionScreenLost() }
    actions.onInteractionScreenChanged()
  }

  private func installMonitorIfNeeded() {
    guard monitor == nil, localMonitor == nil else { return }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .leftMouseUp, .keyDown,
    ]) {
      [weak self] event in
      guard let self else { return event }
      if event.type == .keyDown {
        if event.keyCode == 53, self.showingApplications {
          self.actions.onDismiss()
          return nil
        }
        // A pointer click never takes key status from the active editor. When
        // Keep3 is frontmost, Escape over its island still closes that island.
        guard !self.isKeyboardNavigationActive, self.panel?.rendered.content.level == .expanded,
          NSApp.modalWindow == nil, event.window?.attachedSheet == nil,
          self.visibleInteractionFrameInScreen?.contains(NSEvent.mouseLocation) == true,
          TopSurfaceKeyboardCommand(keyCode: event.keyCode, modifiers: event.modifierFlags)
            == .dismiss
        else { return event }
        self.actions.onDismiss()
        return nil
      }
      guard !(event.window is TopSurfacePanel), let window = event.window else {
        return event
      }
      let point = window.convertPoint(toScreen: event.locationInWindow)
      if event.type == .leftMouseDown && self.dismissApplicationsIfOutside(point) { return event }
      if event.type == .leftMouseDown,
        let target = self.displays.values.first(where: {
          $0.isVisible && $0.containsTopEdge(point)
        })
      {
        self.select(target)
        if target.handlePointerEvent(event, inScreen: point) {
          self.edgeOwner = target
          return nil
        }
      } else if event.type == .leftMouseUp, let owner = self.edgeOwner {
        self.edgeOwner = nil
        if owner.handlePointerEvent(event, inScreen: point) { return nil }
      }
      return event
    }
    // Global deliveries exclude this app. Local clicks and drags are handled
    // by NSPanel, so a single physical click never reaches both handlers.
    monitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseUp, .otherMouseDown, .scrollWheel]
    ) { [weak self] event in
      MainActor.assumeIsolated {
        self?.handleGlobal(event, location: NSEvent.mouseLocation)
      }
    }
  }

  // A shortcut can open the grid while the pointer is outside the island.
  // In that case there will be no mouseExited event to dismiss it.
  private func dismissApplicationsIfOutside(_ point: CGPoint) -> Bool {
    guard showingApplications, let panel, !panel.containsTopEdge(point),
      !panel.rendered.layout.surfaceFrameInScreen.contains(point)
    else { return false }
    actions.onDismiss()
    return true
  }

  private func handleGlobal(_ event: NSEvent, location: CGPoint) {
    if event.type == .leftMouseDown && dismissApplicationsIfOutside(location) { return }
    if event.type == .leftMouseUp {
      edgeOwner?.handlePointerEvent(event, inScreen: location)
      edgeOwner = nil
      return
    }
    if event.type == .scrollWheel, event.phase != .began {
      scrollOwner?.forwardScroll(event, point: location)
      if !event.phase.intersection([.cancelled, .ended]).isEmpty { scrollOwner = nil }
      return
    }
    guard
      let origin = displays.values.first(where: { window in
        guard window.isVisible else { return false }
        return event.type == .leftMouseDown
          ? window.containsTopEdge(location)
          : window.scrollBounds.contains(location)
      })
    else { return }
    if event.type == .scrollWheel {
      select(origin)
      scrollOwner = origin
      origin.forwardScroll(event, point: location)
    } else if event.type == .otherMouseDown {
      select(origin)
      origin.handlePointerEvent(event, inScreen: location)
    } else if origin.containsTopEdge(location) {
      select(origin)
      if origin.handlePointerEvent(event, inScreen: location) { edgeOwner = origin }
    }
  }

  func showOnPrimaryDisplay(
    _ content: TopSurfacePanelContent,
    focusMetrics: SurfaceMetrics
  ) {
    guard let screen = NSScreen.screens.first else {
      remove()
      return
    }
    let layout = content.layout(
      on: DisplayDescriptor(screen: screen),
      focusMetrics: focusMetrics,
      keyboardNavigationActive: isKeyboardNavigationActive
    )
    show(layout: layout, content: content)
  }

  func show(layout: SurfaceLayout, content: TopSurfacePanelContent) {
    if let panel {
      panel.update(layout: layout, content: content)
    } else {
      panel = TopSurfacePanel(layout: layout, content: content, actions: actions)
    }
    panel?.orderFrontRegardless()
  }

  func beginKeyboardNavigation() {
    guard let panel, !panel.isKeyboardNavigationActive else { return }
    panel.beginKeyboardNavigation(restoration: captureApplicationRestoration())
  }

  func performActionWithoutRestoringPreviousApplication(
    _ action: () -> Void
  ) {
    panel?.endKeyboardNavigation(restoringPreviousApplication: false)
    action()
  }

  func endKeyboardNavigation() {
    panel?.endKeyboardNavigation()
  }

  func remove() {
    menuBar?.setSurfaceAvailable(false)
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    if let localMonitor {
      NSEvent.removeMonitor(localMonitor)
      self.localMonitor = nil
    }
    edgeOwner = nil
    scrollOwner = nil
    panel?.retire()
    for other in displays.values where other !== panel { other.retire() }
    displays.removeAll()
    panel = nil
  }
}

extension TopSurfacePanelContent {
  /// A second display mirrors the source, not the active display's hover,
  /// expanded controls, or calendars restricted to the expanded view.
  func atRest(calendar: CalendarSessionState, showsFocusTitle: Bool) -> Self {
    switch self {
    case .applications(let source):
      return source.atRest(calendar: calendar, showsFocusTitle: showsFocusTitle)
    case .focus(let item):
      return .focus(
        TopSurfaceContent(
          item: item.item, position: item.position, itemCount: item.itemCount,
          isCurrentFocus: item.isCurrentFocus, isExpanded: false,
          level: showsFocusTitle ? .compact : .hardware, scene: item.scene,
          appearance: item.appearance, navigationContext: item.navigationContext))
    case .calendar(let item):
      return .calendar(
        .init(
          state: calendar,
          level: item.level == .expanded ? .compact : item.level, revision: item.revision,
          navigationContext: item.navigationContext))
    case .media(let item), .pair(let item, _):
      let main = item.playerSelection?.primary
      return .media(
        .init(
          sessionID: main?.session.sessionID ?? item.sessionID,
          contentRevision: main?.contentRevision ?? item.contentRevision,
          artworkRevision: main?.artworkRevision ?? item.artworkRevision,
          isExpanded: false, level: item.level == .expanded ? .compact : item.level,
          areControlsEnabled: item.areControlsEnabled, session: main?.session ?? item.session,
          playbackState: main?.playbackState ?? item.playbackState,
          capabilityRevision: main?.capabilityRevision ?? item.capabilityRevision,
          appearance: item.appearance,
          navigationContext: item.navigationContext))
    case .notice: return self
    }
  }

  func layout(
    on display: DisplayDescriptor,
    focusMetrics: SurfaceMetrics,
    keyboardNavigationActive: Bool
  ) -> SurfaceLayout {
    let visibleLevel = KeyboardSurfaceVisibilityPolicy.visibleLevel(
      logicalLevel: level,
      keyboardNavigationActive: keyboardNavigationActive
    )
    switch self {
    case .applications:
      let layout = DisplayGeometry(descriptor: display, metrics: focusMetrics).layout(
        level: .expanded)
      return layout.fittingHeight(
        ApplicationGridLayout.height(camera: layout.obstructionSize?.height ?? 0), on: display.frame
      )
    case .pair:
      return DisplayGeometry(descriptor: display, metrics: focusMetrics).pairLayout()
    case .notice(let notice):
      return DisplayGeometry(descriptor: display, metrics: focusMetrics).islandNoticeLayout(notice)
    case .focus, .calendar:
      let geometry = DisplayGeometry(descriptor: display, metrics: focusMetrics)
      return geometry.sharedEnvelopeLayout(
        containing: geometry.layout(level: visibleLevel),
        companionMetrics: .media
      )
    case .media(let media):
      let geometry = DisplayGeometry(descriptor: display, metrics: .media)
      let layout = geometry.mediaLayout(
        level: visibleLevel,
        trackChangeDirection: media.trackChangeDirection ?? media.trackPeek?.direction,
        showsTrackPeek: media.trackPeek != nil
      )
      let shared = geometry.sharedEnvelopeLayout(
        containing: layout, companionMetrics: focusMetrics)
      guard visibleLevel == .expanded else { return shared }
      let height = MediaExpandedLayoutMetrics(surfaceWidth: shared.surfaceFrameInPanel.width)
        .expandedHeight(
          player: MediaSurfacePresentation(payload: media), camera: shared.obstructionSize?.height)
      return shared.fittingHeight(height, on: display.frame)
    }
  }
}
