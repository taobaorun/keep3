import CoreGraphics
import Foundation

enum SurfaceGestureIntent: CaseIterable, Hashable, Sendable {
  case advanceDepth
  case retreatDepth
  case previousComponent
  case nextComponent
  case previousItem
  case nextItem
  case previousTrack
  case nextTrack
}

struct SurfaceGestureRecognition: Equatable, Sendable {
  let feedbackIntent: SurfaceGestureIntent?
  let committedIntent: SurfaceGestureIntent?

  static let none = SurfaceGestureRecognition(
    feedbackIntent: nil,
    committedIntent: nil
  )
}

struct SurfaceGestureContext: Equatable, Sendable {
  let component: SurfaceComponentID
  let level: SurfaceLevel
  let generation: UInt64
  let mediaSessionID: String?
  let interactionFrameInScreen: CGRect
  let permitted: Set<SurfaceGestureIntent>
  let swipeUpCloses: Bool
  let applications: Bool

  init(
    component: SurfaceComponentID,
    level: SurfaceLevel,
    generation: UInt64,
    mediaSessionID: String? = nil,
    interactionFrameInScreen: CGRect = .infinite,
    permitted: Set<SurfaceGestureIntent> = Set(SurfaceGestureIntent.allCases),
    swipeUpCloses: Bool = false, applications: Bool = false
  ) {
    self.permitted = permitted
    self.swipeUpCloses = swipeUpCloses
    self.applications = applications
    self.component = component
    self.level = level
    self.generation = generation
    self.mediaSessionID = mediaSessionID
    self.interactionFrameInScreen = interactionFrameInScreen
  }
}

struct SurfaceTravel: Equatable, Sendable {
  var x: CGFloat = 0
  var y: CGFloat = 0
  var isArmed = false
  static let zero = Self()
}

struct SurfaceGestureRecognizer {
  static let lockThreshold: CGFloat = 24

  private enum Axis {
    case horizontal
    case vertical
  }

  private(set) var travel: SurfaceTravel = .zero
  private var context: SurfaceGestureContext?
  private var source: SurfaceInputSource?
  private var didGiveFeedback: SurfaceGestureIntent?
  private var accumulatedX: CGFloat = 0
  private var accumulatedY: CGFloat = 0
  private var lockedAxis: Axis?
  private var armedIntent: SurfaceGestureIntent?
  private var isTracking = false
  private var capturedInteractionFrame: CGRect?

  mutating func updateContext(_ context: SurfaceGestureContext?) {
    guard self.context != context else {
      return
    }
    self.context = context
    resetGesture()
  }

  mutating func handle(_ event: SurfaceScrollEvent) -> SurfaceGestureIntent? {
    recognize(event).committedIntent
  }

  mutating func recognize(
    _ event: SurfaceScrollEvent
  ) -> SurfaceGestureRecognition {
    guard context != nil, event.isPrecise, event.momentumPhase == .none,
      event.deltaX.isFinite, event.deltaY.isFinite,
      event.physicalPhase == .began || event.source == source
    else {
      resetGesture()
      return .none
    }

    switch event.physicalPhase {
    case .began:
      resetGesture()
      guard let context else {
        return .none
      }
      if let location = event.locationInScreen,
        !contextContains(location: location, context: context)
      {
        return .none
      }
      isTracking = true
      source = event.source
      capturedInteractionFrame = context.interactionFrameInScreen
      accumulate(event)
      return SurfaceGestureRecognition(
        feedbackIntent: lockAndArmIfEligible(),
        committedIntent: nil
      )
    case .changed:
      guard isTracking else {
        return .none
      }
      guard isInsideCapturedFrame(event.locationInScreen) else {
        resetGesture()
        return .none
      }
      accumulate(event)
      return SurfaceGestureRecognition(
        feedbackIntent: lockAndArmIfEligible(),
        committedIntent: nil
      )
    case .ended:
      guard isTracking else {
        return .none
      }
      guard isInsideCapturedFrame(event.locationInScreen) else {
        resetGesture()
        return .none
      }
      // A final reversal may arrive with the end event. Never arm on release.
      if event.deltaX != 0 || event.deltaY != 0 {
        let before = armedIntent
        accumulate(event)
        _ = lockAndArmIfEligible()
        if before != armedIntent { armedIntent = nil }
      }
      let intent = armedIntent
      resetGesture()
      return SurfaceGestureRecognition(
        feedbackIntent: nil,
        committedIntent: intent
      )
    case .cancelled, .none:
      resetGesture()
      return .none
    }
  }

