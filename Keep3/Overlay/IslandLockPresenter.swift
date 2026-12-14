import AppKit
import CoreGraphics
import OSLog
import SwiftUI

/// The card, status and notices always pass input through. An independently
/// bounded control can receive ordinary AppKit clicks only while authorised.
/// No panel accepts keyboard focus or becomes key/main.
@MainActor
final class IslandLockPanel: NSPanel {
  let isLockWidget: Bool
  private let backdrop: IslandLockBackdropSource
  private(set) var role: IslandLockControl?
  private weak var feed: IslandLockTrackFeed?
  private var permitsInput: (() -> Bool)?
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  nonisolated static func placement(on screen: CGRect, preview: Bool = false) -> CGRect {
    let width = min(720, max(0, screen.width - 32))
    let height = min(preview ? 88 : 62, screen.height * 0.22)
    // Leave the system clock at the top and user controls at the bottom clear.
    let inset = min(248, screen.height * 0.26)
    return CGRect(
      x: screen.midX - width / 2, y: screen.maxY - inset - height,
      width: width, height: height)
  }

  init(screenFrame: CGRect, preview: Bool, backdrop: IslandLockBackdropSource = .init()) {
    self.backdrop = backdrop
    isLockWidget = !preview
    let frame = Self.placement(on: screenFrame, preview: preview)
    super.init(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
      backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    isMovable = false
    becomesKeyOnlyIfNeeded = true
    ignoresMouseEvents = true
    acceptsMouseMovedEvents = false
    sharingType = .none
    animationBehavior = .none
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    canBecomeVisibleWithoutLogin = !preview
    level = preview ? .statusBar : .init(rawValue: Int(CGShieldingWindowLevel()))
  }

  fileprivate enum Widget {
    case status([IslandLockSummary.Item])
    case badge(TopSurfacePresentationStyle, IslandLockGlyph.Motion)
    case notice(IslandNotice, TopSurfacePresentationStyle, IslandOptions)
    case music(IslandLockTrackFeed, IslandLockMaterial, IslandLockControlLayout?)
  }

  fileprivate func display(_ widget: Widget, in frame: CGRect) {
    setFrame(frame, display: false)
    contentView = NSHostingView(
      rootView: view(for: widget, size: frame.size)
        .modifier(IslandLockBackdropModifier(source: backdrop))
        .frame(width: frame.width, height: frame.height)
        .allowsHitTesting(false))
    orderFrontRegardless()
  }

  @ViewBuilder
  private func view(for widget: Widget, size: CGSize) -> some View {
    switch widget {
    case .status(let items):
      IslandLockStatusRow(items: items, preview: !isLockWidget)
    case .badge(let style, let motion):
      IslandLockCap(style: style, size: size, motion: motion)
    case .notice(let notice, let style, let options):
      IslandNoticeView(notice: notice, style: style, size: size, onOpen: {})
        .environment(\.islandOptions, .init(preferences: options))
        .disabled(true)
    case .music(let feed, let material, let layout):
      IslandLockPlayerWidget(
        feed: feed, material: material, layout: layout, separateControls: true)
    }
  }

  /// Only the actual button/slider bounds become an input window. In particular,
  /// empty portions of the card never receive clicks intended for macOS.
  func prepareControl(
    _ role: IslandLockControl, feed: IslandLockTrackFeed, frame: CGRect,
    permitsInput: @escaping () -> Bool
  ) {
    self.role = role
    self.feed = feed
    self.permitsInput = permitsInput
    setFrame(frame, display: false)
    let permitted = { [weak self] in
      guard let self, !self.ignoresMouseEvents, let role = self.role else { return false }
      if self.isLockWidget, !self.isVisible || !self.occlusionState.contains(.visible) {
        return false
      }
      return role.isEnabled(for: self.feed?.track) && self.permitsInput?() == true
    }
    let host = IslandLockControlHost(
      rootView: IslandLockControlView(feed: feed, role: role, maySubmit: permitted))
    host.sizingOptions = []
    host.permitted = permitted
    contentView = host
  }

  func refreshInput() {
    guard let role, role.isEnabled(for: feed?.track), permitsInput?() == true else {
      ignoresMouseEvents = true
      return
    }
    ignoresMouseEvents = false
  }

  /// Disable the entire input path without changing what's drawn. A gesture
  /// already in progress must fail its permission check even after a relock.
  func revokeInput() {
    ignoresMouseEvents = true
    role = nil
    feed = nil
    permitsInput = nil
  }

  func clear() {
    revokeInput()
    orderOut(nil)
    contentView = nil
  }
}

@MainActor
final class IslandLockControlHost: NSHostingView<IslandLockControlView> {
  var permitted: () -> Bool = { false }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { permitted() }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard permitted(), bounds.contains(point) else { return nil }
    return super.hitTest(point)
  }
}

