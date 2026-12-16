import XCTest

@testable import Keep3

@MainActor
final class SurfaceNavigationCoordinatorTests: XCTestCase {
  func testDefaultMonthIsTemporaryForPointerKeyboardAndSwipe() {
    for cause in [SurfaceTransitionCause.pointer, .keyboard, .gesture] {
      let coordinator = SurfaceNavigationCoordinator()
      coordinator.setAvailability(true, for: .priorities)
      coordinator.setAvailability(true, for: .calendar)
      coordinator.setHovering(true)
      if cause == .gesture {
        coordinator.apply(.advanceDepth, preferMonth: true)
      } else {
        coordinator.expand(cause: cause, preferMonth: true)
      }
      XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
      XCTAssertEqual(coordinator.state.level, .expanded)
      XCTAssertTrue(coordinator.userExpanded)
      if cause == .pointer {
        coordinator.setHovering(false)
      } else {
        coordinator.dismissExpansion()
      }
      XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
      XCTAssertEqual(coordinator.state.level, .compact)
      XCTAssertEqual(coordinator.state.selectionSource, .fallback)
    }
  }

  func testCalendarDefaultDoesNotDismissPlaybackOrChangeManualChoice() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .calendar)
    coordinator.beginMediaSession("playing")
    coordinator.expand(cause: .pointer, preferMonth: true)
    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
    coordinator.dismissExpansion()
    XCTAssertEqual(coordinator.state.selectedComponent, .media)
    XCTAssertEqual(coordinator.state.selectionSource, .automaticMedia)
    coordinator.expand(cause: .pointer, preferMonth: true)
    coordinator.select(.priorities)
    coordinator.expand(cause: .pointer, preferMonth: true)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.dismissExpansion()
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.selectionSource, .manual)
  }

  func testExplicitExpansionAndDisabledOrUnavailableMonthKeepCurrentSource() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.expand(cause: .pointer, preferMonth: true)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.setAvailability(true, for: .calendar)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.dismissExpansion()
    coordinator.expand(cause: .pointer, preferMonth: false)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.dismissExpansion()
    // Explicit application and notice commands bypass the default page.
    coordinator.setLevel(.expanded, cause: .pointer)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.dismissExpansion()
    coordinator.expand(cause: .pointer, preferMonth: true)
    coordinator.setAvailability(false, for: .calendar)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.setAvailability(true, for: .calendar)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
  }

  func testMonthSurvivesEndOfBackgroundPlaybackAndRestoresHardwareLevel() {
    let coordinator = SurfaceNavigationCoordinator(showsFocusTitle: false)
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .calendar)
    coordinator.beginMediaSession("music")
    coordinator.expand(cause: .pointer, preferMonth: true)
    coordinator.endMediaSession("music")
    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
    XCTAssertEqual(coordinator.state.level, .expanded)
    coordinator.dismissExpansion()
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.level, .hardware)
  }

  func testEmptyingTheLastCardClearsExpansionAndHonorsVisibilityChangedWhileEmpty() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setLevel(.expanded)
    coordinator.setAvailability(false, for: .priorities)
    coordinator.setShowsFocusTitle(false)
    coordinator.setAvailability(true, for: .priorities)
    XCTAssertEqual(coordinator.state.effectiveLevel, .hardware)
    coordinator.setShowsFocusTitle(true)
    coordinator.setLevel(.expanded)
    coordinator.setAvailability(false, for: .priorities)
    coordinator.setAvailability(true, for: .priorities)
    XCTAssertEqual(coordinator.state.level, .compact)
  }

  func testFirstPriorityStaysVisibleWhenPointerLeaves() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    XCTAssertEqual(coordinator.state.level, .compact)
    coordinator.setHovering(true)
    coordinator.setHovering(false)
    XCTAssertEqual(coordinator.state.effectiveLevel, .compact)
  }

  func testHiddenTitleIsRestoredAfterHoverKeyboardAndMediaExit() {
    let coordinator = SurfaceNavigationCoordinator(showsFocusTitle: false)
    coordinator.setAvailability(true, for: .priorities)
    XCTAssertEqual(coordinator.state.level, .hardware)
    coordinator.setHovering(true)
    XCTAssertEqual(coordinator.state.effectiveLevel, .compact)
    coordinator.setHovering(false)
    XCTAssertEqual(coordinator.state.effectiveLevel, .hardware)
    coordinator.setLevel(.expanded)
    coordinator.dismissExpansion()
    XCTAssertEqual(coordinator.state.effectiveLevel, .hardware)
    coordinator.setLevel(.expanded)
    coordinator.setHovering(false)
    XCTAssertEqual(coordinator.state.level, .hardware)
    coordinator.beginMediaSession("music")
    coordinator.endMediaSession("music")
    XCTAssertEqual(coordinator.state.level, .hardware)
    coordinator.setShowsFocusTitle(true)
    XCTAssertEqual(coordinator.state.level, .compact)
  }

  func testExplicitReturnFromPlayerSkipsCalendarAndKeepsPlaybackAvailable() {
    var updates: [SurfaceNavigationState] = []
    let coordinator = SurfaceNavigationCoordinator { updates.append($0) }
    coordinator.beginMediaSession("music")
    coordinator.returnToPriorities()
    XCTAssertEqual(coordinator.state.selectedComponent, .media)
    coordinator.setAvailability(true, for: .calendar)
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setLevel(.expanded)
    let before = updates.count
    coordinator.returnToPriorities()
    XCTAssertEqual(updates.count, before + 1)
    XCTAssertEqual(coordinator.state.level, .compact)
    XCTAssertEqual(coordinator.state.selectionSource, .manual)
    coordinator.beginMediaSession("music")
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertTrue(coordinator.isAvailable(.media))
    coordinator.beginMediaSession("new player")
    XCTAssertEqual(coordinator.state.selectedComponent, .media)
  }

  func testNewMediaSessionAutoSelectsOnceAndManualSelectionWinsWithinSession() {
    var states: [SurfaceNavigationState] = []
    let coordinator = SurfaceNavigationCoordinator(
      onStateChange: { states.append($0) }
    )

    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .media)
    coordinator.beginMediaSession("session-1")

    XCTAssertEqual(states.last?.selectedComponent, .media)
    XCTAssertEqual(states.last?.selectionSource, .automaticMedia)

    coordinator.select(.priorities)
    coordinator.refreshMediaSession("session-1")

    XCTAssertEqual(states.last?.selectedComponent, .priorities)
    XCTAssertEqual(states.last?.selectionSource, .manual)

    coordinator.beginMediaSession("session-2")

    XCTAssertEqual(states.last?.selectedComponent, .media)
    XCTAssertEqual(states.last?.selectionSource, .automaticMedia)
  }

  func testNavigationWrapsAndSkipsUnavailableComponents() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .calendar)

    coordinator.navigate(.next)

    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)

    coordinator.navigate(.next)

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(
      coordinator.state.availableComponents,
      [.priorities, .calendar]
    )
    XCTAssertEqual(coordinator.state.transitionCause, .gesture)
  }

  func testNavigationWithNoOtherAvailableComponentLeavesStateUnchanged() {
    var states: [SurfaceNavigationState] = []
    let coordinator = SurfaceNavigationCoordinator(
      onStateChange: { states.append($0) }
    )
    coordinator.setAvailability(true, for: .priorities)
    let stateBeforeNavigation = coordinator.state
    let publicationCount = states.count

    coordinator.navigate(.next)

    XCTAssertEqual(coordinator.state, stateBeforeNavigation)
    XCTAssertEqual(states.count, publicationCount)
  }

  func testSelectedUnavailableFallsForwardThenUltimatelyReturnsPriorities() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .media)
    coordinator.setAvailability(true, for: .calendar)
    coordinator.select(.media)

    coordinator.setAvailability(false, for: .media)

    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
    XCTAssertEqual(coordinator.state.selectionSource, .fallback)

    coordinator.setAvailability(false, for: .calendar)

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
  }

  func testMediaExitReturnsPrioritiesAndReleasesManualPin() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .media)
    coordinator.setAvailability(true, for: .calendar)
    coordinator.beginMediaSession("session-1")
    coordinator.select(.calendar)

    coordinator.endMediaSession("session-1")

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.selectionSource, .mediaExit)
    XCTAssertFalse(coordinator.isAvailable(.media))
  }

  func testBackgroundMediaEndingKeepsTheExpandedCalendarOrCardInPlace() {
    for component in [SurfaceComponentID.calendar, .priorities] {
      let coordinator = SurfaceNavigationCoordinator()
      coordinator.setAvailability(true, for: .priorities)
      coordinator.setAvailability(true, for: .calendar)
      coordinator.beginMediaSession("background")
      coordinator.select(component)
      coordinator.setHovering(true)
      coordinator.setLevel(.expanded, cause: .pointer)
      let previous = coordinator.state
      coordinator.endMediaSession("background")
      XCTAssertEqual(coordinator.state.selectedComponent, component)
      XCTAssertEqual(coordinator.state.level, .expanded)
      XCTAssertEqual(coordinator.state.selectionSource, .manual)
      XCTAssertTrue(coordinator.userExpanded)
      XCTAssertTrue(coordinator.state.isHovering)
      XCTAssertEqual(coordinator.state.availableComponents, [.priorities, .calendar])
      XCTAssertEqual(coordinator.state.generation, previous.generation + 1)
    }
  }

  func testWorkFocusWaitsForHoverAndKeyboardThenRestoresLivePlayback() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.beginMediaSession("playing")
    let normal = IslandOptions()
    coordinator.setHovering(true)
    XCTAssertFalse(coordinator.consumeFocusChange(changed: true, keyboardActive: false))
    XCTAssertEqual(coordinator.state.selectedComponent, .media)
    coordinator.setHovering(false)
    XCTAssertTrue(coordinator.consumeFocusChange(changed: false, keyboardActive: false))
    coordinator.chooseRestingActivity(
      options: normal.resolved(for: .work), playing: true, calendarActive: false,
      preferencesChanged: true)
    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    coordinator.setLevel(.expanded, cause: .keyboard)
    XCTAssertFalse(coordinator.consumeFocusChange(changed: true, keyboardActive: true))
    coordinator.dismissExpansion()
    XCTAssertFalse(coordinator.consumeFocusChange(changed: false, keyboardActive: true))
    XCTAssertTrue(coordinator.consumeFocusChange(changed: false, keyboardActive: false))
    coordinator.chooseRestingActivity(
      options: normal, playing: true, calendarActive: false, preferencesChanged: true)
    XCTAssertEqual(coordinator.state.selectedComponent, .media)
    XCTAssertFalse(coordinator.consumeFocusChange(changed: false, keyboardActive: false))
  }

  func testAChoiceMadeAfterFocusChangesWinsWhenThePanelCloses() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .calendar)
    coordinator.beginMediaSession("playing")
    coordinator.setLevel(.expanded, cause: .pointer)
    XCTAssertFalse(coordinator.consumeFocusChange(changed: true, keyboardActive: false))
    coordinator.select(.calendar)
    coordinator.dismissExpansion()
    XCTAssertFalse(coordinator.consumeFocusChange(changed: false, keyboardActive: false))
    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
  }

  func testSameMediaSessionRecoveryPreservesManualPrioritiesSelection() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.beginMediaSession("session-1")
    coordinator.select(.priorities)

    coordinator.endMediaSession("session-1")
    coordinator.beginMediaSession("session-1")

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.selectionSource, .manual)
    XCTAssertTrue(coordinator.isAvailable(.media))
  }

  func testExpandedMediaExitReturnsPrioritiesAtCompactLevel() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.beginMediaSession("session-1")
    coordinator.setLevel(.expanded)

    coordinator.endMediaSession("session-1")

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.level, .compact)
    XCTAssertEqual(coordinator.state.transitionCause, .mediaExit)
  }

  func testDisplayRecoveryRequiresFreshReconciliation() {
    var states: [SurfaceNavigationState] = []
    let coordinator = SurfaceNavigationCoordinator(
      onStateChange: { states.append($0) }
    )

    coordinator.setSurfaceAvailable(false)
    coordinator.setSurfaceAvailable(true)

    XCTAssertFalse(states.last?.isPresented ?? true)

    coordinator.reconcileAfterAvailability()

    XCTAssertTrue(states.last?.isPresented ?? false)
    XCTAssertEqual(states.last?.selectedComponent, .priorities)
  }

  func testHoverPreviewDoesNotPinCompactAndDirectDepthDoes() {
    let coordinator = SurfaceNavigationCoordinator()

    coordinator.setHovering(true)

    XCTAssertEqual(coordinator.state.level, .hardware)
    XCTAssertEqual(coordinator.state.effectiveLevel, .compact)
    XCTAssertEqual(coordinator.state.transitionCause, .pointer)

    coordinator.setHovering(false)
    XCTAssertEqual(coordinator.state.effectiveLevel, .hardware)

    coordinator.apply(.advanceDepth)
    coordinator.setHovering(false)

    XCTAssertEqual(coordinator.state.level, .compact)
    XCTAssertEqual(coordinator.state.effectiveLevel, .compact)
    XCTAssertEqual(coordinator.state.transitionCause, .gesture)
  }

  func testHoverStateTracksPointerAtCompactLevel() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setLevel(.compact)

    coordinator.setHovering(true)
    XCTAssertTrue(coordinator.state.isHovering)

    coordinator.setHovering(false)
    XCTAssertFalse(coordinator.state.isHovering)
  }

  func testDepthAndExpandedComponentIntentsFollowThreeLevelContract() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .media)

    coordinator.apply(.advanceDepth)
    coordinator.apply(.advanceDepth)

    XCTAssertEqual(coordinator.state.level, .expanded)

    coordinator.apply(.nextComponent)

    XCTAssertEqual(coordinator.state.selectedComponent, .media)
    XCTAssertEqual(coordinator.state.level, .compact)

    coordinator.apply(.retreatDepth)

    XCTAssertEqual(coordinator.state.level, .hardware)
  }

  func testExpandedComponentSelectionPublishesOneAtomicCompactState() {
    var states: [SurfaceNavigationState] = []
    let coordinator = SurfaceNavigationCoordinator(
      onStateChange: { states.append($0) }
    )
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .media)
    XCTAssertEqual(coordinator.state.level, .compact)
    coordinator.apply(.advanceDepth)
    XCTAssertEqual(coordinator.state.level, .expanded)
    let publicationCount = states.count

    coordinator.apply(.nextComponent)

    XCTAssertEqual(states.count, publicationCount + 1)
    XCTAssertEqual(states.last?.selectedComponent, .media)
    XCTAssertEqual(states.last?.level, .compact)
  }

  func testExpandedMediaRetreatPublishesOneSameComponentCompactState() {
    var states: [SurfaceNavigationState] = []
    let coordinator = SurfaceNavigationCoordinator(
      onStateChange: { states.append($0) }
    )
    coordinator.setAvailability(true, for: .priorities)
    coordinator.beginMediaSession("session-1")
    coordinator.setLevel(.expanded)
    let originalSelectionSource = coordinator.state.selectionSource
    let publicationCount = states.count

    coordinator.apply(.retreatDepth)

    XCTAssertEqual(states.count, publicationCount + 1)
    XCTAssertEqual(states.last?.selectedComponent, .media)
    XCTAssertEqual(states.last?.selectionSource, originalSelectionSource)
    XCTAssertEqual(states.last?.level, .compact)
    XCTAssertTrue(coordinator.isAvailable(.media))
  }

  func testPointerExitReturnsExpandedMediaToCompact() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.beginMediaSession("session-1")
    coordinator.setLevel(.expanded)

    coordinator.setHovering(false)

    XCTAssertEqual(coordinator.state.selectedComponent, .media)
    XCTAssertEqual(coordinator.state.level, .compact)
  }

  func testPointerExitReturnsExpandedPrioritiesToCompact() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.select(.priorities)
    coordinator.setLevel(.expanded)

    coordinator.setHovering(false)

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.level, .compact)
  }

  func testExpandedMediaNextComponentBehaviorRemainsUnchanged() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.beginMediaSession("session-1")
    coordinator.setLevel(.expanded)

    coordinator.apply(.nextComponent)

    XCTAssertEqual(coordinator.state.selectedComponent, .priorities)
    XCTAssertEqual(coordinator.state.selectionSource, .manual)
    XCTAssertEqual(coordinator.state.level, .compact)
  }

  func testCalendarBecomesFallbackWhenPrioritiesAreEmpty() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .priorities)
    coordinator.setAvailability(true, for: .calendar)

    coordinator.setAvailability(false, for: .priorities)

    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
    XCTAssertEqual(coordinator.state.selectionSource, .fallback)
  }

  func testMediaExitFallsBackToCalendarWhenPrioritiesAreEmpty() {
    let coordinator = SurfaceNavigationCoordinator()
    coordinator.setAvailability(true, for: .calendar)
    coordinator.beginMediaSession("session-1")

    coordinator.endMediaSession("session-1")

    XCTAssertEqual(coordinator.state.selectedComponent, .calendar)
    XCTAssertEqual(coordinator.state.selectionSource, .mediaExit)
  }
}
