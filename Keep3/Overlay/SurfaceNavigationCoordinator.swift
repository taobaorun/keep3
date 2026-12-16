import Foundation

@MainActor
final class SurfaceNavigationCoordinator {
  private let orderedComponents: [SurfaceComponentDescriptor]
  private let onStateChange: (SurfaceNavigationState) -> Void

  private var availability: [SurfaceComponentID: Bool]
  private var selectedComponent: SurfaceComponentID = .priorities
  private var selectionSource: SurfaceSelectionSource = .fallback
  private var level: SurfaceLevel = .hardware
  private var focusRestingLevel: SurfaceLevel
  private var isHovering = false
  private(set) var userExpanded = false
  private var isHoverPreviewed = false
  // A preferred first page lasts for this expansion only. The actual resting
  // selection, media ownership history and title visibility stay independent.
  private var previewingMonth = false
  private var displayedComponent: SurfaceComponentID {
    previewingMonth && level == .expanded && isAvailable(.calendar) ? .calendar : selectedComponent
  }
  private var mediaSessionID: String?
  private var manuallyDismissedMediaSessionID: String?
  private var idleMediaSessionID: String?
  private var isSurfaceAvailable = true
  private var dismissedActivities: [SurfaceComponentID] = []
  private var lastManualChoice: SurfaceComponentID?
  private var isAwaitingReconciliation = false
  private var pendingFocusChange = false
  private var generation: UInt64 = 0
  private var transitionCause: SurfaceTransitionCause = .initial

  var state: SurfaceNavigationState {
    SurfaceNavigationState(
      selectedComponent: displayedComponent,
      selectionSource: selectionSource,
      level: level,
      isHovering: isHovering,
      isHoverPreviewed: isHoverPreviewed,
      isPresented: isSurfaceAvailable && !isAwaitingReconciliation,
      generation: generation,
      availableComponents: Set(
        availability.compactMap { $0.value ? $0.key : nil }
      ),
      transitionCause: transitionCause
    )
  }

  init(
    showsFocusTitle: Bool = true,
    orderedComponents: [SurfaceComponentDescriptor] =
      SurfaceComponentDescriptor.initialOrder,
    onStateChange: @escaping (SurfaceNavigationState) -> Void = { _ in }
  ) {
    precondition(
      Set(orderedComponents.map(\.id)).count == orderedComponents.count,
      "Surface component IDs must be unique"
    )
    precondition(
      orderedComponents.contains(where: { $0.id == .priorities }),
      "Priorities are the required fallback component"
    )
    self.orderedComponents = orderedComponents
    focusRestingLevel = showsFocusTitle ? .compact : .hardware
    self.onStateChange = onStateChange
    availability = Dictionary(
      uniqueKeysWithValues: orderedComponents.map { ($0.id, false) }
    )
  }

  func isAvailable(_ component: SurfaceComponentID) -> Bool {
    availability[component] ?? false
  }

  func setAvailability(
    _ isAvailable: Bool,
    for component: SurfaceComponentID
  ) {
    guard availability[component] != isAvailable else {
      return
    }
    availability[component] = isAvailable
    if component == .calendar && !isAvailable { previewingMonth = false }
    if !isAvailable { dismissedActivities.removeAll { $0 == component } }
    transitionCause = .availability
    if component == .priorities, selectedComponent == .priorities, isAvailable, level != .expanded {
      level = focusRestingLevel
    }

    guard !self.isAvailable(selectedComponent) else {
      publish()
      return
    }
    selectFallback(after: selectedComponent)
  }

  func select(_ component: SurfaceComponentID) {
    guard isAvailable(component) else {
      return
    }
    selectedComponent = component
    dismissedActivities.removeAll { $0 == component }
    selectionSource = .manual
    transitionCause = .gesture
    recordManualMediaSelection()
    publish()
  }

  private var restingLevel: SurfaceLevel {
    guard selectedComponent == .priorities else { return .compact }
    return isAvailable(.priorities) ? focusRestingLevel : .hardware
  }

  func setShowsFocusTitle(_ visible: Bool) {
    let target: SurfaceLevel = visible ? .compact : .hardware
    guard focusRestingLevel != target else { return }
    focusRestingLevel = target
    guard selectedComponent == .priorities, isAvailable(.priorities) else { return }
    isHoverPreviewed = false
    setLevel(target, cause: .gesture)
  }

  // A deliberate return is one navigation event, even with Calendar between components.
  func returnToPriorities() {
    guard isAvailable(.priorities) else { return }
    selectedComponent = .priorities
    selectionSource = .manual
    recordManualMediaSelection()
    isHoverPreviewed = false
    level = .compact
    transitionCause = .gesture
    publish()
  }