enum IslandLockPlacement: String {
  case inactive, waiting, standalone, grouped, unconfirmed

  static var currentSessionLocked: Bool {
    permitsWidget(session: CGSessionCopyCurrentDictionary() as? [String: Any])
  }

  /// Only the same logged-in user may see a retiring group. An unavailable
  /// console or a switch to a different user always requires immediate teardown.
  static func permitsExit(session: [String: Any]?) -> Bool {
    guard let session, session[kCGSessionOnConsoleKey as String] as? Bool == true,
      session[kCGSessionLoginDoneKey as String] as? Bool == true,
      let user = session[kCGSessionUserIDKey as String] as? NSNumber,
      user.uint32Value == getuid()
    else { return false }
    return true
  }

  /// The distributed event is an update signal, not proof of a lock.
  /// Display only in the current user's active, locked console session.
  static func permitsWidget(session: [String: Any]?) -> Bool {
    guard let session, session[kCGSessionOnConsoleKey as String] as? Bool == true,
      session["CGSSessionScreenIsLocked"] as? Bool == true
    else { return false }
    if let user = session[kCGSessionUserIDKey as String] as? NSNumber, user.uint32Value != getuid()
    {
      return false
    }
    if session[kCGSessionLoginDoneKey as String] as? Bool == false { return false }
    return true
  }
}

/// One opacity curve for the complete composition. The small input panels
/// remain pixel-aligned with their card, including on fractional screen origins.
struct IslandLockFade {
  // Match the existing island's outgoing content duration. Keep the desktop
  // glyph seated while the closed glyph still has significant opacity.
  static let glyphHandoff: TimeInterval = 0.105
  let duration: TimeInterval

  init?(reduceMotion: Bool, reduceTransparency: Bool) {
    guard !reduceTransparency else { return nil }
    duration = reduceMotion ? Self.glyphHandoff : 0.18
  }

  @MainActor
  func apply(to panels: [IslandLockPanel], completion: @escaping @MainActor () -> Void) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      for panel in panels { panel.animator().alphaValue = 0 }
    } completionHandler: {
      completion()
    }
  }
}

@MainActor
protocol IslandLockDisplaying: AnyObject {
  func show(_ summary: IslandLockSummary, options: IslandOptions, preview: Bool) -> Int
  var visibleCount: Int { get }
  var placement: IslandLockPlacement { get }
  func updatePlayback(_ track: IslandLockTrack?)
  func updateStatus(_ items: [IslandLockSummary.Item])
  func updateNotice(_ notice: IslandNotice?)
  func movePreview(_ options: IslandOptions)
  func adaptBackdrop()
  func fadeOut(preview: Bool, completion: @escaping @MainActor () -> Void)
  func hide()
}

extension IslandLockDisplaying {
  func updateStatus(_ items: [IslandLockSummary.Item]) {}
  func updateNotice(_ notice: IslandNotice?) {}
  func movePreview(_ options: IslandOptions) {}
  func adaptBackdrop() {}
}

@MainActor
private final class IslandLockWindows: IslandLockDisplaying {
  private struct TopRegion {
    let panel: IslandLockPanel
    let geometry: DisplayGeometry
    let appearance: IslandOptions
    let badge: SurfaceLayout?
  }

