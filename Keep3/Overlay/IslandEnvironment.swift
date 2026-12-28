import AppKit
import SwiftUI

struct IslandDisplay: Equatable {
  let id: String
  let name: String
  let builtIn: Bool
  let descriptor: DisplayDescriptor

  @MainActor
  static func current() -> [Self] {
    NSScreen.screens.compactMap { screen in
      guard
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
          as? NSNumber
      else { return nil }
      let display = CGDirectDisplayID(number.uint32Value)
      guard let raw = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else {
        return nil
      }
      return IslandDisplay(
        id: CFUUIDCreateString(nil, raw) as String, name: screen.localizedName,
        builtIn: CGDisplayIsBuiltin(display) != 0, descriptor: DisplayDescriptor(screen: screen))
    }
  }

  static func selected(_ displays: [Self], options: IslandOptions) -> [Self] {
    let primary = Array(displays.prefix(1))
    switch options.displayMode {
    case .all: return displays
    case .primary: return primary
    case .builtIn: return displays.first(where: \.builtIn).map { [$0] } ?? primary
    case .selected:
      return displays.first(where: { $0.id == options.displayUUID }).map { [$0] } ?? primary
    }
  }
}

extension DisplayDescriptor {
  func adjusted(_ options: IslandOptions) -> Self {
    let original: CGRect
    if case .notched(let hardware) = DisplayGeometry(descriptor: self).placement {
      if options.extraWidth == 0 && options.extraHeight == 0 { return self }
      original = hardware
    } else {
      guard options.simulatedNotch else { return self }
      let menuHeight = max(0, frame.maxY - visibleFrame.maxY)
      original = CGRect(
        x: frame.midX - 70, y: 0, width: 140,
        height: max(24, min(menuHeight - 1, 40)))
    }
    let halfWidth = min(
      (original.width + options.extraWidth) / 2,
      min(original.midX - frame.minX, frame.maxX - original.midX) - 1)
    let height = min(original.height + options.extraHeight, frame.height / 2)
    guard halfWidth > 0, height > 0 else { return self }
    let x = original.midX + halfWidth
    return Self(
      frame: frame, visibleFrame: visibleFrame,
      safeAreaInsets: .init(top: height, left: 0, bottom: 0, right: 0),
      auxiliaryTopLeftArea: CGRect(
        x: frame.minX, y: frame.maxY - height,
        width: original.midX - halfWidth - frame.minX, height: height),
      auxiliaryTopRightArea: CGRect(
        x: x, y: frame.maxY - height,
        width: frame.maxX - x, height: height))
  }
}

extension SurfaceLayout {
  /// AppKit clips the hosting view at the window edge, including SwiftUI's
  /// scale and spring overshoot. Keep a single, pixel-aligned window for all
  /// activities on a display. Only the visible island receives pointer events.
  func reservingMotionSpace(on display: DisplayDescriptor) -> Self {
    let screen = display.frame
    let widest = max(
      IslandLayoutLimits.pairWidth,
      SurfaceMetrics.focusCompactWidthRange.upperBound
        + SurfaceMetrics.focusExpandedHorizontalGrowth,
      (obstructionSize?.width ?? 0) + 192)
    let tallest = IslandLayoutLimits.calendarHeight(
      rows: 5, inset: obstructionSize?.height ?? 20, month: true)
    // Include the shoulders, an elevated/dragged surface and its spring tail.
    let width = min(screen.width, ceil((widest + 40) * 1.14 + 24))
    let height = min(screen.height, ceil(tallest * 1.12 + 24))
    let x = min(max(screen.minX, floor(panelFrame.midX - width / 2)), screen.maxX - width)
    let envelope = CGRect(x: x, y: panelFrame.maxY - height, width: width, height: height)
    return withEnvelope(envelope, active: surfaceFrameInScreen)
  }

  var topEdgeInScreen: CGRect { topEdge(at: surfaceFrameInScreen.maxY) }

  func topEdge(at screenTop: CGFloat) -> CGRect {
    let frame = surfaceFrameInScreen
    let height: CGFloat = obstructionSize == nil ? 2.5 : 1
    let width = min(frame.width, obstructionSize?.width ?? 74)
    return CGRect(
      x: frame.midX - width / 2, y: screenTop - height,
      width: width, height: height)
  }

  func containsEdge(_ point: CGPoint, screenTop: CGFloat?) -> Bool {
    let strip = topEdge(at: screenTop ?? surfaceFrameInScreen.maxY)
    return point.x >= strip.minX && point.x < strip.maxX
      && point.y >= strip.minY && point.y <= strip.maxY
  }

