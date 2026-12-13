import XCTest

@testable import Keep3

final class IslandInteractionTests: XCTestCase {
  private func event(_ x: Double, _ y: Double, _ phase: TopSurfaceGesturePhase)
    -> SurfaceScrollEvent
  {
    .init(deltaX: x, deltaY: y, isPrecise: true, physicalPhase: phase, momentumPhase: .none)
  }

  private func media(_ level: SurfaceLevel = .expanded) -> SurfaceGestureRecognizer {
    var gesture = SurfaceGestureRecognizer()
    gesture.updateContext(
      .init(component: .media, level: level, generation: 9, mediaSessionID: "a"))
    return gesture
  }

  func testExactTriggerWaitsUntilStrictlyBeyondNinetyPercent() {
    var recognizer = media()
    XCTAssertNil(recognizer.recognize(event(24, 0, .began)).feedbackIntent)
    XCTAssertFalse(recognizer.travel.isArmed)
    XCTAssertEqual(recognizer.recognize(event(0.25, 0, .changed)).feedbackIntent, .nextTrack)
    XCTAssertEqual(recognizer.handle(event(0, 0, .ended)), .nextTrack)
  }

  func testPullingBackDisarmsAndRearmingDoesNotDoubleCommit() {
    var recognizer = media()
    XCTAssertEqual(recognizer.recognize(event(25, 0, .began)).feedbackIntent, .nextTrack)
    XCTAssertNil(recognizer.recognize(event(-12, 0, .changed)).committedIntent)
    XCTAssertFalse(recognizer.travel.isArmed)
    XCTAssertNil(recognizer.handle(event(0, 0, .ended)))
    XCTAssertEqual(recognizer.travel, .zero)
    XCTAssertNil(recognizer.handle(event(25, 0, .began)))
    XCTAssertNil(recognizer.handle(event(-16, 0, .changed)))
    XCTAssertEqual(recognizer.recognize(event(-39, 0, .changed)).feedbackIntent, .previousTrack)
    XCTAssertEqual(recognizer.handle(event(0, 0, .ended)), .previousTrack)
    XCTAssertNil(recognizer.handle(event(0, 0, .ended)))
  }

  func testCycleHasTighterReversalThanHorizontalTrack() {
    var horizontal = media()
    var vertical = media()
    _ = horizontal.recognize(event(25, 0, .began))
    _ = vertical.recognize(event(0, 25, .began))
    _ = horizontal.recognize(event(-2.6, 0, .changed))
    _ = vertical.recognize(event(0, -2.6, .changed))
    XCTAssertTrue(horizontal.travel.isArmed)
    XCTAssertFalse(vertical.travel.isArmed)
    XCTAssertEqual(horizontal.handle(event(0, 0, .ended)), .nextTrack)
    XCTAssertNil(vertical.handle(event(0, 0, .ended)))
  }

  func testCancelledOrImpreciseInputDropsVisualStateAndPendingCommit() {
    var recognizer = media()
    _ = recognizer.recognize(event(5, 12, .began))
    XCTAssertGreaterThan(recognizer.travel.y, 0)
    _ = recognizer.recognize(event(0, 22, .changed))
    _ = recognizer.recognize(
      .init(
        deltaX: 0, deltaY: 5, isPrecise: false,
        physicalPhase: .changed, momentumPhase: .none))
    XCTAssertEqual(recognizer.travel, .zero)
    XCTAssertNil(recognizer.handle(event(0, 0, .ended)))
    _ = recognizer.recognize(event(40, 0, .began))
    recognizer.cancel()
    XCTAssertEqual(recognizer.travel, .zero)
    XCTAssertNil(recognizer.handle(event(0, 0, .ended)))
  }

  func testTiesWaitForDominanceAndReleaseCanWithdraw() {
    var gesture = media()
    XCTAssertNil(gesture.recognize(event(30, 30, .began)).feedbackIntent)
    XCTAssertEqual(gesture.recognize(event(4, 0, .changed)).feedbackIntent, .nextTrack)
    XCTAssertNil(gesture.handle(event(-20, 0, .ended)))
  }
}
