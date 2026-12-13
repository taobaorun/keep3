import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class TopSurfacePanelTests: XCTestCase {
  func testPanelCannotTakeKeyboardFocus() throws {
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 280, height: 44)),
      content: try makeContent(title: "当前重点")
    )

    XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)
    XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
  }

  func testPanelAllowsFocusOnlyDuringExplicitKeyboardNavigation() throws {
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true)
    )

    panel.beginKeyboardNavigation(activateApplication: false)
    XCTAssertTrue(panel.canBecomeKey)

    panel.endKeyboardNavigation()
    XCTAssertFalse(panel.canBecomeKey)
  }

  func testMediaTakeoverPreservesExplicitKeyboardNavigation() throws {
    let frame = CGRect(x: 100, y: 100, width: 360, height: 216)
    let panel = TopSurfacePanel(
      layout: floatingLayout(frame),
      content: try makeContent(title: "当前重点", isExpanded: true)
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }
    panel.beginKeyboardNavigation(activateApplication: false)
    XCTAssertTrue(panel.canBecomeKey)

    let media = MediaSurfacePayload(
      sessionID: "session-1",
      contentRevision: 1,
      isExpanded: true,
      areControlsEnabled: true
    )
    panel.update(layout: floatingLayout(frame), content: .media(media))

    XCTAssertTrue(panel.canBecomeKey)
  }

  func testKeyboardGuidanceFollowsTheCurrentPanelContent() throws {
    let frame = CGRect(x: 100, y: 100, width: 360, height: 216)
    let panel = TopSurfacePanel(
      layout: floatingLayout(frame),
      content: try makeContent(title: "当前重点", isExpanded: true)
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }

    panel.beginKeyboardNavigation(activateApplication: false)
    XCTAssertEqual(
      panel.renderedKeyboardNavigationGuidance,
      .priorities(itemCount: 1, level: .expanded)
    )

    let media = MediaSurfacePayload(
      sessionID: "keyboard-guidance",
      contentRevision: 1,
      isExpanded: false,
      areControlsEnabled: true,
      session: MediaSession.normalize(
        .init(
          sessionID: "keyboard-guidance",
          sourceBundleIdentifier: nil,
          title: "Track",
          artist: nil,
          duration: nil,
          progress: nil,
          capabilities: ["next"]
        )
      )
    )
    panel.update(layout: floatingLayout(frame), content: .media(media))

    XCTAssertEqual(
      panel.renderedKeyboardNavigationGuidance,
      .media(capabilities: [.next])
    )
    XCTAssertEqual(panel.rendered.frameAnimationKind, .none)
  }

  func testKeyboardGuidanceOnlyAdvertisesAvailableActionsAtEachLevel() {
    let hardwarePriority = TopSurfaceKeyboardNavigationGuidance.priorities(
      itemCount: 1,
      level: .hardware
    )
    XCTAssertTrue(hardwarePriority.accessibilityInstructions.contains("↓ 显示表面"))
    XCTAssertFalse(hardwarePriority.accessibilityInstructions.contains("↑"))

    let compactPriority = TopSurfaceKeyboardNavigationGuidance.priorities(
      itemCount: 2,
      level: .compact
    )
    XCTAssertTrue(compactPriority.accessibilityInstructions.contains("←/→ 浏览重点"))
    XCTAssertTrue(compactPriority.accessibilityInstructions.contains("↑ 隐藏表面"))
    XCTAssertTrue(compactPriority.accessibilityInstructions.contains("↓ 展开当前表面"))

    let expandedPriority = TopSurfaceKeyboardNavigationGuidance.priorities(
      itemCount: 1,
      level: .expanded,
      hasAlternativeComponents: false
    )
    XCTAssertFalse(expandedPriority.accessibilityInstructions.contains("上一个表面"))
    XCTAssertFalse(expandedPriority.accessibilityInstructions.contains("下一个表面"))

    let calendar = TopSurfaceKeyboardNavigationGuidance.calendar(
      level: .expanded,
      hasAlternativeComponents: true
    )
    XCTAssertTrue(calendar.accessibilityInstructions.contains("↑ 上一个表面"))
    XCTAssertTrue(calendar.accessibilityInstructions.contains("↓ 下一个表面"))

    let media = TopSurfaceKeyboardNavigationGuidance.media(
      capabilities: [.next],
      level: .expanded,
      hasAlternativeComponents: false
    )
    XCTAssertTrue(media.accessibilityInstructions.contains("→ 下一首"))
    XCTAssertTrue(media.accessibilityInstructions.contains("↑ 返回普通播放器"))
    XCTAssertFalse(media.accessibilityInstructions.contains("↓ 下一个表面"))
  }

  func testKeyboardCommandsAcceptOnlyUnmodifiedNavigationKeys() {
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(keyCode: 123, modifiers: []),
      .previous
    )
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(keyCode: 124, modifiers: []),
      .next
    )
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(keyCode: 126, modifiers: []),
      .surfaceUp
    )
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(keyCode: 125, modifiers: []),
      .surfaceDown
    )
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(
        keyCode: 124,
        modifiers: [.numericPad, .function]
      ),
      .next
    )
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(keyCode: 53, modifiers: []),
      .dismiss
    )
    XCTAssertEqual(
      TopSurfaceKeyboardCommand(keyCode: 36, modifiers: []),
      .openItem
    )
    XCTAssertNil(
      TopSurfaceKeyboardCommand(keyCode: 123, modifiers: [.command])
    )
    XCTAssertNil(TopSurfaceKeyboardCommand(keyCode: 123, modifiers: [.option]))
    XCTAssertNil(TopSurfaceKeyboardCommand(keyCode: 123, modifiers: [.control]))
    XCTAssertNil(TopSurfaceKeyboardCommand(keyCode: 123, modifiers: [.shift]))
    XCTAssertNil(TopSurfaceKeyboardCommand(keyCode: 0, modifiers: []))
  }

  func testExplicitKeyboardSessionRoutesHorizontalArrowsExactlyOnce() throws {
    var directions: [TopSurfaceBrowseDirection] = []
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true),
      actions: .init(onBrowse: { directions.append($0) })
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }

    panel.beginKeyboardNavigation(activateApplication: false)
    panel.makeKeyAndOrderFront(nil)
    try XCTSkipUnless(
      panel.isKeyWindow,
      "WindowServer did not grant key-window ownership"
    )
    XCTAssertTrue(panel.makeFirstResponder(panel.contentView))

    panel.sendEvent(keyDownEvent(keyCode: 123, windowNumber: panel.windowNumber))
    panel.sendEvent(keyDownEvent(keyCode: 124, windowNumber: panel.windowNumber))

    XCTAssertEqual(directions, [.previous, .next])
  }

  func testExplicitKeyboardSessionEmitsOneCompleteGesturePerVerticalArrow()
    throws
  {
    var events: [SurfaceScrollEvent] = []
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true),
      actions: .init(onScroll: { events.append($0) })
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }

    panel.beginKeyboardNavigation(activateApplication: false)
    panel.makeKeyAndOrderFront(nil)
    try XCTSkipUnless(
      panel.isKeyWindow,
      "WindowServer did not grant key-window ownership"
    )
    XCTAssertTrue(panel.makeFirstResponder(panel.contentView))

    panel.sendEvent(keyDownEvent(keyCode: 126, windowNumber: panel.windowNumber))
    panel.sendEvent(keyDownEvent(keyCode: 125, windowNumber: panel.windowNumber))

    XCTAssertEqual(events.map(\.deltaY), [-30, 0, 30, 0])
    XCTAssertEqual(
      events.map(\.physicalPhase),
      [.began, .ended, .began, .ended]
    )
  }

  func testKeyboardSessionPassesArrowThroughAfterPanelLosesKeyStatus() throws {
    var directions: [TopSurfaceBrowseDirection] = []
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true),
      actions: .init(onBrowse: { directions.append($0) })
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }

    panel.beginKeyboardNavigation(activateApplication: false)
    panel.resignKey()

    panel.sendEvent(keyDownEvent(keyCode: 124, windowNumber: panel.windowNumber))

    XCTAssertTrue(directions.isEmpty)
  }

  func testDisabledKeyboardSessionDoesNotRouteArrows() throws {
    var directions: [TopSurfaceBrowseDirection] = []
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true),
      actions: .init(onBrowse: { directions.append($0) })
    )
    defer { panel.orderOut(nil) }

    panel.sendEvent(keyDownEvent(keyCode: 124, windowNumber: panel.windowNumber))

    XCTAssertTrue(directions.isEmpty)
  }

  func testExplicitKeyboardSessionDoesNotRouteModifiedArrows() throws {
    var directions: [TopSurfaceBrowseDirection] = []
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true),
      actions: .init(onBrowse: { directions.append($0) })
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }
    panel.beginKeyboardNavigation(activateApplication: false)
    panel.makeKeyAndOrderFront(nil)
    try XCTSkipUnless(
      panel.isKeyWindow,
      "WindowServer did not grant key-window ownership"
    )
    XCTAssertTrue(panel.makeFirstResponder(panel.contentView))

    for modifier: NSEvent.ModifierFlags in [
      .command, .option, .control, .shift,
    ] {
      panel.sendEvent(
        keyDownEvent(
          keyCode: 124,
          modifiers: modifier,
          windowNumber: panel.windowNumber
        )
      )
    }

    XCTAssertTrue(directions.isEmpty)
  }

  func testKeyboardSessionPassesArrowThroughAfterEventViewLosesFocus() throws {
    var directions: [TopSurfaceBrowseDirection] = []
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 360, height: 216)),
      content: try makeContent(title: "当前重点", isExpanded: true),
      actions: .init(onBrowse: { directions.append($0) })
    )
    defer {
      panel.endKeyboardNavigation()
      panel.orderOut(nil)
    }

    panel.beginKeyboardNavigation(activateApplication: false)
    panel.makeKeyAndOrderFront(nil)
    try XCTSkipUnless(
      panel.isKeyWindow,
      "WindowServer did not grant key-window ownership"
    )
    XCTAssertTrue(panel.makeFirstResponder(nil))

    panel.sendEvent(keyDownEvent(keyCode: 124, windowNumber: panel.windowNumber))

    XCTAssertTrue(directions.isEmpty)
  }

  func testPanelUsesStatusLevelAndJoinsSpaces() throws {
    let panel = TopSurfacePanel(
      layout: floatingLayout(CGRect(x: 100, y: 100, width: 280, height: 44)),
      content: try makeContent(title: "当前重点")
    )

    XCTAssertEqual(panel.level, .mainMenu + 3)
    XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
    XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    XCTAssertTrue(panel.collectionBehavior.contains(.ignoresCycle))
    XCTAssertFalse(panel.hidesOnDeactivate)
    XCTAssertEqual(panel.sharingType, .readOnly)
  }

  func testNotchAttachedPanelDoesNotRenderAsDetachedCapsule() throws {
    let presentationStyle = TopSurfacePresentationStyle.notchAttached(
      notchSize: CGSize(width: 185, height: 32)
    )
    let panel = TopSurfacePanel(
      layout: SurfaceLayout(
        panelFrame: CGRect(x: 100, y: 100, width: 377, height: 216),
        surfaceFrameInPanel: CGRect(x: 0, y: 184, width: 377, height: 32),
        obstructionSize: CGSize(width: 185, height: 32)
      ),
      content: try makeContent(title: "当前重点")
    )

    XCTAssertEqual(panel.rendered.presentationStyle, presentationStyle)
    XCTAssertEqual(
      panel.rendered.layout.surfaceFrameInPanel,
      CGRect(x: 0, y: 184, width: 377, height: 32)
    )
    XCTAssertFalse(panel.hasShadow)

    let path = TopSurfaceShape(
      presentationStyle: presentationStyle,
      isExpanded: false
    ).path(in: CGRect(x: 0, y: 0, width: 377, height: 32))

    XCTAssertTrue(path.contains(CGPoint(x: 188.5, y: 1)))
    XCTAssertTrue(path.contains(CGPoint(x: 10, y: 1)))
    XCTAssertTrue(path.contains(CGPoint(x: 10, y: 16)))
  }

  func testNotchShouldersDoNotCutIntoVerticalSides() {
    let shape = TopSurfaceShape(
      presentationStyle: .notchAttached(notchSize: CGSize(width: 185, height: 32)),
      isExpanded: true
    )
    let rect = CGRect(x: 100.25, y: 0, width: 384, height: 184)
    let path = shape.path(in: rect)
    let left = rect.minX + shape.shoulder + 0.25
    let right = rect.maxX - shape.shoulder - 0.25

    for depth in 1...Int(shape.shoulder) {
      let y = rect.minY + CGFloat(depth)
      XCTAssertTrue(path.contains(CGPoint(x: left, y: y)), "Left shoulder cuts in at \(depth) pt")
      XCTAssertTrue(path.contains(CGPoint(x: right, y: y)), "Right shoulder cuts in at \(depth) pt")
    }
  }

  func testNotchShouldersStayMirroredThroughoutOpeningAndQuickPeek() throws {
    let style = TopSurfacePresentationStyle.notchAttached(notchSize: CGSize(width: 185, height: 32))
    let expanded = TopSurfaceShape(presentationStyle: style, isExpanded: true)
    for preview in [false, true] {
      let start = TopSurfaceShape(
        presentationStyle: style, isExpanded: false, isQuickPeek: preview)
      for step in 0...16 {
        let progress = CGFloat(step) / 16
        var section = start
        var delta = expanded.animatableData - start.animatableData
        delta.scale(by: progress)
        section.animatableData += delta
        let initialHeight: CGFloat = preview ? 64 : 32
        let width = 273 + progress * (384 - 273)
        let rect = CGRect(
          x: 293.25 - width / 2, y: 0.5, width: width,
          height: initialHeight + progress * (175 - initialHeight))
        // Rasterize the actual path around a pixel-aligned axis. A bounding
        // box cannot detect a curve turning back into one vertical wall.
        let scale: CGFloat = 4
        let columns = 2 * Int(ceil(width * scale / 2))
        let rows = Int(ceil(section.shoulder * scale)) + 2
        let image = try XCTUnwrap(
          CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        image.setFillColor(gray: 0, alpha: 1)
        image.fill(CGRect(x: 0, y: 0, width: columns, height: rows))
        image.translateBy(x: CGFloat(columns) / 2, y: 0)
        image.scaleBy(x: scale, y: scale)
        image.translateBy(x: -rect.midX, y: -rect.minY)
        image.addPath(section.path(in: rect).cgPath)
        image.setFillColor(gray: 1, alpha: 1)
        image.fillPath()
        let pixels = try XCTUnwrap(image.data).assumingMemoryBound(to: UInt8.self)
        var worst = 0
        for row in 0..<rows {
          let line = pixels.advanced(by: row * image.bytesPerRow)
          let range = 0..<(columns / 2)
          let left = try XCTUnwrap(range.first { line[$0] >= 128 })
          let right = try XCTUnwrap(range.first { line[columns - 1 - $0] >= 128 })
          worst = max(worst, abs(left - right))
        }
        XCTAssertLessThanOrEqual(worst, 1, "4x raster, step \(step), quick peek \(preview)")
      }
    }
  }

  func testFocusTitleCardBackingOnlyAppearsForNotchedCardFold() {
    let notched = TopSurfacePresentationStyle.notchAttached(
      notchSize: CGSize(width: 185, height: 32)
    )

    XCTAssertTrue(
      FocusTitleCardBackingPolicy.shouldShow(
        presentationStyle: notched,
        transition: .cardFlip(duration: 0.22)
      )
    )
    XCTAssertFalse(
      FocusTitleCardBackingPolicy.shouldShow(
        presentationStyle: .floatingCapsule,
        transition: .cardFlip(duration: 0.22)
      )
    )
    XCTAssertFalse(
      FocusTitleCardBackingPolicy.shouldShow(
        presentationStyle: notched,
        transition: .instant
      )
    )
    XCTAssertFalse(
      FocusTitleCardBackingPolicy.shouldShow(
        presentationStyle: notched,
        transition: .crossfade(duration: 0.12)
      )
    )
  }

  func testHostedMediaSurfaceConvertsTopAnchoredPanelCoordinatesToSwiftUI() {
    let layout = SurfaceLayout(
      panelFrame: CGRect(x: 100, y: 500, width: 344, height: 170),
      surfaceFrameInPanel: CGRect(x: 35.5, y: 106, width: 273, height: 64),
      obstructionSize: nil
    )

    XCTAssertEqual(
      layout.centerInSwiftUICoordinates,
      CGPoint(x: 172, y: 32)
    )
  }

  func testHoverEffectSlightlyEnlargesTheCapsule() {
    let resting = TopSurfaceHoverEffect(isActive: false)
    let hovered = TopSurfaceHoverEffect(isActive: true)

    XCTAssertEqual(resting.scaleX, 1)
    XCTAssertEqual(resting.scaleY, 1)
    XCTAssertGreaterThan(hovered.scaleX, resting.scaleX)
    XCTAssertGreaterThan(hovered.scaleY, resting.scaleY)
    XCTAssertLessThanOrEqual(hovered.scaleX, 1.03)
    XCTAssertLessThanOrEqual(hovered.scaleY, 1.06)
  }

  func testSurfacePressEffectUsesAsymmetricMotionAndReducedMotionFallback() {
    let resting = SurfacePressEffect(isPressed: false, reduceMotion: false)
    let pressed = SurfacePressEffect(isPressed: true, reduceMotion: false)
    let reduced = SurfacePressEffect(isPressed: true, reduceMotion: true)

    XCTAssertEqual(resting.scale, 1)
    XCTAssertEqual(resting.opacity, 1)
    XCTAssertEqual(resting.duration, InteractionMotion.pressOutDuration)
    XCTAssertEqual(pressed.scale, 0.97)
    XCTAssertEqual(pressed.opacity, 0.92)
    XCTAssertEqual(pressed.duration, InteractionMotion.pressInDuration)
    XCTAssertEqual(reduced.scale, 1)
    XCTAssertEqual(reduced.opacity, 0.92)
    XCTAssertEqual(reduced.duration, InteractionMotion.reducedMotionDuration)
    XCTAssertEqual(InteractionMotion.transientEntranceDuration, 0.18)
    XCTAssertEqual(InteractionMotion.transientExitDuration, 0.12)
    XCTAssertEqual(InteractionMotion.stateChangeDuration, 0.16)
  }

  func testKeyboardVisibilityKeepsLogicalHardwareSessionVisibleAtCompactLevel() {
    XCTAssertEqual(
      KeyboardSurfaceVisibilityPolicy.visibleLevel(
        logicalLevel: .hardware,
        keyboardNavigationActive: true
      ),
      .compact
    )
    XCTAssertEqual(
      KeyboardSurfaceVisibilityPolicy.visibleLevel(
        logicalLevel: .hardware,
        keyboardNavigationActive: false
      ),
      .hardware
    )
    XCTAssertEqual(
      KeyboardSurfaceVisibilityPolicy.visibleLevel(
        logicalLevel: .expanded,
        keyboardNavigationActive: true
      ),
      .expanded
    )
  }

  func testFrameAnimationDistinguishesUserActionsFromContentChanges() throws {
    let compact = try makeContent(title: "标题")
    let expanded = TopSurfacePanelContent.focus(
      TopSurfaceContent(
        item: try FocusItem(title: "标题"), position: 1, itemCount: 1, isCurrentFocus: true,
        isExpanded: true,
        navigationContext: .init(availableComponents: [.priorities], transitionCause: .gesture)
      )
    )
    let supporting = TopSurfacePanelContent.focus(
      TopSurfaceContent(
        item: try FocusItem(title: "标题", details: "说明"), position: 1, itemCount: 1,
        isCurrentFocus: true, isExpanded: false
      )
    )
    XCTAssertEqual(expanded.frameAnimation(from: compact, keyboardNavigationActive: false), .level)
    XCTAssertEqual(expanded.frameAnimation(from: compact, keyboardNavigationActive: true), .none)
    XCTAssertEqual(supporting.frameAnimation(from: compact, keyboardNavigationActive: false), .none)
  }

  func testFrameAnimationSeparatesMediaGesturesKeyboardAndAutomaticExit() throws {
    func media(
      direction: MediaTrackDirection? = nil,
      cause: SurfaceTransitionCause = .contentUpdate,
      expanded: Bool = false
    ) -> TopSurfacePanelContent {
      .media(
        MediaSurfacePayload(
          sessionID: "track", contentRevision: 1, isExpanded: expanded, areControlsEnabled: true,
          trackChangeDirection: direction,
          navigationContext: .init(
            availableComponents: [.media, .priorities], transitionCause: cause)
        )
      )
    }
    let settled = media()
    let change = media(direction: .next)
    let keyboard = media(direction: .next, cause: .keyboard)
    let exit = TopSurfacePanelContent.focus(
      TopSurfaceContent(
        item: try FocusItem(title: "标题"), position: 1, itemCount: 1, isCurrentFocus: true,
        isExpanded: false,
        navigationContext: .init(availableComponents: [.priorities], transitionCause: .mediaExit)
      )
    )
    XCTAssertEqual(
      change.frameAnimation(from: settled, keyboardNavigationActive: false), .mediaTransient)
    XCTAssertEqual(keyboard.frameAnimation(from: settled, keyboardNavigationActive: true), .none)
    // The navigation cause can outlive the keyboard session while media keeps updating.
    XCTAssertEqual(
      keyboard.frameAnimation(from: settled, keyboardNavigationActive: false), .mediaTransient)
    XCTAssertEqual(
      exit.frameAnimation(from: media(expanded: true), keyboardNavigationActive: false), .none)
    XCTAssertEqual(
      media(cause: .gesture).frameAnimation(from: exit, keyboardNavigationActive: false), .level)
  }

  func testLatestWinsFocusTitlePresentationBoundsLayersAndCancelsStaleCompletion() {
    let firstID = UUID()
    let secondID = UUID()
    let thirdID = UUID()
    var presentation = LatestWinsFocusTitlePresentation(
      itemID: firstID,
      title: "第一项"
    )

    let firstToken = presentation.prepareSwitch(
      itemID: secondID,
      title: "第二项",
      animates: true
    )!
    presentation.animateSwitch(token: firstToken)
    XCTAssertEqual(presentation.layers.map(\.id), [firstID, secondID])

    let secondToken = presentation.prepareSwitch(
      itemID: thirdID,
      title: "第三项",
      animates: true
    )!
    XCTAssertEqual(presentation.layers.map(\.id), [secondID, thirdID])
    XCTAssertLessThanOrEqual(presentation.layers.count, 2)

    presentation.completeSwitch(token: firstToken)
    XCTAssertEqual(presentation.layers.map(\.id), [secondID, thirdID])

    presentation.animateSwitch(token: secondToken)
    presentation.completeSwitch(token: secondToken)
    XCTAssertEqual(presentation.layers.map(\.id), [thirdID])
  }

  func testHoverRegionStaysEnteredWhenTheSurfaceExpandsUnderThePointer() {
    var region = TopSurfaceHoverRegion(
      activeFrame: CGRect(x: 79.5, y: 184, width: 185, height: 32)
    )
    let pointer = CGPoint(x: 172, y: 200)

    XCTAssertEqual(region.reconcile(pointerLocation: pointer), true)
    XCTAssertNil(
      region.updateActiveFrame(
        CGRect(x: 35.5, y: 184, width: 273, height: 32),
        pointerLocation: pointer
      )
    )
    XCTAssertTrue(region.isPointerInside)
    XCTAssertEqual(
      region.reconcile(pointerLocation: CGPoint(x: 20, y: 200)),
      false
    )
  }

  func testCompactNotchContentReservesThePhysicalCameraHousing() {
    let layout = NotchCompactContentLayout(
      surfaceSize: CGSize(width: 377, height: 32),
      obstructionSize: CGSize(width: 185, height: 32)
    )

    XCTAssertEqual(layout.leftWingFrame.width, 96, accuracy: 0.001)
    XCTAssertEqual(layout.rightWingFrame.width, 96, accuracy: 0.001)
    XCTAssertEqual(layout.obstructionFrame.width, 185, accuracy: 0.001)
    XCTAssertEqual(layout.leftWingFrame.maxX, layout.obstructionFrame.minX)
    XCTAssertEqual(layout.obstructionFrame.maxX, layout.rightWingFrame.minX)
    XCTAssertFalse(layout.leftWingFrame.intersects(layout.obstructionFrame))
    XCTAssertFalse(layout.rightWingFrame.intersects(layout.obstructionFrame))
  }

  func testFloatingCompactTitleGetsTheFiniteRemainingWidth() {
    let minimumLayout = FloatingCompactTitleLayout(surfaceWidth: 220)
    let standardLayout = FloatingCompactTitleLayout(surfaceWidth: 280)

    XCTAssertEqual(minimumLayout.titleWidth, 146, accuracy: 0.001)
    XCTAssertEqual(standardLayout.titleWidth, 206, accuracy: 0.001)
    XCTAssertEqual(
      FloatingCompactTitleLayout(surfaceWidth: 40).titleWidth,
      0,
      accuracy: 0.001
    )
  }

  func testControllerShowsRepositionsAndRemovesOnePanel() throws {
    let controller = TopSurfaceController()
    let initialFrame = CGRect(x: 100, y: 500, width: 280, height: 44)
    let movedFrame = CGRect(x: 400, y: 520, width: 360, height: 216)
    defer { controller.remove() }

    let initial = try makeContent(title: "写 Keep3")
    controller.show(layout: floatingLayout(initialFrame), content: initial)

    let originalPanel = try XCTUnwrap(controller.panel)
    XCTAssertEqual(originalPanel.frame, initialFrame)
    XCTAssertTrue(originalPanel.isVisible)
    XCTAssertEqual(originalPanel.rendered.content, initial)
    let expanded = try makeContent(title: "发布 Keep3", isExpanded: true)
    controller.show(layout: floatingLayout(movedFrame), content: expanded)

    XCTAssertTrue(controller.panel === originalPanel)
    XCTAssertEqual(controller.panel?.frame, movedFrame)
    XCTAssertEqual(originalPanel.rendered.content, expanded)

    controller.remove()

    XCTAssertNil(controller.panel)
    XCTAssertFalse(originalPanel.isVisible)
  }

  func testControllerReusesAndRightSizesNotchedPanelAcrossLevels() throws {
    let controller = TopSurfaceController()
    let compactPanelFrame = CGRect(x: 675, y: 1_085, width: 377, height: 32)
    let expandedPanelFrame = CGRect(x: 683, y: 901, width: 360, height: 216)
    let compactLayout = SurfaceLayout(
      panelFrame: compactPanelFrame,
      surfaceFrameInPanel: CGRect(origin: .zero, size: compactPanelFrame.size),
      obstructionSize: CGSize(width: 185, height: 32)
    )
    let expandedLayout = SurfaceLayout(
      panelFrame: expandedPanelFrame,
      surfaceFrameInPanel: CGRect(origin: .zero, size: expandedPanelFrame.size),
      obstructionSize: CGSize(width: 185, height: 32)
    )
    defer { controller.remove() }

    controller.show(
      layout: compactLayout,
      content: try makeContent(title: "写 Keep3")
    )
    let panel = try XCTUnwrap(controller.panel)

    controller.show(
      layout: expandedLayout,
      content: try makeContent(title: "写 Keep3", isExpanded: true)
    )

    XCTAssertEqual(panel.frame, expandedPanelFrame)
    XCTAssertEqual(
      panel.rendered.layout.surfaceFrameInPanel,
      expandedLayout.surfaceFrameInPanel
    )
    XCTAssertTrue(controller.panel === panel)
  }

  func testControllerCanReuseTheSamePanelForMediaAndFocus() throws {
    let controller = TopSurfaceController()
    let frame = CGRect(x: 100, y: 500, width: 310, height: 44)
    defer { controller.remove() }

    controller.show(
      layout: floatingLayout(frame),
      content: try makeContent(title: "写 Keep3")
    )
    let panel = try XCTUnwrap(controller.panel)
    let media = MediaSurfacePayload(
      sessionID: "session-1",
      contentRevision: 1,
      isExpanded: false,
      areControlsEnabled: true,
      session: MediaSession.normalize(
        .init(
          sessionID: "session-1",
          sourceBundleIdentifier: "com.netease.163music",
          title: "Track",
          artist: "Artist",
          duration: nil,
          progress: nil,
          capabilities: ["playPause"]
        )
      ),
      playbackState: .playing
    )
    let layout = SurfaceLayout(
      panelFrame: frame,
      surfaceFrameInPanel: CGRect(origin: .zero, size: frame.size),
      obstructionSize: nil
    )

    controller.show(layout: layout, content: .media(media))

    XCTAssertTrue(controller.panel === panel)
    XCTAssertEqual(panel.rendered.content, .media(media))

    let focus = try makeContent(title: "发布 Keep3")
    controller.show(layout: floatingLayout(frame), content: focus)
    XCTAssertEqual(panel.rendered.content, focus)
  }

  func testControllerCanReuseTheSamePanelForCalendar() throws {
    let controller = TopSurfaceController()
    let compactFrame = CGRect(x: 100, y: 500, width: 280, height: 44)
    let expandedFrame = CGRect(x: 60, y: 328, width: 360, height: 216)
    defer { controller.remove() }

    controller.show(
      layout: floatingLayout(compactFrame),
      content: try makeContent(title: "写 Keep3")
    )
    let panel = try XCTUnwrap(controller.panel)
    let payload = CalendarSurfacePayload(
      state: .content(
        events: [],
        isRefreshing: false,
        refreshFailure: nil
      ),
      level: .expanded,
      revision: 1
    )
    let layout = SurfaceLayout(
      panelFrame: expandedFrame,
      surfaceFrameInPanel: CGRect(origin: .zero, size: expandedFrame.size),
      obstructionSize: nil
    )

    controller.show(layout: layout, content: .calendar(payload))

    XCTAssertTrue(controller.panel === panel)
    XCTAssertEqual(panel.rendered.content, .calendar(payload))
    XCTAssertEqual(panel.frame, expandedFrame)
  }

  func testKeyboardSessionConsumesOnlyItsOwnRestoration() {
    let session = TopSurfaceKeyboardSession()
    var restored: [String] = []
    session.begin(restoration: TopSurfaceApplicationRestoration { restored.append("first") })
    session.begin(restoration: TopSurfaceApplicationRestoration { restored.append("duplicate") })
    session.finish(restoringApplication: true)?.restoreIfAvailable()
    session.finish(restoringApplication: true)?.restoreIfAvailable()
    XCTAssertEqual(restored, ["first"])
    XCTAssertFalse(session.isActive)

    session.begin(restoration: TopSurfaceApplicationRestoration { restored.append("old") })
    XCTAssertNil(session.finish(restoringApplication: false))
    session.begin(restoration: nil)
    XCTAssertTrue(session.isActive)
    XCTAssertNil(session.finish(restoringApplication: true))
    XCTAssertEqual(restored, ["first"])
  }

  func testFirstPointerExpansionAfterKeyboardDismissalStillAnimates() throws {
    let layout = floatingLayout(CGRect(x: 100, y: 500, width: 360, height: 216))
    let panel = TopSurfacePanel(
      layout: layout, content: try makeContent(title: "写 Keep3", isExpanded: true)
    )
    defer { panel.orderOut(nil) }
    panel.beginKeyboardNavigation(activateApplication: false)
    panel.update(layout: layout, content: try makeContent(title: "写 Keep3"))
    XCTAssertEqual(panel.rendered.frameAnimationKind, .none)
    panel.endKeyboardNavigation()

    let expanded = TopSurfaceContent(
      item: try FocusItem(title: "写 Keep3"), position: 1, itemCount: 1, isCurrentFocus: true,
      isExpanded: true,
      navigationContext: .init(availableComponents: [.priorities], transitionCause: .pointer)
    )
    panel.update(layout: layout, content: .focus(expanded))
    XCTAssertEqual(panel.rendered.frameAnimationKind, .level)
  }

  func testActionsAreRoutedOnlyToTheDisplayedComponent() throws {
    var directions: [TopSurfaceBrowseDirection] = []
    var commands: [MediaSurfaceAction] = []
    var events: [String] = []
    let actions = TopSurfaceActions(
      onDismiss: { events.append("dismiss") },
      onBrowse: { directions.append($0) },
      onOpenItem: { events.append("open") },
      onMediaAction: { commands.append($0) }
    )
    let priorities = try makeContent(title: "写 Keep3")
    let media = TopSurfacePanelContent.media(
      MediaSurfacePayload(
        sessionID: "track", contentRevision: 1, isExpanded: false, areControlsEnabled: true
      )
    )
    let calendar = TopSurfacePanelContent.calendar(
      CalendarSurfacePayload(state: .loading, level: .compact, revision: 1)
    )
    for content in [priorities, media, calendar, priorities] {
      actions.navigate(.previous, in: content)
      actions.navigate(.next, in: content)
      actions.openItem(in: content)
    }
    XCTAssertEqual(directions, [.previous, .next, .previous, .next])
    XCTAssertEqual(commands, [.previous, .next])
    XCTAssertEqual(events, ["open", "dismiss", "dismiss", "dismiss", "open", "dismiss"])
  }

  func testPanelSwitchesKeyboardTargetsWithoutReplacingTheHost() async throws {
    var browsed = 0
    var commands: [MediaSurfaceAction] = []
    let controller = TopSurfaceController(
      actions: .init(
        onBrowse: { _ in browsed += 1 },
        onMediaAction: { commands.append($0) }
      ),
      captureApplicationRestoration: { nil }
    )
    defer { controller.remove() }
    let layout = floatingLayout(CGRect(x: 100, y: 500, width: 360, height: 216))
    let focus = try makeContent(title: "写 Keep3", isExpanded: true)
    let media = MediaSurfacePayload(
      sessionID: "track", contentRevision: 1, isExpanded: true, areControlsEnabled: true
    )
    let calendar = CalendarSurfacePayload(state: .loading, level: .expanded, revision: 1)
    controller.show(layout: layout, content: focus)
    let panel = try XCTUnwrap(controller.panel)
    let host = try XCTUnwrap(panel.contentView?.subviews.first)
    controller.beginKeyboardNavigation()
    try await waitForKeyboardFocus(panel)

    for content in [focus, .media(media), .calendar(calendar), focus] {
      controller.show(layout: layout, content: content)
      panel.contentView?.layoutSubtreeIfNeeded()
      XCTAssertTrue(panel.contentView?.subviews.first === host)
      XCTAssertEqual(panel.renderedKeyboardNavigationGuidance, content.keyboardNavigationGuidance)
      panel.sendEvent(keyDownEvent(keyCode: 124, windowNumber: panel.windowNumber))
    }
    XCTAssertEqual(browsed, 2)
    XCTAssertEqual(commands, [.next])
  }

  func testSharedPanelLayoutPreservesNotchAndTrackPeek() throws {
    let display = DisplayDescriptor(
      frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
      safeAreaInsets: DisplayInsets(top: 32, left: 0, bottom: 0, right: 0),
      auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 672, height: 32),
      auxiliaryTopRightArea: CGRect(x: 840, y: 950, width: 672, height: 32)
    )
    let metrics = SurfaceMetrics.focus(compactWidth: 330, contentClass: .supportingContent)
    let focus = try makeContent(title: "写 Keep3")
    let calendar = TopSurfacePanelContent.calendar(
      CalendarSurfacePayload(state: .loading, level: .hardware, revision: 1)
    )
    let media = TopSurfacePanelContent.media(
      MediaSurfacePayload(
        sessionID: "track", contentRevision: 1, isExpanded: false, level: .hardware,
        areControlsEnabled: true,
        trackPeek: MediaTrackPeek(direction: .next, title: "Track", artist: nil)
      )
    )
    let compact = focus.layout(on: display, focusMetrics: metrics, keyboardNavigationActive: false)
    let promoted = calendar.layout(
      on: display, focusMetrics: metrics, keyboardNavigationActive: true)
    let peek = media.layout(on: display, focusMetrics: metrics, keyboardNavigationActive: false)
    XCTAssertEqual(promoted, compact)
    XCTAssertEqual(peek.panelFrame, compact.panelFrame)
    XCTAssertEqual(peek.obstructionSize, CGSize(width: 168, height: 32))
    XCTAssertEqual(peek.surfaceFrameInScreen.maxY, display.frame.maxY)
    XCTAssertEqual(
      peek.surfaceFrameInScreen.height, 32 + SurfaceMetrics.mediaQuickPeekAdditionalHeight)
  }

  func testActionHandoffEndsKeyboardNavigationWithoutRestoringApplication()
    throws
  {
    var restoreCount = 0
    var actionCount = 0
    let controller = TopSurfaceController(
      captureApplicationRestoration: {
        TopSurfaceApplicationRestoration {
          restoreCount += 1
        }
      }
    )
    let frame = CGRect(x: 100, y: 500, width: 360, height: 216)
    defer { controller.remove() }
    controller.show(
      layout: floatingLayout(frame),
      content: try makeContent(title: "写 Keep3", isExpanded: true)
    )
    controller.beginKeyboardNavigation()
    let panel = try XCTUnwrap(controller.panel)

    controller.performActionWithoutRestoringPreviousApplication {
      actionCount += 1
      XCTAssertFalse(controller.isKeyboardNavigationActive)
      XCTAssertFalse(panel.canBecomeKey)
    }

    XCTAssertEqual(actionCount, 1)
    XCTAssertEqual(restoreCount, 0)
  }

  func testEscapeRestoresTheCapturedApplicationOnce() async throws {
    var captureCount = 0
    var restoreCount = 0
    weak var activeController: TopSurfaceController?
    let controller = TopSurfaceController(
      actions: .init(onDismiss: { activeController?.endKeyboardNavigation() }),
      captureApplicationRestoration: {
        captureCount += 1
        return TopSurfaceApplicationRestoration {
          restoreCount += 1
        }
      }
    )
    let frame = CGRect(x: 100, y: 500, width: 360, height: 216)
    defer { controller.remove() }
    activeController = controller
    controller.show(
      layout: floatingLayout(frame),
      content: try makeContent(title: "写 Keep3", isExpanded: true)
    )
    controller.beginKeyboardNavigation()
    let panel = try XCTUnwrap(controller.panel)

    try await waitForKeyboardFocus(panel)
    panel.sendEvent(keyDownEvent(keyCode: 53, windowNumber: panel.windowNumber))

    XCTAssertFalse(controller.isKeyboardNavigationActive)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertEqual(captureCount, 1)
    XCTAssertEqual(restoreCount, 1)
    controller.endKeyboardNavigation()
    XCTAssertEqual(restoreCount, 1)
  }

  func testLosingKeyWindowEndsNavigationWithoutRestoringTheOldApplication() throws {
    var restoreCount = 0
    let controller = TopSurfaceController(
      captureApplicationRestoration: {
        TopSurfaceApplicationRestoration { restoreCount += 1 }
      }
    )
    defer { controller.remove() }
    controller.show(
      layout: floatingLayout(CGRect(x: 100, y: 500, width: 360, height: 216)),
      content: try makeContent(title: "写 Keep3", isExpanded: true)
    )
    controller.beginKeyboardNavigation()
    let panel = try XCTUnwrap(controller.panel)
    XCTAssertTrue(controller.isKeyboardNavigationActive)

    panel.resignKey()
    XCTAssertFalse(controller.isKeyboardNavigationActive)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertNil(panel.renderedKeyboardNavigationGuidance)
    controller.remove()
    XCTAssertEqual(restoreCount, 0)
  }

  func testSessionTeardownSafelySkipsUnavailableCapturedApplication() throws {
    var isApplicationAvailable = true
    var restoreCount = 0
    let controller = TopSurfaceController(
      captureApplicationRestoration: {
        TopSurfaceApplicationRestoration {
          guard isApplicationAvailable else {
            return
          }
          restoreCount += 1
        }
      }
    )
    controller.show(
      layout: floatingLayout(CGRect(x: 100, y: 500, width: 360, height: 216)),
      content: try makeContent(title: "写 Keep3", isExpanded: true)
    )
    controller.beginKeyboardNavigation()
    isApplicationAvailable = false

    controller.remove()

    XCTAssertEqual(restoreCount, 0)
    XCTAssertNil(controller.panel)
  }

  func testContentOmitsBlankDetailsAndSubitems() throws {
    let item = try FocusItem(
      title: "设计 Keep3",
      details: " \n ",
      subitems: ["", "只展示上下文", "  "]
    )
    let content = TopSurfaceContent(
      item: item,
      position: 2,
      itemCount: 3,
      isCurrentFocus: false,
      isExpanded: true
    )

    XCTAssertNil(content.displayDetails)
    XCTAssertEqual(content.displaySubitems, ["只展示上下文"])
    XCTAssertEqual(content.expandedContentClass, .supportingContent)
  }

  func testExpandedContentClassUsesNormalizedVisibleContent() throws {
    let titleOnly = TopSurfaceContent(
      item: try FocusItem(title: "只保留标题", details: "  ", subitems: ["\n"]),
      position: 1,
      itemCount: 1,
      isCurrentFocus: true,
      isExpanded: true
    )
    let supporting = TopSurfaceContent(
      item: try FocusItem(title: "包含说明", details: "上下文"),
      position: 1,
      itemCount: 1,
      isCurrentFocus: true,
      isExpanded: true
    )

    XCTAssertEqual(titleOnly.expandedContentClass, .titleOnly)
    XCTAssertEqual(supporting.expandedContentClass, .supportingContent)
  }

  func testExpandedNotchLayoutKeepsSupportingContentAndFooterInBounds() {
    let layout = ExpandedSurfaceContentLayout(
      surfaceSize: CGSize(width: 377, height: 216),
      topInset: 32
    )

    XCTAssertEqual(
      layout.supportingContentFrame,
      CGRect(x: 20, y: 88, width: 337, height: 75)
    )
    XCTAssertEqual(
      layout.footerFrame,
      CGRect(x: 20, y: 178, width: 337, height: 28)
    )
    XCTAssertEqual(
      layout.surfaceSize.height - layout.footerFrame.maxY,
      10,
      accuracy: 0.001
    )
  }

  func testTitleOnlyExpandedNotchLayoutKeepsFixedRegionsInBounds() {
    let layout = ExpandedSurfaceContentLayout(
      surfaceSize: CGSize(width: 377, height: 148),
      topInset: 32
    )

    XCTAssertEqual(layout.supportingContentFrame.height, 7, accuracy: 0.001)
    XCTAssertEqual(layout.footerFrame, CGRect(x: 20, y: 110, width: 337, height: 28))
    XCTAssertGreaterThanOrEqual(
      layout.footerFrame.minY,
      layout.separatorFrame.maxY
    )
    XCTAssertEqual(
      layout.surfaceSize.height - layout.footerFrame.maxY,
      10,
      accuracy: 0.001
    )
  }

  func testTransitionIdentityChangesOnlyWhenTheVisibleItemChanges() throws {
    let firstID = UUID()
    let secondID = UUID()
    let first = TopSurfaceContent(
      item: try FocusItem(id: firstID, title: "第一件事"),
      position: 1,
      itemCount: 2,
      isCurrentFocus: true,
      presentation: .init(
        visibleItemID: firstID,
        isExpanded: false,
        revision: 1,
        expansionReason: .none
      )
    )
    let editedFirst = TopSurfaceContent(
      item: try FocusItem(id: firstID, title: "修改后的第一件事"),
      position: 1,
      itemCount: 2,
      isCurrentFocus: true,
      presentation: .init(
        visibleItemID: firstID,
        isExpanded: false,
        revision: 2,
        expansionReason: .none
      )
    )
    let second = TopSurfaceContent(
      item: try FocusItem(id: secondID, title: "第二件事"),
      position: 2,
      itemCount: 2,
      isCurrentFocus: false,
      presentation: .init(
        visibleItemID: secondID,
        isExpanded: false,
        revision: 1,
        expansionReason: .none
      )
    )

    XCTAssertEqual(first.transitionIdentity.itemID, editedFirst.transitionIdentity.itemID)
    XCTAssertNotEqual(first.transitionIdentity.revision, editedFirst.transitionIdentity.revision)
    XCTAssertNotEqual(first.transitionIdentity, second.transitionIdentity)
  }

  private func floatingLayout(_ frame: CGRect) -> SurfaceLayout {
    SurfaceLayout(
      panelFrame: frame,
      surfaceFrameInPanel: CGRect(origin: .zero, size: frame.size),
      obstructionSize: nil
    )
  }

  private func makeContent(
    title: String,
    isExpanded: Bool = false
  ) throws -> TopSurfacePanelContent {
    .focus(
      TopSurfaceContent(
        item: try FocusItem(title: title),
        position: 1,
        itemCount: 1,
        isCurrentFocus: true,
        isExpanded: isExpanded
      )
    )
  }

  private func waitForKeyboardFocus(_ panel: TopSurfacePanel) async throws {
    // AppKit may finish activating the test host on the next run loop.
    let deadline = ContinuousClock.now + .seconds(1)
    while !panel.isKeyWindow && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try XCTSkipUnless(
      NSApp.isActive || panel.isKeyWindow,
      "WindowServer did not activate the test host"
    )
    XCTAssertTrue(panel.isKeyWindow)
    XCTAssertTrue(panel.firstResponder === panel.contentView)
  }

  private func keyDownEvent(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = [],
    windowNumber: Int = 0
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifiers,
      timestamp: 0,
      windowNumber: windowNumber,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: keyCode
    )!
  }
}