  var scrollFrameInScreen: CGRect {
    var bounds = surfaceFrameInScreen
    bounds.size.height += 3.5
    return bounds
  }

  func fittingHeight(_ height: CGFloat, on screen: CGRect) -> Self {
    let old = surfaceFrameInScreen
    let fitted = min(max(0, height), max(0, old.maxY - screen.minY))
    let next = CGRect(x: old.minX, y: old.maxY - fitted, width: old.width, height: fitted)
    return withEnvelope(panelFrame.union(next), active: next)
  }

  func addingBottomSpace(_ space: CGFloat, on screen: CGRect) -> Self {
    let room = min(max(0, space), max(0, surfaceFrameInScreen.minY - screen.minY))
    let surface = surfaceFrameInScreen
    let newSurface = CGRect(
      x: surface.minX, y: surface.minY - room,
      width: surface.width, height: surface.height + room)
    return withEnvelope(panelFrame.union(newSurface), active: newSurface)
  }

  func withEnvelope(_ frame: CGRect, active: CGRect? = nil) -> Self {
    let target = active ?? surfaceFrameInScreen
    return Self(
      panelFrame: frame, surfaceFrameInPanel: target.offsetBy(dx: -frame.minX, dy: -frame.minY),
      obstructionSize: obstructionSize)
  }
}

enum IslandLayoutLimits {
  static let pairWidth: CGFloat = 428

  static func calendarHeight(rows: Int, inset: CGFloat, month: Bool, weeks: Int = 6) -> CGFloat {
    let grid = month ? CGFloat(min(6, max(4, weeks))) * 25 + 24 : 0
    let list = min(226, 126 + CGFloat(max(0, rows - 1)) * 52)
    return list + inset + grid
  }
}

extension DisplayGeometry {
  func islandNoticeLayout(_ notice: IslandNotice) -> SurfaceLayout {
    let size: CGFloat
    switch notice {
    case .volume, .brightness: size = 184
    case .batteryLow, .charging, .lowPower: size = 168
    case .calendar, .departure: size = 118
    case .unlocked: size = 76
    case .connected, .accessoryLow, .focus: size = 150
    }
    let metrics = SurfaceMetrics(
      compactSize: notice == .unlocked
        ? CGSize(width: 64, height: 28)
        : CGSize(
          width: notice.isAdjustment ? 246 : 288, height: notice.deviceName == nil ? 36 : 52),
      expandedSize: SurfaceMetrics.media.expandedSize,
      floatingTopSpacing: SurfaceMetrics.media.floatingTopSpacing,
      notchedCompactSizing: .fixedWingWidth(size / 2))
    let geometry = DisplayGeometry(descriptor: descriptor, metrics: metrics)
    let base = geometry.layout(level: .compact)
    let standard = geometry.sharedEnvelopeLayout(containing: base, companionMetrics: self.metrics)
    let needsSecondLine =
      notice.isCalendar
      || {
        if case .connected = notice { return true }
        if case .accessoryLow = notice { return true }
        return false
      }()
    return needsSecondLine && base.obstructionSize != nil
      ? standard.addingBottomSpace(32, on: descriptor.frame) : standard
  }

  func pairLayout() -> SurfaceLayout {
    let paired = SurfaceMetrics(
      compactSize: metrics.compactSize,
      expandedSize: CGSize(width: IslandLayoutLimits.pairWidth, height: 196),
      floatingTopSpacing: metrics.floatingTopSpacing, notchedCompactSizing: .fixedWingWidth(44),
      notchedExpandedBodyMinimumHeight: 160)
    let geometry = DisplayGeometry(descriptor: descriptor, metrics: paired)
    return geometry.sharedEnvelopeLayout(
      containing: geometry.layout(level: .expanded),
      companionMetrics: metrics)
  }
}

/// Only inspect the layer, owner PID and bounds of frontmost windows. Titles and
/// window contents are not needed to determine whether a display is occupied.
struct IslandVisibility: Sendable, Equatable {
  let fullscreenFrames: [CGRect]
  let inMissionControl: Bool
  let inGame: Bool

  static let clear = Self(fullscreenFrames: [], inMissionControl: false, inGame: false)