  /// A meeting return is temporary. It cannot unhide titles, seize expanded
  /// controls, or change the manually selected media session.
  func beginMeetingReturn() -> SurfaceNavigationState? {
    let previous = state
    guard previous.isPresented, level == .compact, !isHovering,
      focusRestingLevel == .compact, isAvailable(.priorities)
    else { return nil }
    selectedComponent = .priorities
    selectionSource = .fallback
    transitionCause = .contentUpdate
    publish()
    return previous
  }

  func endMeetingReturn(_ previous: SurfaceNavigationState) {
    guard generation == previous.generation &+ 1, isAvailable(previous.selectedComponent),
      selectedComponent == .priorities, level == .compact, !isHovering
    else { return }
    selectedComponent = previous.selectedComponent
    selectionSource = previous.selectionSource
    transitionCause = .contentUpdate
    publish()
  }

  func dismissExpansion(fromSwipe: Bool = false) {
    // Closing a temporary preview is distinct from choosing which title to persist.
    setLevel(restingLevel, cause: fromSwipe ? .pointer : .keyboard)
  }

  func navigate(_ direction: SurfaceNavigationDirection) {
    guard moveSelection(direction) else {
      return
    }
    transitionCause = .gesture
    publish()
  }

  private func moveSelection(_ direction: SurfaceNavigationDirection) -> Bool {
    guard let selectedIndex = index(of: displayedComponent) else {
      selectedComponent = .priorities
      selectionSource = .fallback
      return true
    }

    let step = direction == .next ? 1 : -1
    for offset in 1..<orderedComponents.count {
      let candidateIndex =
        (selectedIndex + (step * offset) + orderedComponents.count)
        % orderedComponents.count
      let candidate = orderedComponents[candidateIndex].id
      if isAvailable(candidate) {
        selectedComponent = candidate
        selectionSource = .manual
        recordManualMediaSelection()
        return true
      }
    }
    return false
  }

  func expand(cause: SurfaceTransitionCause, preferMonth: Bool) {
    guard level != .expanded else { return }
    previewingMonth = preferMonth && isAvailable(.calendar) && selectedComponent != .calendar
    setLevel(.expanded, cause: cause)
  }

  func setLevel(
    _ level: SurfaceLevel,
    cause: SurfaceTransitionCause = .contentUpdate
  ) {
    guard self.level != level else {
      return
    }
    self.level = level
    userExpanded = level == .expanded && [.pointer, .keyboard, .gesture].contains(cause)
    isHoverPreviewed = false
    transitionCause = cause
    publish()
  }

  func setHovering(_ isHovering: Bool, collapseExpansion: Bool = true) {
    let didHoverChange = self.isHovering != isHovering
    self.isHovering = isHovering

    if !isHovering, collapseExpansion, level == .expanded {
      isHoverPreviewed = false
      level = restingLevel
      transitionCause = .pointer
      publish()
      return
    }

    let shouldPreview = isHovering && level == .hardware
    guard didHoverChange || isHoverPreviewed != shouldPreview else {
      return
    }
    isHoverPreviewed = shouldPreview
    transitionCause = .pointer
    publish()
  }

  func apply(_ intent: SurfaceGestureIntent, preferMonth: Bool = false) {
    switch intent {
    case .previousItem, .nextItem, .previousTrack, .nextTrack:
      return
    case .advanceDepth, .retreatDepth, .previousComponent, .nextComponent:
      break
    }

    var didChange = isHoverPreviewed
    isHoverPreviewed = false
    transitionCause = .gesture
    switch intent {
    case .advanceDepth:
      switch level {
      case .hardware:
        level = .compact
        didChange = true
      case .compact:
        expand(cause: .gesture, preferMonth: preferMonth)
        return
      case .expanded:
        didChange = moveSelection(.next)
        if level != .compact {
          level = .compact
          didChange = true
        }
      }
    case .retreatDepth:
      switch level {
      case .hardware:
        break
      case .compact:
        level = .hardware
        didChange = true
      case .expanded:
        level = .compact
        didChange = true
      }
    case .previousComponent:
      didChange = moveSelection(.previous)
      if level != .compact {
        level = .compact
        didChange = true
      }
    case .nextComponent:
      didChange = moveSelection(.next)
      if level != .compact {
        level = .compact
        didChange = true
      }
    case .previousItem, .nextItem, .previousTrack, .nextTrack:
      return
    }
    if didChange {
      publish()
    }
  }