  private struct PreviewCard {
    let display: IslandDisplay
    let card: IslandLockPanel
    let controls: [IslandLockPanel]
  }

  var onRequest: IslandLockCommandHandler?
  var onSampleChange: (() -> Void)?
  var mayHandleInput: () -> Bool = { false }
  private var panels: [IslandLockPanel] = []
  private var statusPanels: [(IslandLockPanel, CGRect)] = []
  private var backdrops: [(CGRect, IslandLockBackdropSource)] = []
  private var regions: [TopRegion] = []
  private var previewCards: [PreviewCard] = []
  private var playback: IslandLockTrackFeed?
  private var widgetGroup: IslandLockWidgetGroup?
  private(set) var placement: IslandLockPlacement = .inactive

  var visibleCount: Int {
    panels.filter { $0.role == nil && $0.isVisible && $0.occlusionState.contains(.visible) }.count
  }

  func adaptBackdrop() {
    guard placement == .grouped else { return }
    for (frame, backdrop) in backdrops { backdrop.begin(on: frame) }
  }

  func updatePlayback(_ track: IslandLockTrack?) {
    var allowed = track
    if placement != .grouped { allowed?.controls = nil }
    playback?.replace(allowed)
    for panel in panels where panel.role != nil { panel.refreshInput() }
  }

  func updateStatus(_ items: [IslandLockSummary.Item]) {
    for (panel, frame) in statusPanels {
      if items.isEmpty { panel.clear() } else { panel.display(.status(items), in: frame) }
    }
  }

  func updateNotice(_ notice: IslandNotice?) {
    for region in regions {
      if let notice {
        let layout = region.geometry.islandNoticeLayout(notice)
        region.panel.display(
          .notice(notice, layout.presentationStyle, region.appearance),
          in: layout.surfaceFrameInScreen)
      } else if let badge = region.badge {
        region.panel.display(
          .badge(badge.presentationStyle, .settled), in: badge.surfaceFrameInScreen)
      } else {
        region.panel.clear()
      }
    }
  }

  func movePreview(_ options: IslandOptions) {
    guard let track = playback?.track else { return }
    for preview in previewCards {
      let layout = IslandLockLayout(
        display: preview.display, summary: .init(playback: track), options: options, preview: true)
      guard let player = layout.player else { continue }
      preview.card.setFrameOrigin(player.origin)
      for panel in preview.controls {
        guard let role = panel.role, let controls = layout.controls else { continue }
        panel.setFrameOrigin(controls.screenRect(role, in: player).origin)
      }
    }
  }

