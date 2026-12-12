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
  private var isHoverPreviewed = false
  private var mediaSessionID: String?
  private var manuallyDismissedMediaSessionID: String?
  private var isSurfaceAvailable = true
  private var isAwaitingReconciliation = false
  private var generation: UInt64 = 0
  private var transitionCause: SurfaceTransitionCause = .initial

  var state: SurfaceNavigationState {
    SurfaceNavigationState(
      selectedComponent: selectedComponent,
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

  func dismissExpansion() {
    setLevel(restingLevel, cause: .keyboard)
  }

  func navigate(_ direction: SurfaceNavigationDirection) {
    guard moveSelection(direction) else {
      return
    }
    transitionCause = .gesture
    publish()
  }

  private func moveSelection(_ direction: SurfaceNavigationDirection) -> Bool {
    guard let selectedIndex = index(of: selectedComponent) else {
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

  func setLevel(
    _ level: SurfaceLevel,
    cause: SurfaceTransitionCause = .contentUpdate
  ) {
    guard self.level != level else {
      return
    }
    self.level = level
    isHoverPreviewed = false
    transitionCause = cause
    publish()
  }

  func setHovering(_ isHovering: Bool) {
    let didHoverChange = self.isHovering != isHovering
    self.isHovering = isHovering

    if !isHovering, level == .expanded {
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

  func apply(_ intent: SurfaceGestureIntent) {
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
        level = .expanded
        didChange = true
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

  func beginMediaSession(
    _ sessionID: String,
    automaticallySelect: Bool = true
  ) {
    if mediaSessionID == sessionID, isAvailable(.media) {
      guard automaticallySelect,
        manuallyDismissedMediaSessionID != sessionID,
        selectedComponent != .media
      else {
        return
      }
      selectedComponent = .media
      selectionSource = .automaticMedia
      transitionCause = .automaticMedia
      publish()
      return
    }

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
    guard let mediaSessionID else {
      return
    }
    manuallyDismissedMediaSessionID =
      selectedComponent == .media ? nil : mediaSessionID
  }

  func setSurfaceAvailable(_ isAvailable: Bool) {
    guard isSurfaceAvailable != isAvailable else {
      return
    }
    isSurfaceAvailable = isAvailable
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
    generation &+= 1
    onStateChange(state)
  }
}