  /// Compact dismiss hides the activity, never its source or data. Only one
  /// entry per eligible component can be restored, newest first.
  func dismissActivity() {
    guard level == .compact, selectedComponent != .priorities else {
      apply(.retreatDepth)
      return
    }
    pendingFocusChange = false
    dismissedActivities.removeAll { $0 == selectedComponent }
    dismissedActivities.append(selectedComponent)
    if let next = orderedComponents.map(\.id).first(where: {
      isAvailable($0) && !dismissedActivities.contains($0)
    }) {
      selectedComponent = next
      level = restingLevel
    } else {
      level = .hardware
    }
    if dismissedActivities.contains(.media) { manuallyDismissedMediaSessionID = mediaSessionID }
    isHoverPreviewed = false
    selectionSource = .manual
    transitionCause = .gesture
    publish()
  }

  var canRestoreActivity: Bool {
    dismissedActivities.contains {
      isAvailable($0) && ($0 != selectedComponent || level == .hardware)
    }
  }

  @discardableResult
  func restoreActivity() -> Bool {
    while let component = dismissedActivities.popLast() {
      guard isAvailable(component), component != selectedComponent || level == .hardware else {
        continue
      }
      selectedComponent = component
      level = .compact
      isHoverPreviewed = false
      selectionSource = .manual
      recordManualMediaSelection()
      transitionCause = .gesture
      publish()
      return true
    }
    return false
  }

  func invalidateDismissal(of component: SurfaceComponentID) {
    dismissedActivities.removeAll { $0 == component }
  }

  /// Only remember that the Focus rule changed. Read the current rule and
  /// playback state when the user finishes interacting with the panel.
  func consumeFocusChange(changed: Bool, keyboardActive: Bool) -> Bool {
    if changed { pendingFocusChange = true }
    guard pendingFocusChange, state.isPresented, !keyboardActive, !isHovering, level != .expanded
    else { return false }
    pendingFocusChange = false
    return true
  }

  func chooseRestingActivity(
    options: IslandOptions, playing: Bool, calendarActive: Bool,
    preferencesChanged: Bool = false
  ) {
    guard level != .expanded, !isHovering, !isAwaitingReconciliation,
      preferencesChanged || selectionSource != .manual
    else { return }
    let preferred: SurfaceComponentID
    switch options.restingChoice {
    case .priorities: preferred = .priorities
    case .recent: preferred = lastManualChoice ?? .priorities
    case .calendar: preferred = .calendar
    case .player, .pair: preferred = .media
    }
    let target: SurfaceComponentID
    if options.pinRestingChoice && isAvailable(preferred) {
      target = preferred
    } else if playing && isAvailable(.media) && mediaSessionID != manuallyDismissedMediaSessionID {
      target = .media
    } else if calendarActive && isAvailable(.calendar) {
      target = .calendar
    } else {
      target = preferred
    }
    if target == .media && !playing && !preferencesChanged,
      idleMediaSessionID != nil, idleMediaSessionID == mediaSessionID
    {
      return
    }
    guard isAvailable(target), !dismissedActivities.contains(target), target != selectedComponent
    else { return }
    selectedComponent = target
    selectionSource = target == .media && playing ? .automaticMedia : .fallback
    level = restingLevel
    isHoverPreviewed = false
    transitionCause = .availability
    publish()
  }

  /// Relinquish automatic presentation without dismissing the source or
  /// suppressing the next play transition. Manual navigation remains available.
  func retirePausedMedia(
    _ sessionID: String, options: IslandOptions, calendarActive: Bool
  ) {
    guard mediaSessionID == sessionID, selectedComponent == .media,
      !isHovering, level == .compact, selectionSource != .manual,
      !options.pinRestingChoice, state.isPresented
    else { return }
    idleMediaSessionID = sessionID
    let preferCalendar =
      calendarActive || options.restingChoice == .calendar
      || (options.restingChoice == .recent && lastManualChoice == .calendar)
    let order: [SurfaceComponentID] =
      preferCalendar
      ? [.calendar, .priorities] : [.priorities, .calendar]
    if let other = order.first(where: { isAvailable($0) && !dismissedActivities.contains($0) }) {
      selectedComponent = other
      level = restingLevel
    } else {
      level = .hardware
    }
    isHoverPreviewed = false
    selectionSource = .fallback
    transitionCause = .mediaExit
    publish()
  }