  func show(_ summary: IslandLockSummary, options: IslandOptions, preview: Bool) -> Int {
    hide()
    if !preview {
      guard options.lockWidgets else { return 0 }
      guard IslandLockPlacement.currentSessionLocked else {
        placement = .waiting
        return 0
      }
    }
    let screens = IslandDisplay.selected(IslandDisplay.current(), options: options)
    for screen in screens
    where screen.descriptor.frame.width > 160 && screen.descriptor.frame.height > 320 {
      let layout = IslandLockLayout(
        display: screen, summary: summary, options: options, preview: preview)
      let backdrop = IslandLockBackdropSource()
      if !preview, options.lockWidgets,
        (layout.status != nil && !summary.items.isEmpty) || layout.player != nil
      {
        backdrops.append((screen.descriptor.frame, backdrop))
      }
      func makePanel() -> IslandLockPanel {
        let panel = IslandLockPanel(
          screenFrame: screen.descriptor.frame, preview: preview, backdrop: backdrop)
        panels.append(panel)
        return panel
      }
      if layout.badge != nil || (!preview && options.hasLockNotices) {
        let panel = makePanel()
        if let badge = layout.badge {
          panel.display(
            .badge(badge.presentationStyle, preview ? .preview : .close),
            in: badge.surfaceFrameInScreen)
        }
        if !preview {
          var appearance = IslandOptions()
          appearance.hudStyle = options.hudStyle
          appearance.hudResponse = options.hudResponse
          appearance.showPercentage = options.showPercentage
          appearance.contrastOutline = options.contrastOutline
          regions.append(
            .init(
              panel: panel, geometry: .init(descriptor: screen.descriptor.adjusted(options)),
              appearance: appearance, badge: layout.badge))
        }
      }
      if let status = layout.status {
        let panel = makePanel()
        if !summary.items.isEmpty || preview { panel.display(.status(summary.items), in: status) }
        if !preview { statusPanels.append((panel, status)) }
      }
      if let player = layout.player {
        let feed: IslandLockTrackFeed
        if let playback {
          feed = playback
        } else if preview {
          feed = .demo(summary.playback ?? .demo(), volume: layout.controls?.volume == true)
          feed.onSampleChange = { [weak self] in self?.onSampleChange?() }
        } else {
          feed = IslandLockTrackFeed(summary.playback) { [weak self] in
            await self?.onRequest?($0) ?? false
          }
        }
        playback = feed
        let card = makePanel()
        card.display(.music(feed, options.lockMaterial, layout.controls), in: player)
        var buttons: [IslandLockPanel] = []
        if let controls = layout.controls {
          for role in controls.roles {
            let panel = makePanel()
            panel.prepareControl(role, feed: feed, frame: controls.screenRect(role, in: player)) {
              [weak self] in
              guard let self else { return false }
              return preview || (self.placement == .grouped && self.mayHandleInput())
            }
            panel.orderFrontRegardless()
            if preview { buttons.append(panel) }
          }
        }
        if preview { previewCards.append(.init(display: screen, card: card, controls: buttons)) }
      }
    }
    // Attach while all panels are passive. No private API is used for input.
    if !preview, !panels.isEmpty {
      widgetGroup = IslandLockWidgetGroup(panels: panels)
      if let widgetGroup {
        placement = widgetGroup.membershipConfirmed == true ? .grouped : .unconfirmed
      } else {
        placement = .standalone
      }
      if placement != .grouped { updatePlayback(playback?.track) }
    }
    for panel in panels where panel.role != nil { panel.refreshInput() }
    return panels.filter { $0.role == nil && $0.isVisible }.count
  }

  func fadeOut(preview: Bool, completion: @escaping @MainActor () -> Void) {
    for panel in panels { panel.revokeInput() }
    playback?.onSampleChange = nil
    let workspace = NSWorkspace.shared
    guard
      let fade = IslandLockFade(
        reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
        reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency),
      !panels.isEmpty, panels.allSatisfy({ $0.isLockWidget != preview }),
      preview
        || (placement == .grouped && widgetGroup?.membershipConfirmed == true
          && IslandLockPlacement.permitsExit(
            session: CGSessionCopyCurrentDictionary() as? [String: Any]))
    else {
      completion()
      return
    }
    placement = .inactive
    // Never order a window back in, move it to a desktop, or make a copy of
    // its contents. An already occluded window must not reappear mid-fade.
    var visible: [IslandLockPanel] = []
    for panel in panels {
      if panel.isVisible, panel.occlusionState.contains(.visible) {
        visible.append(panel)
      } else {
        panel.clear()
      }
    }
    guard !visible.isEmpty else {
      completion()
      return
    }
    fade.apply(to: visible, completion: completion)
  }

  func hide() {
    for panel in panels { panel.clear() }
    playback?.replace(nil)
    for (_, backdrop) in backdrops { backdrop.stop() }
    backdrops.removeAll()
    widgetGroup?.finish()
    widgetGroup = nil
    panels.removeAll()
    statusPanels.removeAll()
    regions.removeAll()
    previewCards.removeAll()
    playback = nil
    placement = .inactive
  }
}

@MainActor
final class IslandLockPresenter: NSObject {
  // A loss of access must end an affected fade immediately. Retain only the
  // field types, since desktop sources can also report unrelated denials.
  private struct RetiringContent {
    let fields: Set<IslandLockField>
    let hasPlayback: Bool
  }