  mutating func cancel() {
    context = nil
    resetGesture()
  }

  private mutating func accumulate(_ event: SurfaceScrollEvent) {
    // Keep the existing 24-unit threshold. Cap overshoot so a long swipe
    // needs only a short reversal to withdraw the action.
    let limit = Self.lockThreshold / 0.9
    accumulatedX += event.deltaX
    accumulatedY += event.deltaY
    if lockedAxis == nil, max(abs(accumulatedX), abs(accumulatedY)) >= Self.lockThreshold,
      abs(accumulatedX) != abs(accumulatedY)
    {
      lockedAxis = abs(accumulatedX) > abs(accumulatedY) ? .horizontal : .vertical
    }
    if lockedAxis != nil {
      accumulatedX = min(limit, max(-limit, accumulatedX))
      accumulatedY = min(limit, max(-limit, accumulatedY))
    }
  }

  private mutating func lockAndArmIfEligible() -> SurfaceGestureIntent? {
    guard let context else { return nil }
    let horizontal =
      lockedAxis == .horizontal
      || (lockedAxis == nil && abs(accumulatedX) > abs(accumulatedY))
    let delta = horizontal ? accumulatedX : accumulatedY
    let progress = min(1, abs(delta) / Self.lockThreshold * 0.9)
    let signed = delta < 0 ? -progress : progress

    let candidate: SurfaceGestureIntent?
    if horizontal {
      if context.applications || (context.component == .priorities && context.level == .expanded) {
        candidate = delta < 0 ? .previousItem : .nextItem
      } else if context.component == .media, context.mediaSessionID != nil {
        candidate = delta < 0 ? .previousTrack : .nextTrack
      } else {
        candidate = nil
      }
    } else if context.level == .expanded {
      if delta < 0 {
        candidate =
          context.component == .media || (context.swipeUpCloses && source == .trackpad)
          ? .retreatDepth : .previousComponent
      } else {
        candidate = .nextComponent
      }
    } else {
      candidate = delta < 0 ? .retreatDepth : .advanceDepth
    }
    guard let candidate, source == .keyboard || context.permitted.contains(candidate) else {
      travel = .zero
      armedIntent = nil
      return nil
    }

    let cycle = candidate == .nextComponent || candidate == .previousComponent
    if armedIntent != candidate || (cycle ? progress <= 0.85 : progress < 0.80) {
      armedIntent = nil
    }
    if lockedAxis != nil && progress > 0.90 {
      armedIntent = candidate
    }
    travel = SurfaceTravel(
      x: horizontal ? signed : 0, y: horizontal ? 0 : signed, isArmed: armedIntent != nil
    )
    guard let armedIntent, didGiveFeedback != armedIntent else { return nil }
    didGiveFeedback = armedIntent
    return armedIntent
  }

  private mutating func resetGesture() {
    travel = .zero
    source = nil
    didGiveFeedback = nil
    accumulatedX = 0
    accumulatedY = 0
    lockedAxis = nil
    armedIntent = nil
    isTracking = false
    capturedInteractionFrame = nil
  }

  private func contextContains(
    location: CGPoint,
    context: SurfaceGestureContext
  ) -> Bool {
    context.interactionFrameInScreen.contains(location)
  }

  private func isInsideCapturedFrame(_ location: CGPoint?) -> Bool {
    guard let location, let capturedInteractionFrame else {
      return true
    }
    return capturedInteractionFrame.contains(location)
  }
}