  func allows(_ display: DisplayDescriptor, options: IslandOptions) -> Bool {
    guard !(options.hideInMissionControl && inMissionControl), !(options.hideInGames && inGame)
    else { return false }
    guard options.hideInFullscreen else { return true }
    return !fullscreenFrames.contains { $0.insetBy(dx: -1, dy: -1).contains(display.frame) }
  }

  @MainActor
  static func observe(options: IslandOptions) async -> Self {
    guard let app = NSWorkspace.shared.frontmostApplication else { return .clear }
    let category =
      options.hideInGames
      ? app.bundleURL.flatMap(Bundle.init(url:))?.object(
        forInfoDictionaryKey: "LSApplicationCategoryType") as? String
      : nil
    let gaming = category == "public.app-category.games" || category?.hasSuffix("-games") == true
    guard options.hideInFullscreen || options.hideInMissionControl else {
      return Self(fullscreenFrames: [], inMissionControl: false, inGame: gaming)
    }
    let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
      .first?.processIdentifier
    return await inspectFrames(
      appPID: app.processIdentifier, dockPID: dockPID,
      mainTop: NSScreen.screens.first?.frame.maxY ?? 0,
      fullscreen: options.hideInFullscreen,
      mission: app.bundleIdentifier == "com.apple.exposelauncher",
      gaming: gaming)
  }

  // Only immutable facts cross the actor boundary. Window dictionaries are
  // created, inspected and released away from the UI executor.
  private static func inspectFrames(
    appPID: pid_t, dockPID: pid_t?, mainTop: CGFloat, fullscreen: Bool, mission: Bool, gaming: Bool
  ) async -> Self {
    guard !Task.isCancelled else { return .clear }
    let windows =
      CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID) as? [[String: Any]] ?? []
    var frames: [CGRect] = []
    var mission = mission
    for window in windows {
      guard let pid = window[kCGWindowOwnerPID as String] as? Int32,
        let layer = window[kCGWindowLayer as String] as? Int,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
      else { continue }
      if pid == dockPID && layer == 18 && rect.width > 300 && rect.height > 120 { mission = true }
      if fullscreen && layer == 0 && pid == appPID {
        frames.append(
          CGRect(x: rect.minX, y: mainTop - rect.maxY, width: rect.width, height: rect.height))
      }
    }
    return Self(fullscreenFrames: frames, inMissionControl: mission, inGame: gaming)
  }
}

struct IslandRenderOptions: Equatable {
  var preferences = IslandOptions()
  var focused = false
  var focusProfile = IslandFocusProfile.other
  var device: IslandHeadset?
  var outputKind: IslandDeviceKind?
  var decibels: Float?
  var remainingMinutes: Int?
  var adjustmentEvent: UInt64 = 0
  var weather: String?
  var canPair = false
  var outputLevel: Double?
  var outputName: String?
  var meter: IslandAudioMeter?
}

extension EnvironmentValues {
  @Entry var islandOptions = IslandRenderOptions()
  @Entry var islandTransitionInFlight = false
}

struct IslandMotion: Equatable {
  let horizontal: CGFloat
  let vertical: CGFloat
  let offset: CGFloat

  init(hovering: Bool, pressed: Bool, expanded: Bool, travel: SurfaceTravel, reduced: Bool) {
    guard !reduced else {
      horizontal = 1
      vertical = 1
      offset = 0
      return
    }
    let lift = hovering && !expanded
    let x = abs(travel.x)
    // The finger travels freely at first, with more resistance near the limit.
    let resisted = 1 - pow(1 - min(1, abs(travel.y)), 2)
    horizontal = (lift ? 1.075 : 1) * (lift && pressed ? 0.96 : 1) + 0.045 * x
    let y = travel.y < 0 ? -0.15 * resisted : 0.04 * resisted
    vertical = (lift ? 1.15 : 1) * (lift && pressed ? 0.9 : 1) + y
    offset = travel.x * (expanded ? 5 : 9)
  }
}

extension TopSurfacePanelContent {
  func audioSource(
    render: IslandRenderOptions, visible: Bool, reducedMotion: Bool
  ) -> String? {
    guard visible, !reducedMotion, render.preferences.useLiveAudio,
      case .media(let media) = self, media.level != .hardware,
      !media.isBrowsingPlayer, media.playbackState == .playing, media.appearance.showsWaveform,
      !(media.isExpanded && MediaSurfacePresentation(payload: media).usesInlineTransport),
      !(media.level == .compact && render.focused && render.preferences.focusInsteadOfWaveform)
    else { return nil }
    return media.session?.sourceBundleIdentifier
  }
}