  private let log = Logger(subsystem: "dev.keep3.Keep3", category: "LockDisplay")
  private let windows: any IslandLockDisplaying
  private let clock: any AppTimerScheduling
  private let hold: IslandLockDisplayHold
  private let sessionLocked: () -> Bool
  private var confirmed = false
  private var screenSaver = false
  private var pauseTicket: UInt64 = 0
  private var pauseTimer: (any AppTimerCancellation)?
  private var pauseExpired = false
  private var expectedEnd: Date?
  private var previewTicket: UInt64 = 0
  private lazy var notices: IslandTimeline = IslandTimeline(scheduler: clock) { [weak self] in
    guard let self, self.confirmed, !self.screenSaver, self.sessionLocked() else { return }
    self.windows.updateNotice(self.notices.notice)
  }
  private var observing = false
  private var displayAvailable = true
  private var pending: (any AppTimerCancellation)?
  private var generation: UInt64 = 0
  private var retiring: RetiringContent?
  private var snapshot: IslandLockSummary?
  private(set) var isLocked = false
  private(set) var isPreviewing = false
  private var didPresent = false
  private var canRefreshTrack = false
  var onPreviewChanged: (() -> Void)?
  var onTransition: ((IslandLockCue) -> Void)?
  var onLockChanged: ((Bool) -> Void)?
  var onPresentationChanged: ((Bool) -> Void)?
  var onControl: IslandLockCommandHandler?
  var onStatus: ((String?) -> Void)?
  var options: () -> IslandOptions = { .init() }
  var canShowNearbyWeather: () -> Bool = { false }
  var capture: () -> IslandLockSummary? = { nil }

  init(
    windows: (any IslandLockDisplaying)? = nil,
    clock: any AppTimerScheduling = TaskAppTimerScheduler(),
    hold: IslandLockDisplayHold = .init(),
    sessionLocked: @escaping () -> Bool = { IslandLockPlacement.currentSessionLocked }
  ) {
    self.windows = windows ?? IslandLockWindows()
    self.clock = clock
    self.hold = hold
    self.sessionLocked = sessionLocked
    super.init()
    if let panels = self.windows as? IslandLockWindows {
      panels.mayHandleInput = { [weak self] in self?.permitsControls == true }
      panels.onRequest = { [weak self] request in
        guard let self, self.accepts(request) else { return false }
        return await self.onControl?(request) ?? false
      }
      panels.onSampleChange = { [weak self] in self?.schedulePreviewExpiry(after: 12) }
    }
  }

  private var permitsControls: Bool {
    isLocked && !screenSaver && displayAvailable && !isPreviewing && options().lockAllowsControls
      && sessionLocked()
  }

  func accepts(_ request: IslandLockRequest) -> Bool {
    guard confirmed, windows.placement == .grouped, permitsControls,
      let controls = snapshot?.playback?.controls, controls.token == request.token,
      controls.permits(request.action)
    else { return false }
    if case .volume = request.action { return options().lockVolume }
    return true
  }

  func start() {
    guard !observing else { return }
    observing = true
    let center = DistributedNotificationCenter.default()
    center.addObserver(
      self, selector: #selector(didLock), name: .init("com.apple.screenIsLocked"),
      object: nil, suspensionBehavior: .deliverImmediately)
    center.addObserver(
      self, selector: #selector(saverBegan), name: .init("com.apple.screensaver.didstart"),
      object: nil, suspensionBehavior: .deliverImmediately)
    center.addObserver(
      self, selector: #selector(saverEnded), name: .init("com.apple.screensaver.didstop"),
      object: nil, suspensionBehavior: .deliverImmediately)
    center.addObserver(
      self, selector: #selector(didUnlock), name: .init("com.apple.screenIsUnlocked"),
      object: nil, suspensionBehavior: .deliverImmediately)
  }