  func beginMediaSession(
    _ sessionID: String,
    automaticallySelect: Bool = true
  ) {
    let resumingIdlePlayer = idleMediaSessionID == sessionID && automaticallySelect
    if resumingIdlePlayer || mediaSessionID != sessionID { idleMediaSessionID = nil }
    if mediaSessionID == sessionID, isAvailable(.media) {
      guard automaticallySelect,
        manuallyDismissedMediaSessionID != sessionID,
        selectedComponent != .media || (resumingIdlePlayer && level == .hardware)
      else {
        return
      }
      selectedComponent = .media
      if level == .hardware {
        level = .compact
        isHoverPreviewed = false
      }
      selectionSource = .automaticMedia
      transitionCause = .automaticMedia
      publish()
      return
    }

    if mediaSessionID != sessionID { dismissedActivities.removeAll { $0 == .media } }
    let preservesManualSelection =
      mediaSessionID == sessionID
      && manuallyDismissedMediaSessionID == sessionID
    let needsAvailableFallback = !isAvailable(selectedComponent)
    mediaSessionID = sessionID
    availability[.media] = true
    transitionCause = .automaticMedia

    if needsAvailableFallback {
      manuallyDismissedMediaSessionID = nil
      selectedComponent = .media
      if level == .hardware {
        level = .compact
        isHoverPreviewed = false
      }
      selectionSource = .fallback
      publish()
      return
    }

    if preservesManualSelection {
      selectionSource = .manual
      publish()
      return
    }

    manuallyDismissedMediaSessionID = nil
    if automaticallySelect {
      selectedComponent = .media
      if level == .hardware {
        level = .compact
        isHoverPreviewed = false
      }
      selectionSource = .automaticMedia
    }
    publish()
  }

  func refreshMediaSession(_ sessionID: String) {
    guard mediaSessionID == sessionID else {
      beginMediaSession(sessionID)
      return
    }
  }

  func endMediaSession(_ sessionID: String) {
    guard mediaSessionID == sessionID else {
      return
    }
    availability[.media] = false
    idleMediaSessionID = nil
    dismissedActivities.removeAll { $0 == .media }
    if previewingMonth, selectedComponent == .media, isAvailable(.calendar) {
      selectedComponent = isAvailable(.priorities) ? .priorities : .calendar
      selectionSource = .mediaExit
      transitionCause = .availability
      publish()
      return
    }
    // A background player ending must not close the month or the card the
    // user is reading. Still publish the reduced set of navigation choices.
    if level == .expanded, selectedComponent != .media, isAvailable(selectedComponent) {
      transitionCause = .availability
      publish()
      return
    }
    if isAvailable(.priorities) {
      selectedComponent = .priorities
    } else if let fallback = firstAvailableComponent(after: .media) {
      selectedComponent = fallback
    } else {
      selectedComponent = .priorities
    }
    selectionSource = .mediaExit
    transitionCause = .mediaExit
    isHoverPreviewed = false
    level = restingLevel
    publish()
  }

  private func recordManualMediaSelection() {
    previewingMonth = false
    pendingFocusChange = false
    idleMediaSessionID = nil
    lastManualChoice = selectedComponent
    dismissedActivities.removeAll { $0 == selectedComponent }
    guard let mediaSessionID else {
      return
    }
    manuallyDismissedMediaSessionID =
      selectedComponent == .media ? nil : mediaSessionID
  }

  func endDisplayInteraction() {
    let target = selectedComponent == .priorities || level == .expanded ? restingLevel : level
    guard isHovering || isHoverPreviewed || level != target else { return }
    isHovering = false
    isHoverPreviewed = false
    level = target
    transitionCause = .displayLifecycle
    publish()
  }

  func setSurfaceAvailable(_ isAvailable: Bool) {
    guard isSurfaceAvailable != isAvailable else {
      return
    }
    isSurfaceAvailable = isAvailable
    if !isAvailable {
      isHovering = false
      isHoverPreviewed = false
      if userExpanded { level = restingLevel }
    }
    isAwaitingReconciliation = true
    transitionCause = .displayLifecycle
    publish()
  }

  func reconcileAfterAvailability() {
    guard isSurfaceAvailable, isAwaitingReconciliation else {
      return
    }
    isAwaitingReconciliation = false
    transitionCause = .displayLifecycle
    publish()
  }

  private func selectFallback(after component: SurfaceComponentID) {
    selectedComponent = firstAvailableComponent(after: component) ?? .priorities
    if selectedComponent == .priorities {
      isHoverPreviewed = false
      level = restingLevel
      if !isAvailable(.priorities) { isHovering = false }
    }
    selectionSource = .fallback
    transitionCause = .availability
    publish()
  }

  private func firstAvailableComponent(
    after component: SurfaceComponentID
  ) -> SurfaceComponentID? {
    guard let selectedIndex = index(of: component) else {
      return orderedComponents.lazy.map(\.id).first(where: isAvailable)
    }

    for offset in 1...orderedComponents.count {
      let candidate =
        orderedComponents[(selectedIndex + offset) % orderedComponents.count].id
      if isAvailable(candidate) {
        return candidate
      }
    }
    return nil
  }

  private func index(of component: SurfaceComponentID) -> Int? {
    orderedComponents.firstIndex(where: { $0.id == component })
  }

  private func publish() {
    if level != .expanded {
      userExpanded = false
      previewingMonth = false
    }
    generation &+= 1
    onStateChange(state)
  }
}
