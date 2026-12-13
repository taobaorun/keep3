import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class IslandBehaviorTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_830_000_000)
  private var internalDisplay: IslandDisplay {
    IslandDisplay(
      id: "inner", name: "Mac", builtIn: true,
      descriptor: .init(
        frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1079),
        safeAreaInsets: DisplayInsets(top: 32, left: 0, bottom: 0, right: 0),
        auxiliaryTopLeftArea: CGRect(x: 0, y: 1085, width: 771, height: 32),
        auxiliaryTopRightArea: CGRect(x: 956, y: 1085, width: 772, height: 32)))
  }
  private var external: IslandDisplay {
    IslandDisplay(
      id: "outside", name: "Monitor", builtIn: false,
      descriptor: .init(
        frame: CGRect(x: -1400, y: -200, width: 1400, height: 900),
        visibleFrame: CGRect(x: -1400, y: -200, width: 1400, height: 875),
        safeAreaInsets: .zero, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil))
  }

  func testTopEdgeRequiresMatchingDownAndUpMiddleClickRequiresStableExpansion() throws {
    let geometry = DisplayGeometry(descriptor: internalDisplay.descriptor)
    let layout = geometry.layout(level: .compact)
    var edgeCount = 0
    var cycles = 0
    let actions = TopSurfaceActions(onCycle: { cycles += 1 }, onTopEdge: { edgeCount += 1 })
    let content = TopSurfacePanelContent.calendar(
      .init(state: .loading, level: .compact, revision: 1))
    let panel = TopSurfacePanel(layout: layout, content: content, actions: actions)
    defer { panel.retire() }
    let inside = CGPoint(x: layout.topEdgeInScreen.midX, y: layout.topEdgeInScreen.midY)
    let outside = CGPoint(x: layout.topEdgeInScreen.midX, y: layout.topEdgeInScreen.minY - 10)
    func make(_ type: NSEvent.EventType) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: .zero, modifierFlags: [], timestamp: 1,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
    }
    let down = try make(.leftMouseDown)
    let up = try make(.leftMouseUp)
    XCTAssertFalse(panel.handlePointerEvent(up, inScreen: inside))
    XCTAssertTrue(panel.handlePointerEvent(down, inScreen: inside))
    XCTAssertTrue(panel.handlePointerEvent(up, inScreen: outside))
    XCTAssertEqual(edgeCount, 0)
    XCTAssertTrue(panel.handlePointerEvent(down, inScreen: inside))
    XCTAssertTrue(panel.handlePointerEvent(up, inScreen: inside))
    XCTAssertEqual(edgeCount, 1)
    let raw = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .otherMouseDown,
        mouseCursorPosition: inside, mouseButton: .center))
    let middle = try XCTUnwrap(NSEvent(cgEvent: raw))
    XCTAssertFalse(panel.handlePointerEvent(middle, inScreen: inside))
    let expanded = geometry.layout(level: .expanded)
    panel.update(
      layout: expanded, content: .calendar(.init(state: .loading, level: .expanded, revision: 2)))
    XCTAssertTrue(panel.handlePointerEvent(middle, inScreen: inside))
    XCTAssertEqual(cycles, 1)
    var options = IslandRenderOptions()
    options.preferences.swipeToCycle = false
    panel.configure(options)
    XCTAssertFalse(panel.handlePointerEvent(middle, inScreen: inside))
  }

  func testPerSourceVisibilityAndFocusRulesRemainIndependent() {
    var options = IslandOptions()
    options.swipeToSkip = false
    XCTAssertFalse(
      options.permits(.previousTrack, level: .expanded, canCycle: true, capabilities: [.previous]))
    XCTAssertFalse(
      options.permits(.previousItem, level: .expanded, canCycle: true, capabilities: []))
    XCTAssertTrue(
      options.permits(.nextComponent, level: .expanded, canCycle: true, capabilities: []))
    XCTAssertFalse(
      options.permits(.nextComponent, level: .expanded, canCycle: false, capabilities: []))
    options.notifyVolume = true
    XCTAssertTrue(
      IslandNotice.volume(level: 25, muted: false).isAllowed(using: options, focused: true))
    options.allowAdjustmentsDuringFocus = false
    XCTAssertFalse(
      IslandNotice.volume(level: 25, muted: false).isAllowed(using: options, focused: true))
  }

  func testAuxiliaryDisplayDoesNotMirrorPrivateFocusPreview() throws {
    let card = try FocusItem(title: "Visible here only")
    let controller = TopSurfaceController()
    defer { controller.remove() }
    var render = IslandRenderOptions()
    render.preferences.displayMode = .all
    for level in [SurfaceLevel.compact, .expanded] {
      let focus = TopSurfaceContent(
        item: card, position: 1, itemCount: 1, isCurrentFocus: true,
        presentation: FocusSurfacePayload(
          visibleItemID: card.id, isExpanded: level == .expanded,
          level: level, revision: 1, expansionReason: .hover, isHovered: true))
      for showsTitle in [false, true] {
        controller.showOnDisplays(
          .focus(focus), render: render, visibility: .clear,
          screens: [internalDisplay, external], showsFocusTitle: showsTitle,
          focusMetrics: { _ in .standard })
        XCTAssertEqual(controller.content(on: "inner")?.level, level)
        XCTAssertEqual(controller.content(on: "outside")?.level, showsTitle ? .compact : .hardware)
        XCTAssertEqual(controller.content(on: "outside")?.showsHoverEffect, false)
      }
    }
  }

  func testLostDisplayNeverTransfersTemporaryFocusToReplacement() throws {
    let card = try FocusItem(title: "Visible here only")
    var render = IslandRenderOptions()
    render.preferences.displayMode = .all
    render.preferences.hideInFullscreen = true
    let fullscreen = IslandVisibility(
      fullscreenFrames: [internalDisplay.descriptor.frame], inMissionControl: false, inGame: false)
    let both = [internalDisplay, external]
    for expanded in [false, true] {
      for visibility in [IslandVisibility.clear, fullscreen] {
        let nav = SurfaceNavigationCoordinator(showsFocusTitle: false)
        nav.setAvailability(true, for: .priorities)
        nav.setHovering(true)
        if expanded { nav.setLevel(.expanded, cause: .pointer) }
        let controller = TopSurfaceController(
          actions: .init(onInteractionScreenLost: nav.endDisplayInteraction))
        defer { controller.remove() }
        func present(_ displays: [IslandDisplay], _ visibility: IslandVisibility) {
          let level = nav.state.effectiveLevel
          let focus = TopSurfaceContent(
            item: card, position: 1, itemCount: 1, isCurrentFocus: true,
            presentation: FocusSurfacePayload(
              visibleItemID: card.id, isExpanded: level == .expanded,
              level: level, revision: 1, expansionReason: .hover, isHovered: nav.state.isHovering))
          controller.showOnDisplays(
            .focus(focus), render: render, visibility: visibility, screens: displays,
            showsFocusTitle: false, focusMetrics: { _ in .standard })
        }
        present(both, .clear)
        XCTAssertEqual(controller.content(on: "inner")?.level, expanded ? .expanded : .compact)
        XCTAssertEqual(controller.content(on: "outside")?.level, .hardware)
        let targets = visibility == .clear ? [external] : both
        for _ in 0..<2 {
          present(targets, visibility)
          XCTAssertNil(controller.content(on: "inner"))
          XCTAssertEqual(controller.content(on: "outside")?.level, .hardware)
          XCTAssertEqual(controller.content(on: "outside")?.showsHoverEffect, false)
        }
        XCTAssertFalse(nav.state.isHovering)
        XCTAssertEqual(nav.state.effectiveLevel, .hardware)
        nav.setHovering(true)
        present(targets, visibility)
        XCTAssertEqual(controller.content(on: "outside")?.level, .compact)
      }
    }
  }

  func testLostDisplayNeverTransfersExpandedCalendarOrPairToAnotherScreen() throws {
    var render = IslandRenderOptions()
    render.preferences.displayMode = .all
    render.preferences.hideInFullscreen = true
    let fullscreen = IslandVisibility(
      fullscreenFrames: [internalDisplay.descriptor.frame], inMissionControl: false, inGame: false)
    let both = [internalDisplay, external]
    let event = CalendarEvent(
      id: "private", title: "Expanded only", startDate: now, endDate: now.addingTimeInterval(900),
      isAllDay: false)
    let calendar = CalendarSurfacePayload(
      state: .content(events: [event], isRefreshing: false, refreshFailure: nil),
      level: .expanded, revision: 1,
      agenda: .init(
        month: CalendarMonth(selecting: now), dayEvents: [event],
        priorities: [.init(id: UUID(), title: "Private priority")], details: event.occurrence))
    let player = MediaSurfacePayload(
      sessionID: "audio", contentRevision: 1, isExpanded: true, areControlsEnabled: true)
    let compact = CalendarSessionState.content(events: [], isRefreshing: false, refreshFailure: nil)
    for paired in [false, true] {
      for visibility in [IslandVisibility.clear, fullscreen] {
        let nav = SurfaceNavigationCoordinator()
        nav.setAvailability(true, for: .calendar)
        if paired { nav.beginMediaSession("audio") }
        nav.setLevel(.expanded, cause: .keyboard)
        let controller = TopSurfaceController(
          actions: .init(onInteractionScreenLost: nav.endDisplayInteraction))
        defer { controller.remove() }
        let expanded = paired ? TopSurfacePanelContent.pair(player, calendar) : .calendar(calendar)
        let rest = expanded.atRest(calendar: compact, showsFocusTitle: true)
        func present(_ displays: [IslandDisplay], _ visibility: IslandVisibility) {
          controller.showOnDisplays(
            nav.state.level == .expanded ? expanded : rest,
            render: render, visibility: visibility, screens: displays, inactiveCalendar: compact,
            focusMetrics: { _ in .standard })
        }
        present(both, .clear)
        XCTAssertEqual(controller.content(on: "inner")?.level, .expanded)
        for _ in 0..<2 {
          present(visibility == .clear ? [external] : both, visibility)
          XCTAssertNil(controller.content(on: "inner"))
          let replacement = try XCTUnwrap(controller.content(on: "outside"))
          XCTAssertEqual(replacement.level, .compact)
          if case .calendar(let payload) = replacement {
            XCTAssertFalse(paired)
            XCTAssertEqual(payload.state, compact)
            XCTAssertEqual(payload.agenda, .init())
          } else {
            XCTAssertTrue(paired)
            XCTAssertEqual(replacement.identity, "media")
          }
        }
        XCTAssertEqual(nav.state.level, .compact)
        XCTAssertFalse(nav.userExpanded)
      }
    }
  }

  func testPhysicalPanelHasRoomForHoverAndDoesNotJumpWhenCycling() throws {
    let item = try FocusItem(title: "This week")
    let controller = TopSurfaceController()
    defer { controller.remove() }
    let song = MediaSurfacePayload(
      sessionID: "A", contentRevision: 1, isExpanded: true, areControlsEnabled: true)
    let calendar = CalendarSurfacePayload(state: .loading, level: .expanded, revision: 1)
    for display in [internalDisplay, external] {
      var initial: CGRect?
      for width: CGFloat in [399, 420] {
        let compact = TopSurfacePanelContent.focus(
          TopSurfaceContent(
            item: item, position: 1, itemCount: 1, isCurrentFocus: true,
            presentation: FocusSurfacePayload(
              visibleItemID: item.id, isExpanded: false, level: .compact,
              revision: 1, expansionReason: .hover, isHovered: true)))
        for content in [compact, .media(song), .pair(song, calendar), .calendar(calendar), compact]
        {
          controller.showOnDisplays(
            content, render: .init(), visibility: .clear, screens: [display],
            focusMetrics: { _ in
              .focus(
                compactWidth: width, contentClass: .supportingContent, attached: display.builtIn)
            })
          let window = try XCTUnwrap(controller.panel)
          let surface = try XCTUnwrap(controller.visibleInteractionFrameInScreen)
          if initial == nil { initial = window.frame }
          XCTAssertEqual(window.frame, initial)
          XCTAssertEqual(surface.midX, display.builtIn ? 863.5 : -700, accuracy: 0.01)
          if content.showsHoverEffect {
            let lift = IslandMotion(
              hovering: true, pressed: false, expanded: false, travel: .zero, reduced: false)
            let side = surface.width * (lift.horizontal - 1) / 2
            XCTAssertGreaterThan(surface.minX - window.frame.minX, side)
            XCTAssertGreaterThan(window.frame.maxX - surface.maxX, side)
          }
          XCTAssertTrue(window.frame.contains(surface))
        }
      }
      controller.remove()
    }
  }

  func testExpandedMediaFitsReportedControlsAndKeepsTopAnchor() throws {
    func frame(_ capabilities: [String], progress: Bool = false) throws -> CGRect {
      let session = try XCTUnwrap(
        MediaSession.normalize(
          .init(
            sessionID: "video", sourceBundleIdentifier: "com.apple.QuickTimePlayerX", title: nil,
            artist: nil, applicationName: "QuickTime Player",
            duration: progress ? 600 : nil, progress: progress ? 35 : nil,
            capabilities: capabilities)))
      let target = TopSurfacePanelContent.media(
        .init(
          sessionID: "video", contentRevision: 1, isExpanded: true, areControlsEnabled: true,
          session: session, playbackState: .paused))
      return target.layout(
        on: internalDisplay.descriptor, focusMetrics: .standard, keyboardNavigationActive: false
      ).surfaceFrameInScreen
    }
    let video = try frame(["playPause"])
    let live = try frame(["previous", "playPause", "next"])
    let track = try frame(["previous", "playPause", "next", "seek"], progress: true)
    XCTAssertEqual(video.midX, 863.5, accuracy: 0.01)
    XCTAssertEqual(video.maxY, 1117)
    XCTAssertEqual(track.maxY, video.maxY)
    XCTAssertLessThanOrEqual(video.height, 116)
    XCTAssertGreaterThanOrEqual(video.height, 32 + 44 + 16)
    XCTAssertGreaterThan(live.height, video.height)
    XCTAssertGreaterThan(track.height, live.height)
  }

  func testOnlyRequestAudioWhileAnyScreenRendersAWaveform() throws {
    let controller = TopSurfaceController()
    defer { controller.remove() }
    var render = IslandRenderOptions()
    render.preferences.displayMode = .all
    render.preferences.useLiveAudio = true
    let session = try XCTUnwrap(
      MediaSession.normalize(
        .init(
          sessionID: "clip", sourceBundleIdentifier: "test.video", title: "Clip",
          artist: nil, duration: nil, progress: nil, capabilities: ["playPause"])))
    func show(_ screens: [IslandDisplay], expanded: Bool) -> String? {
      let content = TopSurfacePanelContent.media(
        .init(
          sessionID: "clip", contentRevision: 1, isExpanded: expanded, areControlsEnabled: true,
          session: session, playbackState: .playing))
      controller.showOnDisplays(
        content, render: render, visibility: .clear, screens: screens,
        focusMetrics: { _ in .standard })
      return controller.waveformSource(render: render, reducedMotion: false)
    }
    XCTAssertEqual(show([internalDisplay], expanded: false), "test.video")
    XCTAssertNil(show([internalDisplay], expanded: true))
    XCTAssertEqual(show([internalDisplay, external], expanded: true), "test.video")
    XCTAssertNil(controller.waveformSource(render: render, reducedMotion: true))
    XCTAssertNil(show([internalDisplay], expanded: true))
    XCTAssertEqual(show([internalDisplay], expanded: false), "test.video")
    XCTAssertNil(show([], expanded: false))
  }

  func testMiddleClickDuringExpansionIsDeliveredOnce() throws {
    let geometry = DisplayGeometry(descriptor: internalDisplay.descriptor)
    var cycles = 0
    let compact = TopSurfacePanelContent.calendar(
      .init(state: .loading, level: .compact, revision: 0))
    let window = TopSurfacePanel(
      layout: geometry.layout(level: .compact), content: compact,
      actions: .init(onCycle: { cycles += 1 }))
    defer { window.retire() }
    let target = geometry.layout(level: .expanded)
    window.update(
      layout: target,
      content: .calendar(
        .init(
          state: .loading, level: .expanded, revision: 0,
          navigationContext: .init(
            availableComponents: [.calendar, .priorities], transitionCause: .pointer))))
    let point = CGPoint(
      x: target.surfaceFrameInScreen.midX, y: target.surfaceFrameInScreen.maxY - 6)
    let raw = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .otherMouseDown,
        mouseCursorPosition: point, mouseButton: .center))
    XCTAssertTrue(window.handlePointerEvent(try XCTUnwrap(NSEvent(cgEvent: raw)), inScreen: point))
    XCTAssertEqual(cycles, 1)
  }

  func testSwitchToShorterActivityDoesNotSynthesizeAMouseExit() {
    let tall = CGRect(x: 0, y: 0, width: 390, height: 220)
    let short = CGRect(x: 20, y: 110, width: 350, height: 110)
    let pointer = CGPoint(x: 158, y: 50)
    var region = TopSurfaceHoverRegion(activeFrame: tall)
    XCTAssertEqual(region.reconcile(pointerLocation: pointer), true)
    XCTAssertNil(region.updateActiveFrame(short, pointerLocation: pointer, preservingHover: true))
    XCTAssertEqual(region.trackingFrame, tall)
    XCTAssertFalse(region.activeFrame.contains(pointer))
    XCTAssertNil(region.reconcile(pointerLocation: CGPoint(x: 158, y: 157)))
    XCTAssertEqual(region.trackingFrame, short)
    XCTAssertEqual(region.reconcile(pointerLocation: pointer), false)
    XCTAssertEqual(region.updateActiveFrame(tall, pointerLocation: pointer), true)
    XCTAssertNil(region.updateActiveFrame(short, pointerLocation: pointer, preservingHover: true))
    XCTAssertEqual(region.reconcile(pointerLocation: CGPoint(x: 50, y: -1)), false)
    XCTAssertEqual(region.trackingFrame, short)
  }

  func testPanelOwnsPreciseScrollThroughEndEvenAcrossControls() throws {
    let geometry = DisplayGeometry(descriptor: internalDisplay.descriptor)
    let layout = geometry.layout(level: .expanded)
    var events: [SurfaceScrollEvent] = []
    let panel = TopSurfacePanel(
      layout: layout,
      content: .calendar(.init(state: .loading, level: .expanded, revision: 1)),
      actions: .init(onScroll: { events.append($0) }))
    defer { panel.retire() }
    let point = CGPoint(x: layout.surfaceFrameInScreen.midX, y: layout.surfaceFrameInScreen.midY)
    func wheel(_ phase: Int64) throws -> NSEvent {
      let event = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 30, wheel2: 0,
          wheel3: 0))
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      return try XCTUnwrap(NSEvent(cgEvent: event))
    }
    XCTAssertFalse(panel.routeScroll(try wheel(1), point: .zero))
    XCTAssertTrue(panel.routeScroll(try wheel(1), point: point))
    XCTAssertTrue(panel.routeScroll(try wheel(2), point: point))
    XCTAssertTrue(panel.routeScroll(try wheel(4), point: point))
    XCTAssertFalse(panel.routeScroll(try wheel(4), point: point))
    XCTAssertEqual(events.map(\.physicalPhase), [.began, .changed, .ended])
  }

  func testOutlineInterpolationKeepsCameraCoveredAndCornersInsideWindow() throws {
    let camera = internalDisplay.descriptor
    let sources: [TopSurfacePanelContent] = [
      .calendar(.init(state: .loading, level: .compact, revision: 1)),
      .media(.init(sessionID: "A", contentRevision: 1, isExpanded: true, areControlsEnabled: true)),
      .pair(
        .init(sessionID: "A", contentRevision: 1, isExpanded: true, areControlsEnabled: true),
        .init(state: .loading, level: .expanded, revision: 1)),
      .calendar(.init(state: .loading, level: .expanded, revision: 1)),
      .notice(.volume(level: 60, muted: false)),
    ]
    let layouts = sources.map {
      $0.layout(on: camera, focusMetrics: .standard, keyboardNavigationActive: false)
        .reservingMotionSpace(on: camera)
    }
    let canvas = try XCTUnwrap(layouts.first).panelFrame
    let outlines = zip(layouts, sources).map { IslandOutline(layout: $0, content: $1) }
    let bounds = CGRect(origin: .zero, size: canvas.size)
    let center = CGPoint(x: 863.5 - canvas.minX, y: 15)
    for start in outlines {
      for end in outlines {
        for frame in 0...16 {
          var outline = start
          var diff = end.animatableData - start.animatableData
          diff.scale(by: Double(frame) / 16)
          outline.animatableData += diff
          let path = outline.path(in: bounds)
          XCTAssertTrue(bounds.contains(path.boundingRect))
          XCTAssertEqual(path.boundingRect.minY, 0, accuracy: 0.001)
          XCTAssertTrue(path.contains(center))
          XCTAssertFalse(path.contains(CGPoint(x: outline.box.minX + 1, y: outline.box.maxY - 1)))
        }
      }
    }
  }

  func testHotPlugReconcilesStaticContentAndOnlyOneDisplayExpands() {
    let nav = SurfaceNavigationCoordinator()
    nav.setAvailability(true, for: .calendar)
    nav.setLevel(.expanded, cause: .pointer)
    let controller = TopSurfaceController(
      actions: .init(onInteractionScreenLost: nav.endDisplayInteraction))
    defer { controller.remove() }
    var render = IslandRenderOptions()
    render.preferences.displayMode = .all
    func show(_ targets: [IslandDisplay]) {
      let content = TopSurfacePanelContent.calendar(
        .init(state: .loading, level: nav.state.level, revision: 1))
      controller.showOnDisplays(
        content, render: render, visibility: .clear, screens: targets,
        inactiveCalendar: .loading, focusMetrics: { _ in .standard })
    }
    show([internalDisplay])
    let original = controller.panel
    show([internalDisplay, external])
    XCTAssertTrue(controller.panel === original)
    XCTAssertEqual(controller.displayedIDs, ["inner", "outside"])
    XCTAssertEqual(controller.content(on: "inner")?.level, .expanded)
    XCTAssertEqual(controller.content(on: "outside")?.level, .compact)
    render.preferences.displayMode = .selected
    render.preferences.displayUUID = "outside"
    show([internalDisplay, external])
    XCTAssertEqual(controller.displayedIDs, ["outside"])
    XCTAssertEqual(controller.content(on: "outside")?.level, .compact)
    nav.setLevel(.expanded, cause: .pointer)
    show([internalDisplay, external])
    XCTAssertEqual(controller.content(on: "outside")?.level, .expanded)
    show([internalDisplay])
    XCTAssertEqual(controller.displayedIDs, ["inner"])
    XCTAssertEqual(controller.content(on: "inner")?.level, .compact)
    show([internalDisplay, external])
    XCTAssertEqual(controller.displayedIDs, ["outside"])
    show([])
    XCTAssertNil(controller.panel)
  }

  func testDisplaySelectionFallbackAndReturn() {
    var options = IslandOptions()
    let both = [external, internalDisplay]
    XCTAssertEqual(IslandDisplay.selected(both, options: options), [external])
    options.displayMode = .builtIn
    XCTAssertEqual(IslandDisplay.selected(both, options: options), [internalDisplay])
    options.displayMode = .all
    XCTAssertEqual(IslandDisplay.selected(both, options: options), both)
    options.displayMode = .selected
    options.displayUUID = "outside"
    XCTAssertEqual(IslandDisplay.selected([internalDisplay], options: options), [internalDisplay])
    XCTAssertEqual(IslandDisplay.selected(both, options: options), [external])
    XCTAssertTrue(IslandDisplay.selected([], options: options).isEmpty)
  }

  func testTopSeamScrollAndAdjustmentsPreserveRealCamera() {
    let descriptor = internalDisplay.descriptor
    let geometry = DisplayGeometry(descriptor: descriptor)
    let volume = geometry.islandNoticeLayout(.volume(level: 55, muted: false))
    XCTAssertEqual(volume.surfaceFrameInScreen.size, CGSize(width: 369, height: 32))
    XCTAssertEqual(volume.topEdgeInScreen.height, 1)
    XCTAssertEqual(volume.topEdgeInScreen.width, 185)
    XCTAssertEqual(volume.scrollFrameInScreen.maxY, descriptor.frame.maxY + 3.5)
    let charging = geometry.islandNoticeLayout(.charging(35))
    XCTAssertEqual(charging.surfaceFrameInScreen.width, 353)
    XCTAssertEqual(geometry.pairLayout().surfaceFrameInScreen.midX, 863.5)
    let ordinary = DisplayGeometry(descriptor: external.descriptor).layout(level: .compact)
    XCTAssertEqual(ordinary.topEdgeInScreen.height, 2.5)
    var options = IslandOptions()
    options.simulatedNotch = true
    options.extraWidth = 12
    options.extraHeight = 3
    let simulated = DisplayGeometry(descriptor: external.descriptor.adjusted(options))
    XCTAssertEqual(simulated.hardwareFrame.width, 152)
    XCTAssertEqual(simulated.hardwareFrame.height, 27)
    XCTAssertEqual(simulated.hardwareFrame.midX, -700)
    let real = DisplayGeometry(descriptor: descriptor.adjusted(options))
    XCTAssertTrue(real.hardwareFrame.contains(geometry.hardwareFrame))
    XCTAssertEqual(real.hardwareFrame.height, 35)
  }

  func testOnlyCoveredDisplayIsHiddenAndManualSettingWins() {
    let visibility = IslandVisibility(
      fullscreenFrames: [external.descriptor.frame],
      inMissionControl: false, inGame: false)
    var options = IslandOptions()
    XCTAssertTrue(visibility.allows(external.descriptor, options: options))
    options.hideInFullscreen = true
    XCTAssertFalse(visibility.allows(external.descriptor, options: options))
    XCTAssertTrue(visibility.allows(internalDisplay.descriptor, options: options))
    let switching = IslandVisibility(fullscreenFrames: [], inMissionControl: true, inGame: false)
    XCTAssertFalse(switching.allows(internalDisplay.descriptor, options: options))
    options.hideInMissionControl = false
    XCTAssertTrue(switching.allows(internalDisplay.descriptor, options: options))
  }

  func testMotionHasTopLiftPressRecoveryResistanceAndReducedFallback() {
    let lifted = IslandMotion(
      hovering: true, pressed: false, expanded: false, travel: .zero, reduced: false)
    let pressed = IslandMotion(
      hovering: true, pressed: true, expanded: false, travel: .zero, reduced: false)
    XCTAssertEqual(lifted.horizontal, 1.075)
    XCTAssertEqual(lifted.vertical, 1.15)
    XCTAssertEqual(pressed.horizontal, 1.032, accuracy: 0.001)
    XCTAssertEqual(pressed.vertical, 1.035, accuracy: 0.001)
    for (y, ratio) in [(-1.0, 0.85), (1.0, 1.04)] {
      let full = IslandMotion(
        hovering: false, pressed: false, expanded: true,
        travel: .init(y: y), reduced: false)
      XCTAssertEqual(full.vertical, ratio, accuracy: 0.001)
    }
    let reduced = IslandMotion(
      hovering: true, pressed: true, expanded: false,
      travel: .init(x: 1, y: 1, isArmed: true), reduced: true)
    XCTAssertEqual(reduced.horizontal, 1)
    XCTAssertEqual(reduced.vertical, 1)
    XCTAssertEqual(reduced.offset, 0)
  }

  func testPowerAndHeadsetAlertsRequireAnActualChange() {
    let low = IslandPowerReading(level: 10, external: false, lowPower: false)
    XCTAssertNil(low.change(from: nil, threshold: 10))
    XCTAssertNil(low.change(from: low, threshold: 10))
    let full = IslandPowerReading(level: 11, external: false, lowPower: false)
    XCTAssertEqual(low.change(from: full, threshold: 10), .batteryLow(10))
    let charged = IslandPowerReading(level: 11, external: true, lowPower: false)
    XCTAssertEqual(charged.change(from: low, threshold: 10), .charging(11))
    let saver = IslandPowerReading(level: 11, external: true, lowPower: true)
    XCTAssertEqual(saver.change(from: charged, threshold: 10), .lowPower(true))
    let earbuds = IslandHeadset(name: "Headset", charge: 19)
    XCTAssertEqual(earbuds.change(from: [], threshold: 20), .connected("Headset"))
    XCTAssertNil(earbuds.change(from: [earbuds], threshold: 20))
    XCTAssertEqual(
      earbuds.change(from: [.init(name: "Headset", charge: 21)], threshold: 20),
      .accessoryLow("Headset", 19))
  }

  func testNoAdjustmentOnUnknownKeyOrUnsupportedSource() {
    XCTAssertNil(IslandAdjustmentKey.decode(0x0004_0a00))
    XCTAssertNil(IslandAdjustmentKey.decode(0x0001_0500))
    XCTAssertEqual(IslandAdjustmentKey.decode(0x0002_0a00)?.key, .brighter)
    XCTAssertEqual(IslandAdjustmentKey.decode(0x0007_0b00)?.pressed, false)
    XCTAssertEqual(IslandAdjustmentKey.decode(0x0001_0a01)?.repeatKey, true)
    let first = IslandOutputReading(
      device: 1, name: nil, volume: 0.4, muted: false,
      adjustable: true, wireless: false)
    let muted = IslandOutputReading(
      device: 1, name: nil, volume: 0.4, muted: true,
      adjustable: true, wireless: false)
    XCTAssertEqual(muted.change(from: first), .volume(level: 40, muted: true))
    XCTAssertNil(first.change(from: nil))
    XCTAssertNil(first.change(from: first))
    XCTAssertFalse(
      IslandOptions().permits(.nextTrack, level: .compact, canCycle: true, capabilities: []))
  }

  func testLockScreenIsOptInAndIncludesOnlyAllowedFields() throws {
    let s = IslandSystemState(
      power: .init(level: 42, external: false, lowPower: false),
      headset: .init(name: "Personal", charge: 12), focused: true)
    var options = IslandOptions()
    func summary() -> IslandLockSummary? {
      .make(
        options: options, status: s, nowPlaying: .init(title: "Private"),
        nextStart: now.addingTimeInterval(300),
        weather: "City", now: now)
    }
    XCTAssertNil(summary())
    options.lockWidgets = true
    let standard = try XCTUnwrap(summary())
    XCTAssertNil(standard.playback)
    XCTAssertEqual(standard.items.map(\.text), ["42%"])
    options.lockBattery = false
    XCTAssertNil(summary())
    options.lockPlayer = true
    options.lockCalendar = true
    options.lockWeather = true
    let explicit = try XCTUnwrap(summary())
    XCTAssertEqual(explicit.playback?.title, "Private")
    XCTAssertEqual(explicit.items.map(\.symbol), ["calendar"])
  }

  func testCalendarNoticeWindowsAndOneShotDeparture() {
    let event = CalendarEvent(
      id: "aa", title: "Review", startDate: now.addingTimeInterval(1500),
      endDate: now.addingTimeInterval(1800), isAllDay: false, hasDestination: true)
    var options = IslandOptions()
    options.departureReminder = true
    var plan = CalendarAlertPlan()
    XCTAssertNil(plan.evaluate(events: [event], now: now, options: options).notice)
    let active = now.addingTimeInterval(610)
    XCTAssertEqual(
      plan.evaluate(events: [event], now: active, options: options).notice, .calendar(event))
    XCTAssertNil(plan.evaluate(events: [event], now: active, options: options).notice)
    XCTAssertEqual(
      plan.evaluate(
        events: [event], now: active, options: options,
        travelTime: [event.occurrence: 400]
      ).notice, .departure(event))
    XCTAssertNil(
      plan.evaluate(
        events: [event], now: active, options: options,
        travelTime: [event.occurrence: 400]
      ).notice)
    XCTAssertTrue(event.isActive(at: now.addingTimeInterval(1600), options: options))
    options.showOngoing = false
    XCTAssertFalse(event.isActive(at: now.addingTimeInterval(1600), options: options))
  }

  func testMeetingLinksDoNotOpenArbitraryURLs() {
    for link in [
      "https://meet.google.com/abc-defg-hij", "https://us02web.zoom.us/j/123",
      "https://teams.microsoft.com/l/meetup-join/abc", "https://facetime.apple.com/join#id",
      "https://example.webex.com/meet/design",
    ] {
      XCTAssertNotNil(MeetingLink(URL(string: link)), link)
    }
    for link in [
      "file:///tmp/meeting", "http://zoom.us/j/1", "https://notzoom.us/j/2",
      "https://zoom.us@example.org/j/x", "https://user@zoom.us/j/2",
      "https://zoom.us:8080/j/x", "https://zoom.us/other/", "tel:123",
    ] {
      XCTAssertNil(MeetingLink(URL(string: link)), link)
    }
  }

  func testOfflineForecastFormattingAndEncodedQuery() throws {
    let response = Data(
      #"{"current":{"temperature_2m":16.8,"weather_code":3},"daily":{"sunrise":["2026-12-12T06:24"],"sunset":["2026-12-12T17:04"],"precipitation_probability_max":[42]}}"#
        .utf8)
    let weather = try IslandForecast.decode(data: response, city: "城市")
    XCTAssertEqual(weather.text(.current), "城市  17°  阴")
    XCTAssertEqual(weather.text(.daylight), "城市  ↑ 06:24  ↓ 17:04")
    XCTAssertEqual(weather.text(.rain), "城市  今日降水概率 42%")
    XCTAssertNil(IslandForecast.query("   "))
    let query = try XCTUnwrap(IslandForecast.query("New York & City"))
    XCTAssertEqual(query.host, "geocoding-api.open-meteo.com")
    XCTAssertEqual(
      URLComponents(url: query, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
      "New York & City")
  }

  func testWaveformReadsOnlyBoundedMagnitudesFromSyntheticAudio() throws {
    let meter = IslandAudioMeter()
    XCTAssertNil(meter.levels)
    let hz = 44_100.0
    let samples: [Float] = (0..<1024).map { Float(sin(Double($0) * 2 * .pi * 720 / hz) * 0.16) }
    let coefficients = IslandAudioMeter.coefficients(rate: hz)
    samples.withUnsafeBufferPointer { meter.ingest($0, coefficients: coefficients) }
    let levels = try XCTUnwrap(meter.levels)
    XCTAssertGreaterThan(levels[3], levels[7])
    for i in 0..<8 { XCTAssertTrue((0...1).contains(levels[i])) }
    Array(repeating: Float.nan, count: 256).withUnsafeBufferPointer {
      meter.ingest($0, coefficients: coefficients)
    }
    XCTAssertEqual(meter.levels, levels)
  }

  func testSnapshotsEnforceBothBudgetsAndFlush() throws {
    let cache = IslandSnapshotStore()
    func bitmap(size: Int) throws -> CGImage {
      let ctx = try XCTUnwrap(
        CGContext(
          data: nil, width: size, height: size, bitsPerComponent: 8,
          bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      return try XCTUnwrap(ctx.makeImage())
    }
    func key(_ n: UInt64) -> IslandSnapshotStore.Key {
      .init(
        region: .calendar, revision: n, signature: 0, size: .init(width: 24, height: 24), scale: 2)
    }
    let tiny = try bitmap(size: 24)
    for i in 0...10 { cache.insert(tiny, for: key(UInt64(i))) }
    XCTAssertEqual(cache.count, 8)
    XCTAssertNil(cache.lookup(key(1)))
    XCTAssertNotNil(cache.lookup(key(10)))
    let bigger = try bitmap(size: 1600)
    cache.insert(bigger, for: key(12))
    cache.insert(bigger, for: key(13))
    XCTAssertLessThanOrEqual(cache.cost, 16 * 1024 * 1024)
    XCTAssertNil(cache.lookup(key(12)))
    cache.clear()
    XCTAssertEqual(cache.cost, 0)
    XCTAssertEqual(cache.count, 0)
  }
}