  func stop() {
    observing = false
    DistributedNotificationCenter.default().removeObserver(self)
    onPreviewChanged = nil
    cancelPresentation()
    clearPause()
    hold.end(reset: true)
    screenSaver = false
    snapshot = nil
    canRefreshTrack = false
    didPresent = false
    isLocked = false
  }

  @objc private func didLock() { if observing { setLocked(true) } }
  @objc private func didUnlock() { if observing { setLocked(false) } }

  @objc private func saverBegan() { if observing { setScreenSaver(true) } }
  @objc private func saverEnded() { if observing { setScreenSaver(false) } }

  func setScreenSaver(_ active: Bool) {
    guard active != screenSaver else { return }
    screenSaver = active
    if active { hold.end() }
    cancelPresentation()
    if isLocked { scheduleSummary() }
  }

  func setLocked(_ locked: Bool) {
    guard isLocked != locked else { return }
    isLocked = locked
    let fade =
      !locked && confirmed && displayAvailable && !screenSaver
      && options().lockWidgets && windows.placement == .grouped
    cancelPresentation(fade: fade)
    clearPause()
    hold.end(reset: true)
    if locked {
      didPresent = false
      // Gather only enabled fields before the desktop observers are stopped.
      if displayAvailable { snapshot = options().lockWidgets ? capture() : nil }
      canRefreshTrack = snapshot?.playback != nil
      onLockChanged?(true)
      if !displayAvailable, options().lockWidgets {
        onStatus?("已收到锁屏事件，等待显示器唤醒。")
      }
      scheduleSummary()
    } else {
      snapshot = nil
      canRefreshTrack = false
      let shouldOpen = didPresent && displayAvailable && options().lockWidgets
      didPresent = false
      // Prime the desktop notice before restoring any sources. A source may
      // synchronously render the resting island during onLockChanged.
      if shouldOpen, !isLocked { onTransition?(.unlock) }
      if !isLocked { onLockChanged?(false) }
    }
  }

  func setDisplayAvailable(_ available: Bool) {
    guard displayAvailable != available else { return }
    displayAvailable = available
    cancelPresentation()
    if !available {
      // A screen can sleep before the lock notification. Its next wake must
      // be able to restore the selected fields without restarting media.
      if !isLocked { snapshot = options().lockWidgets ? capture() : nil }
      // Sleeping terminates the media subscription. Its last track and
      // controls cannot be reused on wake, even if the app name matches.
      hold.end()
      clearPause()
      snapshot?.playback = nil
      snapshot?.awaitingTrack = false
      canRefreshTrack = false
    } else if isLocked {
      scheduleSummary()
    } else {
      snapshot = nil
    }
  }

  func refreshDisplays() {
    finishFade()
    if isPreviewing { cancelPresentation() }
    guard isLocked, displayAvailable else { return }
    cancelPresentation()
    scheduleSummary()
  }

  func updatePlayback(_ track: IslandLockTrack?) {
    if track == nil, retiring?.hasPlayback == true { finishFade() }
    guard isLocked, displayAvailable, canRefreshTrack else { return }
    let current = options()
    var safe = track?.redacted(using: current)
    if let value = safe, !keepsTrack(value, timeout: current.lockPauseSeconds) { safe = nil }
    snapshot?.playback = safe
    snapshot?.awaitingTrack = safe == nil
    if screenSaver { safe?.controls = nil }
    windows.updatePlayback(safe)
  }

  /// A paused player and a finished song with no subsequent metadata both
  /// become idle. Volume or artwork notifications must not postpone expiry.
  private func keepsTrack(_ track: IslandLockTrack, timeout: Int) -> Bool {
    let end = track.expectedEnd
    guard timeout > 0, !track.playing || end != nil else {
      clearPause()
      return true
    }
    if pauseExpired, !track.playing { return false }
    if expectedEnd != end { clearPause() }
    if pauseExpired { return false }
    guard pauseTimer == nil else { return true }
    expectedEnd = end
    let remaining = max(0, end?.timeIntervalSinceNow ?? 0)
    let ticket = pauseTicket
    pauseTimer = clock.schedule(after: remaining + Double(timeout)) { [weak self] in
      guard let self, self.pauseTicket == ticket, self.isLocked else { return }
      self.pauseTimer = nil
      self.pauseExpired = true
      self.snapshot?.playback = nil
      self.snapshot?.awaitingTrack = true
      self.windows.updatePlayback(nil)
    }
    return true
  }

  private func clearPause() {
    pauseTicket &+= 1
    pauseTimer?.cancel()
    pauseTimer = nil
    pauseExpired = false
    expectedEnd = nil
  }

  var shouldWatchWeatherPermission: Bool {
    let settings = options()
    return settings.lockWidgets && settings.lockWeather && settings.automaticWeatherLocation
      && snapshot?.items.contains(where: { $0.field == .weather }) == true
  }

  func removeWeather() { removeField(.weather) }
  func removeCalendar() { removeField(.calendar) }

  private func removeField(_ field: IslandLockField) {
    if retiring?.fields.contains(field) == true { finishFade() }
    // Sleep can take the snapshot before the lock notification arrives.
    // Read-only screen saver panels are displayed without enabling controls.
    guard snapshot?.items.contains(where: { $0.field == field }) == true else { return }
    snapshot?.items.removeAll { $0.field == field }
    if isLocked && displayAvailable { windows.updateStatus(snapshot?.items ?? []) }
  }

  func updateStatus(_ state: IslandSystemState) {
    guard isLocked, confirmed, !screenSaver, sessionLocked() else { return }
    let old = snapshot?.items
    snapshot?.updateStatus(state, options: options())
    if let items = snapshot?.items, items != old { windows.updateStatus(items) }
  }

  @discardableResult
  func showNotice(_ notice: IslandNotice, focused: Bool) -> Bool {
    let current = options()
    guard isLocked, confirmed, !screenSaver, displayAvailable, sessionLocked(),
      let safe = notice.allowedOnLock(using: current, focused: focused)
    else { return false }
    return notices.present(safe, options: current)
  }

  func clearContent() {
    cancelPresentation()
    clearPause()
    hold.end()
    snapshot = nil
    didPresent = false
    canRefreshTrack = false
    onStatus?(nil)
  }

  func preview(_ sample: IslandLockSummary, options: IslandOptions) {
    guard !isLocked, !screenSaver, displayAvailable else { return }
    cancelPresentation()
    isPreviewing = true
    onPreviewChanged?()
    _ = windows.show(sample, options: options, preview: true)
    schedulePreviewExpiry(after: 4)
  }

  private func schedulePreviewExpiry(after delay: TimeInterval) {
    guard isPreviewing else { return }
    pending?.cancel()
    previewTicket &+= 1
    let ticket = previewTicket
    pending = clock.schedule(after: delay) { [weak self] in
      guard let self, self.previewTicket == ticket, self.isPreviewing, !self.isLocked else {
        return
      }
      self.cancelPresentation(fade: true)
    }
  }

  func repositionPreview(_ options: IslandOptions) {
    guard isPreviewing, !isLocked, !screenSaver, displayAvailable else { return }
    windows.movePreview(options)
    schedulePreviewExpiry(after: 4)
  }

  private func scheduleSummary(mayRetry: Bool = true) {
    guard isLocked, displayAvailable, options().lockWidgets,
      !screenSaver || options().lockScreenSaver
    else { return }
    guard snapshot != nil else {
      onStatus?("本次锁屏没有可显示的内容。可勾选电量或检查所选来源。")
      return
    }
    // The desktop is still switching Spaces when the first lock event arrives.
    // Recheck this presentation after the transition, not just on notification.
    onStatus?("已收到锁屏事件，尚未提交组件。")
    let ticket = generation
    pending = clock.schedule(after: 0.35) { [weak self] in
      guard let self, self.generation == ticket, self.isLocked, self.displayAvailable,
        var summary = self.snapshot
      else { return }
      self.pending = nil
      var current = self.options()
      guard current.lockWidgets, !self.screenSaver || current.lockScreenSaver else { return }
      if current.automaticWeatherLocation && !self.canShowNearbyWeather() {
        self.removeWeather()
        summary.items.removeAll { $0.field == .weather }
      }
      if self.screenSaver {
        current.lockControls = false
        summary.playback?.controls = nil
      }
      let count = self.windows.show(summary, options: current, preview: false)
      let placement = self.windows.placement
      self.log.info(
        "Widget placement: \(placement.rawValue, privacy: .public), panels: \(count, privacy: .public)"
      )
      if placement == .waiting || !self.sessionLocked() {
        self.windows.hide()
        self.hold.end()
        if mayRetry {
          self.scheduleSummary(mayRetry: false)
        } else {
          self.onStatus?("系统未确认当前用户的锁屏状态，未显示摘要。")
        }
        return
      }
      if !self.screenSaver {
        self.confirmed = true
        if placement == .grouped, count > 0, !summary.items.isEmpty || summary.playback != nil {
          self.windows.adaptBackdrop()
        }
        self.hold.start(options: current)
        self.onPresentationChanged?(true)
      }
      // Sounds are individually opt-in and can accompany an otherwise
      // empty lock state. The window host has already checked the session.
      let soundsOnly =
        !current.lockGlyph && summary.items.isEmpty && summary.playback == nil
        && (current.lockSound || current.unlockSound)
      if !self.didPresent && (count > 0 || soundsOnly) {
        self.didPresent = true
        self.onTransition?(.lock)
      }
      guard count > 0 else {
        if current.hasLockNotices {
          self.onStatus?("锁屏提示已就绪，发生变化时才显示。")
        } else if current.lockAwakeMinutes > 0 {
          self.onStatus?("已向系统申请限时保持屏幕常亮。")
        } else {
          self.onStatus?(soundsOnly ? "上次锁屏没有可显示的项目，已保留音效。" : "本次锁屏没有可用的显示器。")
        }
        return
      }
      self.onStatus?("已提交 \(count) 个锁屏组件窗口。")
      // A successful orderFront is not a visibility check. AppKit updates
      // the occlusion state after the window server has composited the panel.
      self.pending = self.clock.schedule(after: 0.65) { [weak self] in
        guard let self, self.generation == ticket, self.isLocked, self.displayAvailable else {
          return
        }
        self.pending = nil
        let visible = self.windows.visibleCount
        self.log.info("Widget visibility: \(visible, privacy: .public)")
        let fallback = current.lockAllowsControls ? "已退回只读，可使用键盘或耳机的媒体键。" : ""
        switch placement {
        case .standalone:
          self.onStatus?("系统不支持独立组件空间，普通窗口可能被锁屏遮挡。" + fallback)
        case .unconfirmed:
          self.onStatus?("已创建锁屏组件，但系统未确认它已加入独立显示空间。" + fallback)
        default:
          self.onStatus?(
            visible > 0
              ? "上次锁屏时，系统报告 \(visible) 个组件窗口可见。"
              : "上次锁屏已创建组件，系统未报告窗口可见。")
        }
      }
    }
  }

  private func finishFade() {
    guard retiring != nil else { return }
    retiring = nil
    windows.hide()
  }

  private func cancelPresentation(fade: Bool = false) {
    let wasConfirmed = confirmed
    confirmed = false
    notices.clear(notify: false)
    generation &+= 1
    pending?.cancel()
    pending = nil
    if fade {
      retiring = RetiringContent(
        fields: Set(snapshot?.items.compactMap(\.field) ?? []),
        hasPlayback: snapshot?.playback != nil)
      let ticket = generation
      windows.fadeOut(preview: isPreviewing) { [weak self] in
        guard let self, self.generation == ticket else { return }
        self.finishFade()
      }
    } else {
      retiring = nil
      windows.hide()
    }
    if wasConfirmed { onPresentationChanged?(false) }
    if isPreviewing {
      isPreviewing = false
      onPreviewChanged?()
    }
  }
}
