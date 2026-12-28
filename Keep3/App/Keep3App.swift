import AppKit
import EventKit
import SwiftUI

@MainActor
struct MediaPlayerApplicationActivator {
  private let activateApplication: (String) -> Bool

  init(_ activateApplication: @escaping (String) -> Bool) {
    self.activateApplication = activateApplication
  }

  func activate(bundleIdentifier: String?) -> Bool {
    guard let bundleIdentifier,
      MediaPreferences.isPersistableBundleIdentifier(bundleIdentifier)
    else {
      return false
    }
    return activateApplication(bundleIdentifier)
  }

  static let live = Self { bundleIdentifier in
    guard
      let applicationURL = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: bundleIdentifier
      )
    else {
      return false
    }
    ApplicationDestination.application(applicationURL).open()
    return true
  }
}

@main
enum Keep3Entry {
  @MainActor
  static func main() {
    if PlayingTabBridge.isCompanion(CommandLine.arguments) {
      PlayingTabBridge.serve()
    } else {
      Keep3App.main()
    }
  }
}

struct Keep3App: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    Settings {
      EmptyView()
    }
    .commands {
      AppCommands(
        updateController: appDelegate.updateController,
        onOpenSettings: appDelegate.openSettings,
        onOpenCards: appDelegate.openCards,
        onOpenHistory: appDelegate.openHistory
      )
    }
  }
}

private struct AppCommands: Commands {
  @ObservedObject var updateController: SparkleUpdateController
  let onOpenSettings: () -> Void
  let onOpenCards: () -> Void
  let onOpenHistory: () -> Void

  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("设置…", action: onOpenSettings)
        .keyboardShortcut(",", modifiers: .command)
    }

    CommandGroup(after: .windowArrangement) {
      Button("重点卡片", action: onOpenCards)
        .keyboardShortcut("1", modifiers: .command)
      Button("历史记录", action: onOpenHistory)
        .keyboardShortcut("2", modifiers: .command)
    }

    CommandGroup(after: .appInfo) {
      Button("检查更新…") {
        updateController.checkForUpdates()
      }
      .disabled(!updateController.canCheckForUpdates)
      .accessibilityLabel("检查 Keep3 更新")
    }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let appModel = AppDelegate.makeAppModel()
  private let preferences = AppDelegate.makePreferences()
  private let mediaPreferences = AppDelegate.makeMediaPreferences()
  private let calendarPreferences = AppDelegate.makeCalendarPreferences()
  private let launchAtLoginController = LaunchAtLoginController.live()
  private lazy var topSurfaceController = TopSurfaceController(
    actions: surfaceActions, menuBar: liveSourcesEnabled ? preferences.island.menuBar : nil)
  private let mediaPlayerApplicationActivator =
    MediaPlayerApplicationActivator.live
  private let surfaceHapticFeedback = AppKitSurfaceHapticFeedback()
  lazy var updateController = AppDelegate.makeUpdateController()

  func openCards() {
    editorWindowController.showEditor()
  }

  func openHistory() {
    editorWindowController.showHistory()
  }

  func openSettings() {
    editorWindowController.showSettings()
  }

  private var state = Keep3State()
  private var isSurfaceAvailable = true
  private var activeMediaEpoch: UInt64?
  private var currentMediaSnapshot: MediaSessionSnapshot?
  private var subscribedMediaSource: MediaPlaybackSource?
  private var browserFocusTask: Task<Void, Never>?
  private var calendarOpenTask: Task<Void, Never>?
  private let mediaPauseTimer = MediaPauseTimer()
  private var mediaInterruptionTask: Task<Void, Never>?
  private var mediaLifecycleGeneration: UInt64 = 0
  private var isMediaSubscriptionStarting = false
  private var mediaApplicationLifecycleTask: Task<Void, Never>?
  private let mediaLifecycleQueue = SerialMediaLifecycleQueue()
  private var surfaceGestureRecognizer = SurfaceGestureRecognizer()
  private lazy var timeline: IslandTimeline = IslandTimeline { [weak self] in
    guard let self else { return }
    self.renderSelectedSurface()
    guard self.timeline.notice == nil else { return }
    self.reconcilePointerAfterNotice()
    if let priority = self.timeline.takeDeferredMeeting() {
      self.returnAfterMeeting(to: priority)
    }
  }
  private var expandedChoice: ExpandedSurfaceChoice?
  // Player and pair share the same compact surface. Keep only an explicit
  // page choice for this media session, never an automatic pairing.
  private var selectedMediaPage: ExpandedSurfaceChoice?
  private var calendarPlan = CalendarAlertPlan()
  private let journey = IslandJourney()
  private let forecast = IslandForecastSource()
  private var calendarRefresh: Task<Void, Never>?
  private var calendarDelivery: Task<Void, Never>?
  private var calendarReturn: Task<Void, Never>?
  private var hoveredWing = false
  private var topEdgeDeadline = ContinuousClock.now
  private var hoverExit: Task<Void, Never>?
  private var lastHaptic = ContinuousClock.now - .seconds(1)
  private var islandVisibility = IslandVisibility.clear
  private var islandRender = IslandRenderOptions()
  private var activeProfile: IslandFocusProfile? {
    let state = monitoringLock && isScreenLocked ? systemMonitor.state : systemState
    return state.focused ? state.focusProfile : nil
  }
  private var prioritizesWork: Bool {
    guard let activeProfile else { return false }
    return preferences.island.options.rule(for: activeProfile).prioritizeFocus
  }
  private var islandOptions: IslandOptions {
    preferences.island.options.resolved(for: activeProfile)
  }
  private let chimePlayer = IslandChimePlayer()
  private var deviceExample: IslandHeadset?
  private var exampleFinish: IslandHeadphoneFinish?
  private let systemMonitor = IslandSystemMonitor()
  private let spectrum = PlayerSpectrum()
  private var systemState = IslandSystemState()
  private var environmentRefresh: Task<Void, Never>?
  private var visibilityScan: Task<Void, Never>?
  private var liveSourcesEnabled: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment["KEEP3_UI_TEST_STATE_PATH"] == nil
      && environment["XCTestConfigurationFilePath"] == nil
  }
  private var isScreenLocked: Bool { lockPresenter.isLocked }
  private let lockPresenter = IslandLockPresenter()
  private let lockAudio = IslandLockAudio()
  private var lockMediaSource: IslandLockMediaSource?
  private var lockMediaSnapshot: MediaSessionSnapshot?
  private lazy var lockTransport = IslandLockTransport(sender: mediaAdapter)
  private var monitoringLock = false
  private var isRenderingSurface = false
  private var needsRender = false
  private var isMediaOwningSurface = false
  private var sourceFocusPayload: FocusSurfacePayload?
  private var sourceMediaPayload: MediaSurfacePayload?
  private var calendarState: CalendarSessionState = .disabled
  private var calendarRevision: UInt64 = 0
  private var calendarStoreObserver: NSObjectProtocol?
  private lazy var editorWindowController = EditorWindowController(
    model: appModel,
    preferences: preferences,
    mediaPreferences: mediaPreferences,
    calendarPreferences: calendarPreferences,
    calendarCoordinator: calendarSessionCoordinator,
    launchAtLoginController: launchAtLoginController,
    updateController: updateController
  )

  private lazy var interactionModel = TopSurfaceInteractionModel(
    onIntent: { [weak self] intent in
      self?.handleFocusInteraction(intent)
    },
    onPauseRotation: { [weak self] in
      self?.rotationCoordinator.setFocusInteractionPaused(true)
    },
    onResumeRotation: { [weak self] in
      self?.rotationCoordinator.setFocusInteractionPaused(false)
    },
    onOpenItem: { [weak self] itemID in
      self?.openEditor(for: itemID)
    }
  )
  private lazy var mediaSurfaceInteractionModel =
    MediaSurfaceInteractionModel(
      onTrackPeek: { [weak self] peek in
        self?.surfaceModeCoordinator.updateMediaTrackPeek(peek)
      }
    )
  private lazy var mediaAdapter: any MediaSessionAdapter =
    makeMediaAdapter()
  private lazy var playerBrowser: MediaPlayerBrowser = MediaPlayerBrowser(
    adapter: mediaAdapter, onChange: { [weak self] in self?.renderSelectedSurface() })
  private lazy var mediaInterruptions = MediaInterruptionCoordinator(
    observer: CoreAudioActivityObserver(), scheduler: TaskAppTimerScheduler()
  ) { [weak self] player in
    self?.pauseForInterruption(player)
  }
  private lazy var mediaSessionCoordinator = MediaSessionCoordinator {
    [weak self] snapshot in
    self?.handleMediaSnapshot(snapshot)
  }
  private lazy var mediaCommandCoordinator = MediaCommandCoordinator(
    sender: mediaAdapter,
    onPendingActionChange: { [weak self] action in
      self?.handlePendingMediaActionChange(action)
    },
    onConfirmedTrackChange: { [weak self] change in
      self?.mediaSurfaceInteractionModel.receiveConfirmedTrackChange(change)
    }
  )

  private lazy var rotationCoordinator = RotationCoordinator {
    [weak self] itemID in
    self?.showRotatedItem(itemID)
  }
  private lazy var surfaceModeCoordinator = SurfaceModeCoordinator(
    onPresentation: { [weak self] presentation in
      self?.handleSourcePresentation(presentation)
    },
    onFocusPayloadChange: { [weak self] payload in
      self?.handleSourceFocusPayload(payload)
    }
  )
  private lazy var surfaceNavigationCoordinator =
    SurfaceNavigationCoordinator(
      showsFocusTitle: preferences.showsFocusTitle,
      onStateChange: { [weak self] state in
        self?.handleNavigationState(state)
      }
    )
  private lazy var calendarSessionCoordinator = CalendarSessionCoordinator(
    provider: AppDelegate.makeCalendarProvider(),
    linkDefaults: liveSourcesEnabled ? UserDefaults.standard : nil,
    onStateChange: { [weak self] state in
      self?.handleCalendarState(state)
    }
  )
  private lazy var workspaceApplicationObserver =
    WorkspaceApplicationObserver { [weak self] bundleIdentifier in
      self?.handleFrontmostApplicationChange(bundleIdentifier)
    } onApplicationLifecycleChange: { [weak self] _ in
      self?.handleApplicationLifecycleChange()
    }
  private lazy var displayLifecycleCoordinator = DisplayLifecycleCoordinator(
    onRefresh: { [weak self] in
      self?.refreshSurface()
    },
    onDeactivate: { [weak self] in
      self?.deactivateSurface()
    },
    onActivate: { [weak self] in
      self?.activateSurface()
    }
  )
  private lazy var displayLifecycleObserver = DisplayLifecycleObserver {
    [weak self] event in
    self?.handleDisplayLifecycleEvent(event)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let backgroundLaunch = Self.isBackgroundLaunch(NSAppleEventManager.shared().currentAppleEvent)
    islandRender.preferences = islandOptions
    preferences.island.onChange = { [weak self] old, new in self?.applyIslandOptions(old, new) }
    preferences.island.menuBar.shortcut.onPress = { [weak self] in
      self?.selectExpanded(.applications)
    }
    if liveSourcesEnabled {
      preferences.island.menuBar.onAvailabilityChange = { [weak self] in
        guard let self else { return }
        if !self.applicationsAvailable && self.expandedChoice == .applications {
          self.dismissSurfaceNavigation()
        } else {
          self.renderSelectedSurface()
        }
      }
      preferences.island.menuBar.setActive(islandOptions.collectMenuBar)
      if mediaPreferences.focusesBrowserPlaybackTab {
        PlayingTabRegistration.local?.restoreIfMoved()
      }
    }
    preferences.island.onPreview = { [weak self] notice in
      guard let self, self.isSurfaceAvailable, !self.isScreenLocked else { return }
      self.topSurfaceController.endKeyboardNavigation()
      self.deviceExample = nil
      self.exampleFinish = nil
      if notice.isAdjustment { self.islandRender.adjustmentEvent &+= 1 }
      self.timeline.present(notice, options: self.islandOptions)
    }
    preferences.island.onPreviewDevice = { [weak self] kind, finish in
      guard let self, self.isSurfaceAvailable, !self.isScreenLocked else { return }
      self.topSurfaceController.endKeyboardNavigation()
      self.deviceExample = .example(kind)
      self.exampleFinish = finish
      self.timeline.present(.connected(kind.example), options: self.islandOptions)
    }
    preferences.island.onPreviewChime = { [weak self] cue in
      guard let self, self.liveSourcesEnabled, !self.isScreenLocked else { return }
      self.lockAudio.stop()
      self.chimePlayer.play(cue, preview: true)
    }
    preferences.island.onRetryWeather = { [weak self] in
      guard let self, self.liveSourcesEnabled, !self.isScreenLocked else { return }
      self.forecast.stop()
      self.forecast.configure(self.islandOptions)
    }
    spectrum.onUpdate = { [weak self] meter, status in
      guard let self else { return }
      if self.preferences.island.audioStatus != status {
        self.preferences.island.audioStatus = status
      }
      if self.islandRender.meter != meter {
        self.islandRender.meter = meter
        self.renderSelectedSurface()
      }
    }
    journey.onUpdate = { [weak self] message in
      self?.preferences.island.routeStatus = message
      self?.updateCalendarActivity()
    }
    lockPresenter.canShowNearbyWeather = { [weak self] in self?.forecast.canShowNearby == true }
    forecast.onRevoke = { [weak self] in
      self?.lockPresenter.removeWeather()
    }
    forecast.onUpdate = { [weak self] text, status in
      self?.preferences.island.weatherStatus = status
      self?.islandRender.weather = text
      self?.renderSelectedSurface()
    }
    lockPresenter.options = { [weak self] in self?.islandOptions ?? .init() }
    lockPresenter.capture = { [weak self] in self?.makeLockSummary() }
    lockPresenter.onStatus = { [weak self] message in self?.preferences.island.lockStatus = message
    }
    lockPresenter.onLockChanged = { [weak self] locked in self?.updateLock(locked) }
    lockPresenter.onPresentationChanged = { [weak self] active in self?.monitorLock(active) }
    lockPresenter.onControl = { [weak self] request in
      await self?.handleLockControl(request) ?? false
    }
    lockPresenter.onPreviewChanged = { [weak self] in self?.renderSelectedSurface() }
    lockPresenter.onTransition = { [weak self] cue in self?.handleLockTransition(cue) }
    preferences.island.onPreviewLockSound = { [weak self] cue in
      guard let self, self.liveSourcesEnabled, !self.isScreenLocked else { return }
      self.chimePlayer.stop()
      self.lockAudio.play(cue)
    }
    if liveSourcesEnabled { lockPresenter.start() }
    preferences.island.onPreviewLock = { [weak self] in self?.previewLock() }
    configureSystemSources()
    displayLifecycleObserver.start()
    workspaceApplicationObserver.start()
    calendarStoreObserver = NotificationCenter.default.addObserver(
      forName: .EKEventStoreChanged,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.isSurfaceAvailable, !self.isScreenLocked,
          self.calendarPreferences.isEnabled
        else {
          return
        }
        self.calendarSessionCoordinator.refresh(storeChanged: true)
      }
    }
    calendarSessionCoordinator.onAgendaChange = { [weak self] in
      guard let self else { return }
      self.updateLinkedMeetings()
      self.renderSelectedSurface()
    }
    calendarSessionCoordinator.onReturnToPriority = { [weak self] id in
      self?.returnAfterMeeting(to: id)
    }
    appModel.onSelectPriority = { [weak self] in
      self?.cancelPendingMeetingReturns()
    }
    appModel.onUnlinkMeeting = { [weak self] id in
      self?.calendarSessionCoordinator.unlinkMeeting(id)
    }
    preferences.onChange = { [weak self] in
      self?.applyPreferences()
    }
    mediaPreferences.onChange = { [weak self] in
      self?.applyMediaPreferences()
    }
    calendarPreferences.onChange = { [weak self] in
      self?.applyCalendarPreferences()
    }
    calendarSessionCoordinator.bindPriorities(to: appModel)
    appModel.onStateChange = { [weak self] state in
      self?.update(state)
    }
    appModel.onShowPriorities = { [weak self] in self?.showPriorities() }
    update(appModel.state)
    applyMediaPreferences()
    applyCalendarPreferences()
    applyUITestSurfaceLevel()
    let environment = ProcessInfo.processInfo.environment
    let isolated = environment["KEEP3_UI_TEST_STATE_PATH"] != nil
    let testing = !isolated && environment["XCTestConfigurationFilePath"] != nil
    let opensForTest = isolated && environment["KEEP3_UI_TEST_NORMAL_LAUNCH"] != "true"
    let firstCard = preferences.shouldOpenFirstCard(
      isNewDocument: appModel.isNewDocument, backgroundLaunch: backgroundLaunch || testing)
    let needsRecovery = !backgroundLaunch && !testing && appModel.persistenceMessage != nil
    if firstCard && !needsRecovery && (liveSourcesEnabled || isolated) {
      preferences.offersGestureTour = true
    }
    if firstCard || needsRecovery || opensForTest {
      editorWindowController.showEditor(activate: false)
    }
  }

  static func isBackgroundLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event else { return false }
    let reason = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
    return [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem].contains {
      event.paramDescriptor(forKeyword: $0) != nil || reason == $0
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    appModel.retrySave()
    guard appModel.hasPendingInput || appModel.hasUnsavedState else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "有未保存的更改"
    alert.addButton(withTitle: "继续编辑")
    alert.addButton(withTitle: "放弃并退出").hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
    if let item = appModel.state.items.first(where: { appModel.unsavedCards[$0.id] != nil }) {
      appModel.selectItem(id: item.id)
    }
    openCards()
    return .terminateCancel
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    guard calendarPreferences.isEnabled, isSurfaceAvailable, !isScreenLocked else { return }
    if calendarState.hasReadableContent {
      calendarSessionCoordinator.validateAccess()
    } else if [.denied, .needsPermission, .restricted].contains(calendarState),
      calendarSessionCoordinator.isAuthorized
    {
      calendarSessionCoordinator.refresh()
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(
    _ sender: NSApplication
  ) -> Bool {
    false
  }

  func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    launchAtLoginController.refresh()
    guard !topSurfaceController.isKeyboardNavigationActive else {
      return true
    }
    editorWindowController.showEditor()
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    preferences.island.onChange = nil
    preferences.island.menuBar.stop()
    calendarOpenTask?.cancel()
    preferences.island.onPreview = nil
    preferences.island.onPreviewDevice = nil
    preferences.island.onPreviewChime = nil
    preferences.island.onRetryWeather = nil
    chimePlayer.stop()
    preferences.island.onPreviewLock = nil
    preferences.island.onPreviewLockSound = nil
    lockAudio.stop()
    lockPresenter.stop()
    cancelIslandInteractions()
    displayLifecycleObserver.stop()
    workspaceApplicationObserver.stop()
    mediaApplicationLifecycleTask?.cancel()
    mediaApplicationLifecycleTask = nil
    if let calendarStoreObserver {
      NotificationCenter.default.removeObserver(calendarStoreObserver)
      self.calendarStoreObserver = nil
    }
    calendarSessionCoordinator.invalidateAndClear()
    stopMediaSubscription()
    surfaceNavigationCoordinator.setSurfaceAvailable(false)
    surfaceModeCoordinator.setSurfaceAvailable(false)
    interactionModel.suspend()
    rotationCoordinator.setSurfaceAvailable(false)
    topSurfaceController.remove()
  }

  private func update(_ state: Keep3State) {
    if Set(self.state.items.map(\.id)) != Set(state.items.map(\.id)) {
      // An archive or undo changes the first card implicitly, without a new selection.
      timeline.cancelDeferredMeeting()
    } else if self.state.currentFocusID != nil, self.state.currentFocusID != state.currentFocusID {
      cancelPendingMeetingReturns()
    }
    self.state = state
    guard isSurfaceAvailable else {
      return
    }
    resetSurfaceToCurrentFocus()
  }

  private func resetSurfaceToCurrentFocus() {
    interactionModel.setExpansionTrigger(preferences.expansionTrigger)
    surfaceModeCoordinator.updateDesignatedFocusID(state.currentFocusID)
    let itemIDs = state.items.map(\.id)
    surfaceNavigationCoordinator.setAvailability(
      !itemIDs.isEmpty,
      for: .priorities
    )
    interactionModel.update(
      itemIDs: itemIDs,
      currentFocusID: state.currentFocusID
    )
    let navigation = surfaceNavigationCoordinator.state
    interactionModel.synchronizeUnifiedExpansion(
      navigation.selectedComponent == .priorities
        && navigation.level == .expanded
    )
    rotationCoordinator.setFocusInteractionPaused(
      navigation.selectedComponent == .priorities
        && navigation.level == .expanded
    )
    rotationCoordinator.setRotationEnabled(
      preferences.isAutomaticRotationEnabled && !prioritizesWork
    )
    rotationCoordinator.update(
      itemIDs: itemIDs,
      currentFocusID: state.currentFocusID,
      durations: preferences.rotationDurations
    )
  }

  private func applyPreferences() {
    surfaceNavigationCoordinator.setShowsFocusTitle(preferences.showsFocusTitle)
    guard isSurfaceAvailable else {
      return
    }
    resetSurfaceToCurrentFocus()
  }

  private func applyMediaPreferences() {
    if !mediaPreferences.focusesBrowserPlaybackTab { browserFocusTask?.cancel() }
    if let subscribedMediaSource, subscribedMediaSource != mediaPreferences.playbackSource {
      lockPresenter.updatePlayback(nil)
      stopMediaSubscription()
    }
    if !mediaPreferences.isMediaFirstEnabled
      || lockMediaSource.map({
        mediaPreferences.sourcePolicy.suppressedBundleIdentifiers.contains($0.bundleID)
      }) == true
    {
      lockPresenter.updatePlayback(nil)
      if isScreenLocked, lockMediaSource != nil { stopMediaSubscription() }
    } else if isScreenLocked, lockMediaSnapshot != nil {
      updateLockPlayback(lockMediaSnapshot)
    }
    updatePlayerCatalog()
    surfaceModeCoordinator.updateMediaPolicy(mediaPreferences.sourcePolicy)
    surfaceModeCoordinator.updateMediaAppearance(mediaPreferences.appearance)
    mediaSurfaceInteractionModel.updatePreferences(
      isQuickPeekEnabled: mediaPreferences.isQuickPeekEnabled,
      quickPeekDuration: mediaPreferences.quickPeekDuration
    )

    if mediaPreferences.isMediaFirstEnabled {
      if activeMediaEpoch == nil, !isMediaSubscriptionStarting {
        startMediaSubscription()
      }
    } else if activeMediaEpoch != nil || isMediaSubscriptionStarting {
      stopMediaSubscription()
    }
    updateMediaInterruptions()
    updateMediaPauseTimer()
  }

  private var allowsMediaInterruptions: Bool {
    liveSourcesEnabled && isSurfaceAvailable && !isScreenLocked
      && mediaPreferences.isMediaFirstEnabled && mediaPreferences.pausesForOtherAudio
  }

  private func pauseForInterruption(_ player: MediaInterruptionCoordinator.Player) {
    mediaInterruptionTask?.cancel()
    mediaInterruptionTask = Task { @MainActor [weak self] in
      guard let self, self.canPause(player) else { return }
      if self.currentMediaSnapshot?.session.sessionID == player.target.sessionID,
        await self.mediaAdapter.pauseForInterruption(player.target)
      {
        return
      }
      if self.canPause(player), let owner = self.currentMediaSnapshot,
        let request = player.pauseAfterHandoff(
          to: owner, source: self.mediaPreferences.playbackSource)
      {
        let result = await self.mediaAdapter.sendPlayerCommand(request)
        // A rejected or timed-out request may already have reached the
        // player. Only try the menu if no native command was sent.
        if result != .unavailable { return }
      }
      guard self.canPause(player) else { return }
      if !(await PlayerPlaybackMenu.pause(player)), !Task.isCancelled {
        self.mediaInterruptions.pauseFailed(for: player)
      }
    }
  }

  private func canPause(_ player: MediaInterruptionCoordinator.Player) -> Bool {
    guard !Task.isCancelled, allowsMediaInterruptions, activeMediaEpoch == player.epoch,
      !mediaPreferences.suppressedBundleIdentifiers.contains(player.bundleID),
      let current = currentMediaSnapshot, current.playbackState == .playing
    else { return false }
    return current.session.sourceBundleIdentifier != player.bundleID
      || MediaInterruptionCoordinator.Player(current) == player
  }

  private func stopMediaInterruptions() {
    mediaInterruptionTask?.cancel()
    mediaInterruptionTask = nil
    mediaInterruptions.stop()
  }

  private func updateMediaInterruptions() {
    guard allowsMediaInterruptions, let snapshot = currentMediaSnapshot,
      snapshot.subscriptionEpoch == activeMediaEpoch, snapshot.playbackState == .playing,
      mediaPreferences.sourcePolicy.allows(snapshot.session, frontmostBundleIdentifier: nil)
    else {
      stopMediaInterruptions()
      return
    }
    mediaInterruptions.update(snapshot, policy: mediaPreferences.sourcePolicy)
  }

  private func updateMediaPauseTimer() {
    let canRetire =
      isSurfaceAvailable && !isScreenLocked
      && !topSurfaceController.isKeyboardNavigationActive
    mediaPauseTimer.update(
      payload: canRetire ? sourceMediaPayload : nil,
      timeout: mediaPreferences.pauseTimeout, navigation: surfaceNavigationCoordinator.state,
      pinned: islandOptions.pinRestingChoice
    ) { [weak self] sessionID in
      guard let self, self.isSurfaceAvailable, !self.isScreenLocked,
        !self.topSurfaceController.isKeyboardNavigationActive,
        self.sourceMediaPayload?.sessionID == sessionID,
        self.sourceMediaPayload?.playbackState == .paused
      else { return }
      let active = self.compactCalendarState.events.contains {
        $0.isActive(at: .now, options: self.islandOptions)
      }
      self.surfaceNavigationCoordinator.retirePausedMedia(
        sessionID, options: self.islandOptions, calendarActive: active)
    }
  }

  private func applyCalendarPreferences() {
    calendarSessionCoordinator.setPolicy(CalendarReadPolicy(options: islandOptions))
    calendarSessionCoordinator.setEnabled(calendarPreferences.isEnabled)
  }

  private func handleFrontmostApplicationChange(
    _ bundleIdentifier: String?
  ) {
    refreshIslandVisibility()
    if calendarPreferences.isEnabled, isSurfaceAvailable, !isScreenLocked,
      calendarState.hasReadableContent, !calendarSessionCoordinator.isAuthorized
    {
      calendarSessionCoordinator.invalidateAndClear()
      calendarSessionCoordinator.refresh()
    }
    if liveSourcesEnabled, islandOptions.replaceSystemHUD, isSurfaceAvailable, !isScreenLocked {
      systemMonitor.update(preferences.island.options)
    }
    surfaceModeCoordinator.updateFrontmostBundleIdentifier(bundleIdentifier)
    if mediaPreferences.hidesFrontmostSource { updatePlayerCatalog() }
    refreshMediaWorkspaceContext()
  }

  private func refreshMediaWorkspaceContext() {
    guard isSurfaceAvailable, !isScreenLocked,
      mediaPreferences.isMediaFirstEnabled
    else {
      return
    }
    Task { [weak self, mediaAdapter] in
      await mediaAdapter.refreshWorkspaceContext()
      self?.playerBrowser.refresh()
    }
  }

  private func handleApplicationLifecycleChange() {
    guard isSurfaceAvailable, !isScreenLocked,
      mediaPreferences.isMediaFirstEnabled
    else {
      return
    }
    mediaApplicationLifecycleTask?.cancel()
    mediaApplicationLifecycleTask = Task { @MainActor [weak self] in
      guard let self else {
        return
      }
      await mediaAdapter.refreshWorkspaceContext()
      updatePlayerCatalog()
      for delay in [
        Duration.milliseconds(500),
        .seconds(2),
        .seconds(4),
      ] {
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, isSurfaceAvailable,
          mediaPreferences.isMediaFirstEnabled
        else {
          return
        }
        await mediaAdapter.refreshWorkspaceContext()
        playerBrowser.refresh()
      }
    }
  }

  private func handleDisplayLifecycleEvent(_ event: DisplayLifecycleEvent) {
    // Lock widgets have a separate presentation group. A Space change alone
    // must not tear it down while the lock screen is settling.
    if event == .activeSpaceChanged && isScreenLocked { return }
    // A Space transition is part of normal unlocking. Only a physical display
    // change should interrupt the already noninteractive exit of the lock group.
    if event == .displayConfigurationChanged && !isScreenLocked {
      lockPresenter.refreshDisplays()
    }
    if event == .activeSpaceChanged || event == .displayConfigurationChanged {
      if liveSourcesEnabled { preferences.island.menuBar.layoutChanged() }
      refreshIslandVisibility()
    }
    displayLifecycleCoordinator.handle(event)
  }

  private func refreshSurface() {
    if isScreenLocked {
      lockPresenter.refreshDisplays()
      return
    }
    guard isSurfaceAvailable else { return }
    // A screen or Space change need not produce a media/calendar revision.
    // Rebuild the display targets directly, without resetting rotation or choice.
    surfaceGestureRecognizer.cancel()
    timeline.cancelHover()
    topSurfaceController.purgeSnapshots()
    renderSelectedSurface()
  }

  private func deactivateSurface() {
    lockPresenter.setDisplayAvailable(false)
    guard isSurfaceAvailable else {
      return
    }
    isSurfaceAvailable = false
    cancelIslandInteractions()
    surfaceNavigationCoordinator.setSurfaceAvailable(false)
    surfaceModeCoordinator.setSurfaceAvailable(false)
    calendarSessionCoordinator.invalidateAndClear()
    surfaceGestureRecognizer.cancel()
    interactionModel.suspend()
    rotationCoordinator.setSurfaceAvailable(false)
    stopMediaSubscription()
    topSurfaceController.remove()
  }

  private func activateSurface() {
    lockPresenter.setDisplayAvailable(true)
    guard !isScreenLocked, !isSurfaceAvailable else {
      return
    }
    isSurfaceAvailable = true
    configureSystemSources()
    resetSurfaceToCurrentFocus()
    surfaceNavigationCoordinator.setSurfaceAvailable(true)
    surfaceModeCoordinator.setSurfaceAvailable(true)
    surfaceNavigationCoordinator.reconcileAfterAvailability()
    surfaceModeCoordinator.reconcileAfterAvailability()
    rotationCoordinator.setSurfaceAvailable(true)
    if calendarPreferences.isEnabled && !isScreenLocked {
      calendarSessionCoordinator.refresh()
    }
    if mediaPreferences.isMediaFirstEnabled {
      startMediaSubscription()
    }
  }

  private func showRotatedItem(_ itemID: UUID?) {
    interactionModel.showRotatedItem(itemID)
  }

  private func handleFocusInteraction(
    _ intent: TopSurfaceInteractionIntent
  ) {
    surfaceModeCoordinator.handleInteraction(intent)
  }

  private func handleSourcePresentation(
    _ presentation: TopSurfacePresentation
  ) {
    defer { updateMediaPauseTimer() }
    switch presentation {
    case .hidden:
      presentPriorities(nil)
    case .focus(let payload):
      presentPriorities(payload)
    case .media(let payload):
      let isNewSession = sourceMediaPayload?.sessionID != payload.sessionID
      let didStartPlaying =
        payload.playbackState == .playing
        && sourceMediaPayload?.playbackState != .playing
      sourceFocusPayload =
        surfaceModeCoordinator.currentFocusPayload ?? sourceFocusPayload
      sourceMediaPayload = payload
      if isNewSession {
        selectedMediaPage = nil
        surfaceNavigationCoordinator.beginMediaSession(
          payload.sessionID,
          automaticallySelect: payload.playbackState == .playing && acceptsAutomaticMedia
        )
      } else {
        surfaceNavigationCoordinator.beginMediaSession(
          payload.sessionID,
          automaticallySelect: didStartPlaying && acceptsAutomaticMedia
        )
        renderSelectedSurface()
      }
      if isNewSession || didStartPlaying || payload.playbackState == .paused {
        reconcileRestingSelection()
      }
    case .calendar:
      break
    }
  }

  private func presentPriorities(_ payload: FocusSurfacePayload?) {
    let previousSessionID = sourceMediaPayload?.sessionID
    sourceFocusPayload = payload
    sourceMediaPayload = nil
    if let previousSessionID {
      surfaceNavigationCoordinator.endMediaSession(previousSessionID)
    } else {
      renderSelectedSurface()
    }
  }

  private func handleSourceFocusPayload(_ payload: FocusSurfacePayload) {
    sourceFocusPayload = payload
    guard sourceMediaPayload != nil,
      surfaceNavigationCoordinator.state.selectedComponent == .priorities
    else {
      return
    }
    renderSelectedSurface()
  }

  private func handleCalendarState(_ state: CalendarSessionState) {
    if state == .denied || state == .restricted || state == .needsPermission {
      lockPresenter.removeCalendar()
    }
    let prior = calendarState.events.first?.occurrence
    calendarState = state
    calendarRevision &+= 1
    updateLinkedMeetings()
    if let event = timeline.notice?.calendarEvent,
      !calendarSessionCoordinator.alertEvents.contains(where: {
        $0.occurrence == event.occurrence && $0.title == event.title
      })
    {
      timeline.clear(notify: false)
    }
    if prior != state.events.first?.occurrence {
      surfaceNavigationCoordinator.invalidateDismissal(of: .calendar)
    }
    if !state.isComponentAvailable || !calendarSessionCoordinator.isAuthorized {
      cancelMeetingReturn()
      topSurfaceController.purgeSnapshots()
      if timeline.notice?.isCalendar == true { timeline.clear(notify: false) }
      if selectedMediaPage == .pair { selectedMediaPage = nil }
      if expandedChoice == .pair || expandedChoice == .calendar { expandedChoice = nil }
    }
    let availabilityChanged =
      surfaceNavigationCoordinator.isAvailable(.calendar)
      != state.isComponentAvailable
    surfaceNavigationCoordinator.setAvailability(
      state.isComponentAvailable,
      for: .calendar
    )
    if !availabilityChanged { renderSelectedSurface() }
    updateCalendarActivity()
    reconcileRestingSelection()
  }

  private func handleNavigationState(_ state: SurfaceNavigationState) {
    updateMediaPauseTimer()
    if state.selectedComponent != .media { selectedMediaPage = nil }
    if state.level != .expanded
      || (expandedChoice != .applications && expandedChoice?.owner != state.selectedComponent)
    {
      expandedChoice = nil
    }
    if state.level == .expanded { timeline.cancelHover() }
    if state.transitionCause == .gesture && state.selectedComponent != .calendar {
      cancelPendingMeetingReturns()
    }
    appModel.surfaceSelected(state.selectedComponent)
    if state.selectedComponent == .priorities, state.transitionCause == .gesture,
      state.level != .expanded, state.availableComponents.contains(.priorities)
    {
      preferences.setShowsFocusTitle(state.level == .compact)
    }
    let isFocusExpanded =
      state.selectedComponent == .priorities
      && state.level == .expanded
    if state.selectedComponent == .priorities {
      interactionModel.synchronizeUnifiedExpansion(
        state.level == .expanded
      )
    } else {
      interactionModel.synchronizeToCurrentFocusWithoutPresentation()
    }
    rotationCoordinator.setFocusInteractionPaused(isFocusExpanded)
    handleMediaOwnershipChange(
      state.isPresented
        && state.selectedComponent == .media
        && sourceMediaPayload != nil
    )
    renderSelectedSurface()
    applyFocusSelectionIfReady()
  }

  private func renderSelectedSurface() {
    // AppKit can reconcile a tracking area synchronously during a frame update.
    guard !isRenderingSurface else {
      needsRender = true
      return
    }
    isRenderingSurface = true
    defer {
      isRenderingSurface = false
      synchronizeSurfaceGestureContext()
      if needsRender {
        needsRender = false
        Task { @MainActor [weak self] in self?.renderSelectedSurface() }
      }
    }
    if calendarState.hasReadableContent { calendarSessionCoordinator.validateAccess() }
    let navigation = surfaceNavigationCoordinator.state
    playerBrowser.setExpanded(
      navigation.isPresented && navigation.selectedComponent == .media
        && navigation.effectiveLevel == .expanded && expandedChoice != .applications
        && !isScreenLocked && !lockPresenter.isPreviewing && isSurfaceAvailable)
    if !playerBrowser.select(expandedChoice?.otherPlayerID) {
      // The player exited, was hidden, or became the actual Now Playing owner.
      expandedChoice = .player
    }
    calendarSessionCoordinator.presentAgenda(
      isSurfaceAvailable && !isScreenLocked && !lockPresenter.isPreviewing
        && navigation.isPresented && navigation.selectedComponent == .calendar
        && navigation.effectiveLevel == .expanded && timeline.notice == nil
        && expandedChoice != .applications,
      showMonth: islandOptions.showMonth)
    guard isSurfaceAvailable, !isScreenLocked, !lockPresenter.isPreviewing, navigation.isPresented
    else {
      spectrum.stop()
      topSurfaceController.remove()
      return
    }

    islandRender.canPair = expandedChoices.contains(.pair)
    if timeline.notice == nil {
      deviceExample = nil
      exampleFinish = nil
    }
    if let notice = timeline.notice, !topSurfaceController.isKeyboardNavigationActive {
      showIsland(.notice(notice))
      return
    }
    let level = navigation.effectiveLevel
    let expansionReason: SurfaceExpansionReason =
      navigation.isHoverPreviewed ? .hover : level == .expanded ? .manual : .none
    switch navigation.selectedComponent {
    case .priorities:
      guard let sourceFocusPayload else {
        spectrum.stop()
        topSurfaceController.remove()
        return
      }
      renderFocus(
        FocusSurfacePayload(
          visibleItemID: sourceFocusPayload.visibleItemID,
          isExpanded: level == .expanded,
          level: level,
          revision: sourceFocusPayload.revision,
          expansionReason: expansionReason,
          isHovered: navigation.isHovering,
          navigationContext: navigation.navigationContext
        )
      )
    case .media:
      guard let sourceMediaPayload else {
        spectrum.stop()
        topSurfaceController.remove()
        return
      }
      let media = MediaSurfacePayload(
        sessionID: sourceMediaPayload.sessionID,
        contentRevision: sourceMediaPayload.contentRevision,
        artworkRevision: sourceMediaPayload.artworkRevision,
        isExpanded: level == .expanded,
        level: level,
        areControlsEnabled: sourceMediaPayload.areControlsEnabled,
        session: sourceMediaPayload.session,
        playbackState: sourceMediaPayload.playbackState,
        capabilityRevision: sourceMediaPayload.capabilityRevision,
        expansionReason: expansionReason,
        appearance: sourceMediaPayload.appearance,
        trackChangeDirection: sourceMediaPayload.trackChangeDirection,
        trackPeek: sourceMediaPayload.trackPeek,
        isHovered: navigation.isHovering,
        navigationContext: navigation.navigationContext,
        playerSelection: playerBrowser.selection
      )
      if level == .expanded, currentExpandedChoice == .pair {
        // Once both panes are on screen, transport changes belong inside the
        // player. Don't re-evaluate automatic pairing underneath the pointer.
        expandedChoice = .pair
        let calendar = CalendarSurfacePayload(
          state: calendarState, level: .expanded,
          revision: calendarRevision, isHovered: navigation.isHovering,
          navigationContext: navigation.navigationContext)
        showIsland(.pair(media, calendar))
      } else {
        showIsland(.media(media))
      }
    case .calendar:
      let calendar = CalendarSurfacePayload(
        state: level == .expanded ? calendarState : compactCalendarState,
        level: level,
        revision: calendarRevision,
        isHovered: navigation.isHovering,
        navigationContext: navigation.navigationContext,
        agenda: level == .expanded ? calendarSessionCoordinator.agenda : .init()
      )
      showIsland(.calendar(calendar))
    }
  }

  private func synchronizeSurfaceGestureContext() {
    let navigation = surfaceNavigationCoordinator.state
    guard navigation.isPresented, timeline.notice == nil, !isScreenLocked,
      let interactionFrame = topSurfaceController.visibleScrollFrameInScreen
    else {
      surfaceGestureRecognizer.updateContext(nil)
      topSurfaceController.showTravel(.zero)
      return
    }
    let supported = displayedMediaCapabilities
    let canCycle = expandedChoices.count > 1
    let permits = Set(
      SurfaceGestureIntent.allCases.filter { intent in
        if expandedChoice == .applications && (intent == .previousItem || intent == .nextItem) {
          return true
        }
        if (intent == .previousItem || intent == .nextItem) && state.items.count < 2 {
          return false
        }
        return islandOptions.permits(
          intent, level: navigation.level,
          canCycle: canCycle, capabilities: supported,
          canRestore: surfaceNavigationCoordinator.canRestoreActivity)
      })
    surfaceGestureRecognizer.updateContext(
      SurfaceGestureContext(
        component: navigation.selectedComponent,
        level: navigation.level,
        generation: navigation.generation,
        mediaSessionID:
          navigation.selectedComponent == .media
          ? playerBrowser.selection?.displayed.session.sessionID ?? sourceMediaPayload?.sessionID
          : nil,
        interactionFrameInScreen: interactionFrame,
        permitted: permits, swipeUpCloses: true, applications: expandedChoice == .applications
      )
    )
    topSurfaceController.showTravel(surfaceGestureRecognizer.travel)
  }

  private func renderFocus(_ payload: FocusSurfacePayload) {
    guard let id = payload.visibleItemID,
      let position = state.items.firstIndex(where: { $0.id == id })
    else {
      spectrum.stop()
      topSurfaceController.remove()
      return
    }

    var content = TopSurfaceContent(
      item: state.items[position],
      position: position + 1,
      itemCount: state.items.count,
      isCurrentFocus: id == state.currentFocusID,
      presentation: payload,
      scene: appModel.scenes[id],
      appearance: SurfaceAppearance(
        backgroundOpacity: preferences.backgroundOpacity,
        itemSwitchEffect: preferences.itemSwitchEffect
      )
    )
    if payload.isExpanded, calendarSessionCoordinator.isAuthorized {
      content.linkedMeeting = appModel.calendarMeetings.first { $0.priority == id && $0.end > .now }
    }
    showIsland(.focus(content), contentClass: content.expandedContentClass)
  }

  private var surfaceActions: TopSurfaceActions {
    TopSurfaceActions(
      supportsPlayerSpace: liveSourcesEnabled,
      onHoverChanged: { [weak self] isInside in
        self?.pointerChanged(isInside)
      },
      onScroll: { [weak self] event in
        self?.handleSurfaceScroll(event)
      },
      onActivateSurface: { [weak self] in
        guard let self else { return }
        if NSWorkspace.shared.isVoiceOverEnabled || NSApp.currentEvent?.type == .keyDown {
          self.activateSurfaceForKeyboardNavigation()
        } else {
          self.openFromTopEdge()
        }
      },
      onRequestKeyboardNavigation: { [weak self] in
        self?.activateSurfaceForKeyboardNavigation()
      },
      onSurfaceNavigation: { [weak self] intent in
        self?.applyNavigation(intent)
      },
      onDismiss: { [weak self] in
        self?.dismissSurfaceNavigation()
      },
      onBrowse: { [weak self] direction in
        self?.cancelPendingMeetingReturns()
        self?.interactionModel.browse(direction)
      },
      onOpenItem: { [weak self] in
        guard let self else {
          return
        }
        self.topSurfaceController
          .performActionWithoutRestoringPreviousApplication {
            self.interactionModel.activateVisibleItem()
          }
      },
      onOpenKeep3: { [weak self] in
        guard let self else {
          return
        }
        self.topSurfaceController
          .performActionWithoutRestoringPreviousApplication {
            self.editorWindowController.showEditor()
          }
      },
      onHideTitle: { [weak self] in
        self?.preferences.setShowsFocusTitle(false)
        self?.dismissSurfaceNavigation()
      },
      onMediaAction: { [weak self] action in
        self?.handleMediaAction(action)
      },
      onCardAction: { [weak self] card, action in
        self?.handleMediaAction(action, from: card)
      },
      onProgressCommand: { [weak self] identity, action, willSend in
        guard let self, let current = self.availableMediaSnapshot, identity.matches(current)
        else { return false }
        return await self.mediaCommandCoordinator.perform(
          action, willSend: willSend,
          revalidate: { self.availableMediaSnapshot.map { identity.matches($0) } == true })
      },
      onCycle: { [weak self] in self?.cycleExpanded(.next) },
      onApplicationPage: { [weak self] direction in
        self?.topSurfaceController.pageApplications(direction)
      },
      onOpenApplication: { [weak self] icon in self?.openApplication(icon) },
      onTopEdge: { [weak self] in self?.openFromTopEdge() },
      onSelectExpanded: { [weak self] choice in self?.selectExpanded(choice) },
      onOpenCalendar: { [weak self] event in self?.openCalendar(event, join: false) },
      onJoinMeeting: { [weak self] event in self?.openCalendar(event, join: true) },
      onCalendarAgenda: { [weak self] action in
        guard let self, self.isSurfaceAvailable, !self.isScreenLocked else { return }
        if case .dismissReminder(let event) = action {
          guard self.timeline.notice?.calendarEvent == event else { return }
          self.timeline.clear(notify: false)
        }
        self.calendarSessionCoordinator.handle(action)
        if case .dismissReminder = action { self.reconcilePointerAfterNotice() }
      },
      onOpenNotice: { [weak self] in self?.openCurrentNotice() },
      onLeftHover: { [weak self] inside in self?.leftWingChanged(inside) },
      onChangeVolume: { [weak self] value in self?.systemMonitor.setVolume(value) },
      onInteractionScreenChanged: { [weak self] in
        self?.surfaceGestureRecognizer.cancel()
        self?.timeline.cancelHover()
        self?.renderSelectedSurface()
      },
      onInteractionScreenLost: { [weak self] in
        guard let self else { return }
        self.hoverExit?.cancel()
        self.hoveredWing = false
        self.topEdgeDeadline = .now
        self.surfaceGestureRecognizer.cancel()
        self.timeline.cancelHover()
        self.surfaceNavigationCoordinator.endDisplayInteraction()
      }
    )
  }

  private func dismissSurfaceNavigation(fromSwipe: Bool = false) {
    timeline.clear(notify: false)
    surfaceNavigationCoordinator.dismissExpansion(fromSwipe: fromSwipe)
    topSurfaceController.endKeyboardNavigation()
    applyFocusSelectionIfReady()
    // While the panel owned the keyboard a hardware-level surface kept its
    // compact hit region. Return the space to the menu bar when dismissing.
    if surfaceNavigationCoordinator.state.effectiveLevel == .hardware { renderSelectedSurface() }
  }

  private func showPriorities() {
    guard !state.items.isEmpty else { return }
    surfaceNavigationCoordinator.returnToPriorities()
    topSurfaceController.endKeyboardNavigation()
  }

  private func activateSurfaceForKeyboardNavigation() {
    timeline.clear(notify: false)
    surfaceNavigationCoordinator.expand(cause: .keyboard, preferMonth: prefersMonthOnExpansion)
    topSurfaceController.beginKeyboardNavigation()
  }

  private func handlePendingMediaActionChange(
    _ action: MediaSurfaceAction?
  ) {
    if action != nil {
      mediaSurfaceInteractionModel.reset()
    }
    surfaceModeCoordinator.setMediaControlsEnabled(action == nil)
    surfaceModeCoordinator.updateMediaTrackChangeDirection(nil)
  }

  private func handleMediaOwnershipChange(_ ownsSurface: Bool) {
    rotationCoordinator.setMediaSurfacePresented(ownsSurface)
    guard isMediaOwningSurface != ownsSurface else {
      return
    }
    isMediaOwningSurface = ownsSurface
    if ownsSurface {
      if let currentMediaSnapshot {
        mediaCommandCoordinator.updateContext(
          snapshot: currentMediaSnapshot,
          isMediaActive: true
        )
      }
    } else {
      interactionModel.synchronizeToCurrentFocusWithoutPresentation()
      mediaSurfaceInteractionModel.reset()
      mediaCommandCoordinator.updateContext(
        snapshot: currentMediaSnapshot,
        isMediaActive: false
      )
    }
  }

  private var prefersMonthOnExpansion: Bool {
    islandOptions.showMonth && (calendarState.hasReadableContent || calendarState == .loading)
      && calendarSessionCoordinator.isAuthorized
  }

  private func applyNavigation(_ intent: SurfaceGestureIntent) {
    // Keyboard Down and VoiceOver's next-component action must also reach
    // the individual players when swipe gestures are turned off.
    if playerBrowser.selection != nil, intent == .nextComponent || intent == .advanceDepth,
      let next = currentExpandedChoice.neighbour(.next, in: expandedChoices)
    {
      selectExpanded(next)
      return
    }
    surfaceNavigationCoordinator.apply(
      intent, preferMonth: intent == .advanceDepth && prefersMonthOnExpansion)
  }

  private func handleSurfaceScroll(_ event: SurfaceScrollEvent) {
    guard timeline.notice == nil, isSurfaceAvailable, !isScreenLocked else { return }
    if event.physicalPhase == .began {
      timeline.cancelHover()
      synchronizeSurfaceGestureContext()
    }
    let recognition = surfaceGestureRecognizer.recognize(event)
    if event.source == .trackpad {
      topSurfaceController.showTravel(surfaceGestureRecognizer.travel)
    }
    if let feedbackIntent = recognition.feedbackIntent, event.source == .trackpad,
      shouldGiveFeedback()
    {
      performSurfaceGestureFeedback(for: feedbackIntent)
    }
    guard let intent = recognition.committedIntent else {
      return
    }
    if expandedChoice == .applications {
      switch intent {
      case .previousItem, .nextItem:
        topSurfaceController.pageApplications(intent == .previousItem ? .previous : .next)
      case .previousComponent, .nextComponent:
        cycleExpanded(intent == .previousComponent ? .previous : .next)
      case .retreatDepth: dismissSurfaceNavigation(fromSwipe: true)
      default: break
      }
      return
    }
    if event.source == .trackpad {
      switch intent {
      case .previousComponent, .nextComponent:
        cycleExpanded(intent == .previousComponent ? .previous : .next)
        return
      case .advanceDepth:
        if islandOptions.swipeToDismiss && surfaceNavigationCoordinator.restoreActivity() { return }
        guard islandOptions.swipeToToggle else { return }
      case .retreatDepth:
        if surfaceNavigationCoordinator.state.level == .compact {
          surfaceNavigationCoordinator.dismissActivity()
          return
        }
        if surfaceNavigationCoordinator.state.level == .expanded {
          dismissSurfaceNavigation(fromSwipe: true)
          return
        }
      default: break
      }
    }
    switch intent {
    case .previousItem:
      cancelPendingMeetingReturns()
      interactionModel.browse(.previous)
    case .nextItem:
      cancelPendingMeetingReturns()
      interactionModel.browse(.next)
    case .previousTrack:
      handleMediaAction(.previous)
    case .nextTrack:
      handleMediaAction(.next)
    case .advanceDepth, .retreatDepth, .previousComponent, .nextComponent:
      applyNavigation(intent)
    }
  }

  private func performSurfaceGestureFeedback(
    for intent: SurfaceGestureIntent
  ) {
    switch intent {
    case .advanceDepth, .previousComponent, .nextComponent,
      .previousItem, .nextItem:
      surfaceHapticFeedback.performNavigationGesture()
    case .retreatDepth:
      let navigation = surfaceNavigationCoordinator.state
      guard navigation.level != .hardware || navigation.isHoverPreviewed else {
        return
      }
      surfaceHapticFeedback.performNavigationGesture()
    case .previousTrack:
      guard
        displayedMediaCapabilities.contains(.previous)
      else {
        return
      }
      surfaceHapticFeedback.performTrackGesture()
    case .nextTrack:
      guard
        displayedMediaCapabilities.contains(.next)
      else {
        return
      }
      surfaceHapticFeedback.performTrackGesture()
    }
  }

  private func updatePlayerCatalog() {
    let previous = playerBrowser.selection
    playerBrowser.update(
      currentMediaSnapshot, policy: mediaPreferences.sourcePolicy,
      frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    if previous != playerBrowser.selection { renderSelectedSurface() }
  }

  private var displayedMediaCapabilities: Set<MediaCapability> {
    guard sourceMediaPayload?.areControlsEnabled == true else { return [] }
    if let selection = playerBrowser.selection, selection.isBrowsing {
      return selection.isBusy ? [] : selection.controls
    }
    return sourceMediaPayload?.session?.capabilities ?? []
  }

  private var availableMediaSnapshot: MediaSessionSnapshot? {
    guard isSurfaceAvailable, !isScreenLocked, isMediaOwningSurface,
      playerBrowser.selection?.isBrowsing != true,
      let current = currentMediaSnapshot, current.subscriptionEpoch == activeMediaEpoch,
      sourceMediaPayload?.sessionID == current.session.sessionID,
      sourceMediaPayload?.contentRevision == current.contentRevision,
      sourceMediaPayload?.capabilityRevision == current.capabilityRevision,
      sourceMediaPayload?.areControlsEnabled == true
    else { return nil }
    return current
  }

  private func handleMediaAction(
    _ action: MediaSurfaceAction, from card: MediaSurfacePayload? = nil
  ) {
    guard isSurfaceAvailable, !isScreenLocked, isMediaOwningSurface,
      !lockPresenter.isPreviewing, timeline.notice == nil
    else { return }
    let alternate = playerBrowser.selection?.alternate
    if let card {
      guard let displayed = alternate ?? currentMediaSnapshot,
        card.matchesPlayer(displayed, browsing: alternate != nil)
      else { return }
    }
    if let alternate {
      guard alternate.subscriptionEpoch == activeMediaEpoch,
        let id = alternate.session.sourceBundleIdentifier,
        let pid = alternate.session.processIdentifier,
        let app = NSRunningApplication(processIdentifier: pid),
        !app.isTerminated, app.bundleIdentifier == id
      else { return }
      if case .openPlayer(let requested) = action, requested == id {
        topSurfaceController.performActionWithoutRestoringPreviousApplication {
          _ = app.activate(options: [])
        }
      } else if action == .hideSource {
        mediaPreferences.setSuppressed(id, isSuppressed: true)
      } else if case .copySource(let url) = action, alternate.session.publicShareURL == url {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
      } else {
        playerBrowser.perform(action)
      }
      return
    }
    guard let current = availableMediaSnapshot else { return }
    if case .openPlayer(let bundleIdentifier) = action {
      guard current.session.sourceBundleIdentifier == bundleIdentifier else { return }
      topSurfaceController
        .performActionWithoutRestoringPreviousApplication {
          openMediaSource(current, bundleIdentifier: bundleIdentifier)
        }
      return
    }
    if action == .hideSource {
      mediaPreferences.setSuppressed(
        currentMediaSnapshot?.session.sourceBundleIdentifier,
        isSuppressed: true
      )
      return
    }
    if case .copySource(let url) = action {
      guard current.session.publicShareURL == url else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects([url as NSURL])
      return
    }
    Task { @MainActor [weak self] in
      guard let self, !self.isScreenLocked, self.isMediaOwningSurface,
        self.playerBrowser.selection?.isBrowsing != true,
        self.activeMediaEpoch == current.subscriptionEpoch,
        self.currentMediaSnapshot?.session.sessionID == current.session.sessionID,
        self.currentMediaSnapshot?.contentRevision == current.contentRevision,
        self.currentMediaSnapshot?.capabilityRevision == current.capabilityRevision
      else { return }
      _ = await self.mediaCommandCoordinator.perform(
        action, revalidate: { self.availableMediaSnapshot != nil })
    }
  }

  private func openMediaSource(_ snapshot: MediaSessionSnapshot, bundleIdentifier: String) {
    browserFocusTask?.cancel()
    if bundleIdentifier == PlayingTabBridge.bundleIdentifier,
      snapshot.session.sourceBundleIdentifier == bundleIdentifier,
      mediaPreferences.focusesBrowserPlaybackTab, let companion = PlayingTabRegistration.local
    {
      if !companion.registered && liveSourcesEnabled { companion.restoreIfMoved() }
      if companion.registered { PlayingTabBridge.reveal() }
    }
    guard
      let request = BrowserPlaybackRequest(
        session: snapshot.session, enabled: mediaPreferences.focusesBrowserPlaybackTab)
    else {
      _ = mediaPlayerApplicationActivator.activate(bundleIdentifier: bundleIdentifier)
      return
    }
    let epoch = snapshot.subscriptionEpoch
    let revision = snapshot.contentRevision
    browserFocusTask = Task { @MainActor [weak self] in
      await BrowserPlaybackFocus.live.open(request) { [weak self] in
        guard let self, self.isSurfaceAvailable, !self.isScreenLocked,
          self.mediaPreferences.focusesBrowserPlaybackTab, self.activeMediaEpoch == epoch,
          self.currentMediaSnapshot?.contentRevision == revision,
          self.sourceMediaPayload?.session?.sourceBundleIdentifier == bundleIdentifier
        else { return false }
        return true
      } activate: { [weak self] in
        if let app = NSRunningApplication(processIdentifier: request.processID),
          app.bundleIdentifier == bundleIdentifier, !app.isTerminated, app.activate(options: [])
        {
          return
        }
        _ = self?.mediaPlayerApplicationActivator.activate(bundleIdentifier: bundleIdentifier)
      }
    }
  }

  private func startMediaSubscription() {
    guard isSurfaceAvailable, !isScreenLocked,
      mediaPreferences.isMediaFirstEnabled,
      activeMediaEpoch == nil,
      !isMediaSubscriptionStarting
    else {
      return
    }
    isMediaSubscriptionStarting = true
    let source = mediaPreferences.playbackSource
    subscribedMediaSource = source
    mediaLifecycleGeneration &+= 1
    let generation = mediaLifecycleGeneration
    mediaLifecycleQueue.enqueue { [weak self] in
      guard let self else {
        return
      }
      let epoch = await mediaSessionCoordinator.beginSubscription()
      guard generation == mediaLifecycleGeneration,
        activeMediaEpoch == nil
      else {
        return
      }
      isMediaSubscriptionStarting = false
      activeMediaEpoch = epoch
      surfaceModeCoordinator.beginMediaEpoch(epoch)
      await mediaAdapter.selectSource(source)
      let report = await mediaAdapter.start()
      guard generation == mediaLifecycleGeneration else {
        return
      }
      if report.status == .unavailable {
        stopMediaSubscription()
      }
    }
  }

  private func stopMediaSubscription() {
    playerBrowser.reset()
    stopMediaInterruptions()
    if lockMediaSource != nil { lockTransport.cancel() }
    browserFocusTask?.cancel()
    browserFocusTask = nil
    mediaPauseTimer.cancel()
    subscribedMediaSource = nil
    lockMediaSource = nil
    lockMediaSnapshot = nil
    mediaLifecycleGeneration &+= 1
    isMediaSubscriptionStarting = false
    mediaApplicationLifecycleTask?.cancel()
    mediaApplicationLifecycleTask = nil
    let epoch = activeMediaEpoch
    activeMediaEpoch = nil
    currentMediaSnapshot = nil
    mediaSurfaceInteractionModel.reset()
    mediaCommandCoordinator.cancel()
    if let epoch {
      surfaceModeCoordinator.endMediaEpoch(epoch)
    }
    mediaLifecycleQueue.enqueue { [mediaAdapter, mediaSessionCoordinator] in
      await mediaAdapter.stop()
      await mediaSessionCoordinator.endSubscription()
    }
  }

  private func receiveAdapterSnapshot(
    _ adapterSnapshot: MediaAdapterSnapshot?
  ) {
    guard let epoch = activeMediaEpoch else {
      return
    }
    if !isScreenLocked,
      adapterSnapshot?.session.sessionID == currentMediaSnapshot?.session.sessionID
    {
      playerBrowser.refresh()
    }
    Task { [mediaSessionCoordinator] in
      if let adapterSnapshot {
        await mediaSessionCoordinator.receive(
          MediaSessionSnapshot(
            session: adapterSnapshot.session,
            playbackState: adapterSnapshot.playbackState,
            subscriptionEpoch: epoch,
            capabilityRevision: adapterSnapshot.capabilityRevision,
            contentRevision: adapterSnapshot.contentRevision,
            artworkRevision: adapterSnapshot.artworkRevision,
            isSystemPlayer: adapterSnapshot.isSystemPlayer
          )
        )
      } else {
        await mediaSessionCoordinator.receiveUnavailable(epoch: epoch)
      }
    }
  }

  private func handleMediaSnapshot(_ snapshot: MediaSessionSnapshot?) {
    if isScreenLocked {
      guard isSurfaceAvailable, let lockMediaSource, lockMediaSource.epoch == activeMediaEpoch
      else { return }
      updateLockPlayback(snapshot)
      return
    }
    if let snapshot, snapshot.subscriptionEpoch != activeMediaEpoch { return }
    let previous = currentMediaSnapshot
    if previous?.session.sessionID != snapshot?.session.sessionID
      || previous?.contentRevision != snapshot?.contentRevision
    {
      browserFocusTask?.cancel()
      browserFocusTask = nil
    }
    let pending = mediaCommandCoordinator.pendingAction
    currentMediaSnapshot = snapshot
    playerBrowser.update(
      snapshot, policy: mediaPreferences.sourcePolicy,
      frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    updateMediaInterruptions()
    surfaceModeCoordinator.receiveMediaSnapshot(snapshot)
    if let previous, let snapshot, pending == nil, snapshot.playbackState == .playing,
      previous.session.sessionID == snapshot.session.sessionID,
      previous.session.title != snapshot.session.title
        || previous.session.artist != snapshot.session.artist,
      isMediaOwningSurface, surfaceNavigationCoordinator.state.level == .compact,
      timeline.notice == nil
    {
      mediaSurfaceInteractionModel.previewCurrentTrack(snapshot)
    }

    guard let snapshot else {
      mediaCommandCoordinator.updateContext(
        snapshot: nil,
        isMediaActive: false
      )
      return
    }
    mediaCommandCoordinator.receive(snapshot)
    mediaCommandCoordinator.updateContext(
      snapshot: snapshot,
      isMediaActive: isMediaOwningSurface
    )
  }

  private func makeMediaAdapter() -> any MediaSessionAdapter {
    let delivery: MediaAdapterSnapshotDelivery = { [weak self] snapshot in
      self?.receiveAdapterSnapshot(snapshot)
    }
    #if DEBUG
      if ProcessInfo.processInfo.environment[
        "KEEP3_UI_TEST_MEDIA_FIXTURE"
      ] == "playing" {
        return MediaFixtureAdapter(onSnapshot: delivery)
      }
      if !liveSourcesEnabled { return UnavailableMediaRemoteAdapter() }
    #endif
    return MediaRemoteAdapter(onSnapshot: delivery)
  }

  private func openEditor(for itemID: UUID) {
    appModel.selectItem(id: itemID)
    editorWindowController.showEditor()
  }

  private static func makeAppModel() -> AppModel {
    let environment = ProcessInfo.processInfo.environment
    guard
      let path = environment["KEEP3_UI_TEST_STATE_PATH"],
      !path.isEmpty
    else {
      return AppModel.live()
    }
    return AppModel(
      stateStore: JSONStateStore(fileURL: URL(fileURLWithPath: path))
    )
  }

  private static func makePreferences() -> AppPreferences {
    let environment = ProcessInfo.processInfo.environment
    guard
      let suiteName = environment["KEEP3_UI_TEST_DEFAULTS_SUITE"],
      !suiteName.isEmpty,
      let defaults = UserDefaults(suiteName: suiteName)
    else {
      return AppPreferences.live()
    }
    return AppPreferences(defaults: defaults)
  }

  private static func makeMediaPreferences() -> MediaPreferences {
    let environment = ProcessInfo.processInfo.environment
    let preferences: MediaPreferences
    if let suiteName = environment["KEEP3_UI_TEST_DEFAULTS_SUITE"],
      !suiteName.isEmpty,
      let defaults = UserDefaults(suiteName: suiteName)
    {
      preferences = MediaPreferences(defaults: defaults)
    } else {
      preferences = MediaPreferences.live()
    }
    #if DEBUG
      if let rawValue = environment["KEEP3_UI_TEST_MEDIA_ENABLED"],
        let isEnabled = Bool(rawValue)
      {
        preferences.setMediaFirstEnabled(isEnabled)
      }
    #endif
    return preferences
  }

  private static func makeCalendarPreferences() -> CalendarPreferences {
    let environment = ProcessInfo.processInfo.environment
    let preferences: CalendarPreferences
    if let suiteName = environment["KEEP3_UI_TEST_DEFAULTS_SUITE"],
      !suiteName.isEmpty,
      let defaults = UserDefaults(suiteName: suiteName)
    {
      preferences = CalendarPreferences(defaults: defaults)
    } else {
      preferences = CalendarPreferences.live()
    }
    #if DEBUG
      if let rawValue = environment["KEEP3_UI_TEST_CALENDAR_ENABLED"],
        let isEnabled = Bool(rawValue)
      {
        preferences.setEnabled(isEnabled)
      }
    #endif
    return preferences
  }

  private static func makeCalendarProvider() -> any CalendarEventProviding {
    #if DEBUG
      if let fixture = ProcessInfo.processInfo.environment[
        "KEEP3_UI_TEST_CALENDAR_FIXTURE"
      ] {
        return CalendarUITestFixtureProvider(fixture: fixture)
      }
      let environment = ProcessInfo.processInfo.environment
      if environment["XCTestConfigurationFilePath"] != nil
        || environment["KEEP3_UI_TEST_STATE_PATH"] != nil
      {
        return CalendarUITestFixtureProvider(fixture: "denied")
      }
    #endif
    return EventKitCalendarAdapter()
  }

  private static func makeUpdateController() -> SparkleUpdateController {
    #if DEBUG
      let environment = ProcessInfo.processInfo.environment
      if environment["KEEP3_UI_TEST_UPDATE_FIXTURE"] == true.description,
        let suiteName = environment["KEEP3_UI_TEST_DEFAULTS_SUITE"],
        let defaults = UserDefaults(suiteName: suiteName)
      {
        return SparkleUpdateController(
          checker: UpdateUITestFixtureChecker(defaults: defaults)
        )
      }
    #endif
    return .live()
  }

  private func applyUITestSurfaceLevel() {
    #if DEBUG
      guard
        let rawLevel = ProcessInfo.processInfo.environment[
          "KEEP3_UI_TEST_SURFACE_LEVEL"
        ],
        let level = SurfaceLevel(rawValue: rawLevel)
      else {
        return
      }
      surfaceNavigationCoordinator.setLevel(level)
    #endif
  }
}

#if DEBUG
  @MainActor
  private final class CalendarUITestFixtureProvider:
    CalendarEventProviding
  {
    private let status: CalendarAuthorizationState
    private let eventStart = Date.now.addingTimeInterval(15 * 60)

    init(fixture: String) {
      status = fixture == "authorized" ? .fullAccess : .denied
    }

    func authorizationStatus() -> CalendarAuthorizationState {
      status
    }

    func requestFullAccess() async throws -> Bool {
      status == .fullAccess
    }

    func events(
      from startDate: Date,
      through _: Date, policy _: CalendarReadPolicy
    ) async throws -> [CalendarEvent] {
      guard status == .fullAccess else {
        return []
      }
      return [
        CalendarEvent(
          id: "ui-fixture-event",
          title: "UI Fixture Event",
          startDate: eventStart,
          endDate: eventStart.addingTimeInterval(30 * 60),
          isAllDay: false,
          meeting: MeetingLink(URL(string: "https://meet.google.com/abc-defg-hij"))
        )
      ]
    }
  }
#endif

@MainActor
extension AppDelegate {
  private var applicationsAvailable: Bool {
    islandOptions.collectMenuBar && preferences.island.menuBar.mode != .unavailable
  }

  fileprivate var expandedChoices: [ExpandedSurfaceChoice] {
    ExpandedSurfaceChoice.choices(
      available: surfaceNavigationCoordinator.state.availableComponents,
      pairing: islandOptions.pairing,
      calendarAuthorized: calendarSessionCoordinator.isAuthorized
        && calendarState.hasReadableContent, applicationsEnabled: applicationsAvailable,
      players: playerBrowser.selection)
  }

  fileprivate var currentExpandedChoice: ExpandedSurfaceChoice {
    let imminent = calendarState.events.contains { $0.isActive(at: .now, options: islandOptions) }
    return .resolve(
      selected: surfaceNavigationCoordinator.state.selectedComponent,
      override: expandedChoice ?? selectedMediaPage,
      available: expandedChoices, options: islandOptions,
      isPlaying: sourceMediaPayload?.playbackState == .playing, hasImminentEvent: imminent)
  }

  fileprivate var compactCalendarState: CalendarSessionState {
    guard case .content(_, let refreshing, let failure) = calendarState else {
      return calendarState
    }
    let now = Date.now
    let events = calendarSessionCoordinator.compactEvents.filter {
      $0.endDate > now && (islandOptions.showOngoing || $0.startDate > now || $0.isAllDay)
    }
    return .content(events: events, isRefreshing: refreshing, refreshFailure: failure)
  }

  fileprivate var acceptsAutomaticMedia: Bool {
    let navigation = surfaceNavigationCoordinator.state
    let userIsOperating =
      navigation.level == .expanded
      && (surfaceNavigationCoordinator.userExpanded
        || topSurfaceController.isKeyboardNavigationActive
        || navigation.selectionSource == .manual)
    return !userIsOperating && !islandOptions.pinRestingChoice
  }

  fileprivate func reconcileRestingSelection(preferencesChanged: Bool = false) {
    if calendarReturn != nil && !preferencesChanged { return }
    if !preferencesChanged && !islandOptions.pinRestingChoice,
      surfaceNavigationCoordinator.state.selectedComponent == .media,
      sourceMediaPayload?.playbackState == .paused
    {
      return
    }
    let now = Date.now
    surfaceNavigationCoordinator.chooseRestingActivity(
      options: islandOptions, playing: sourceMediaPayload?.playbackState == .playing,
      calendarActive: compactCalendarState.events.contains {
        $0.isActive(at: now, options: islandOptions)
      },
      preferencesChanged: preferencesChanged)
  }

  fileprivate func applyFocusSelectionIfReady(changed: Bool = false) {
    guard !isScreenLocked,
      surfaceNavigationCoordinator.consumeFocusChange(
        changed: changed, keyboardActive: topSurfaceController.isKeyboardNavigationActive)
    else { return }
    reconcileRestingSelection(preferencesChanged: true)
    updateMediaPauseTimer()
  }

  fileprivate func showIsland(
    _ content: TopSurfacePanelContent,
    contentClass: FocusExpandedContentClass = .supportingContent
  ) {
    var frameOptions = islandRender
    frameOptions.preferences.collectMenuBar = applicationsAvailable
    if case .notice(let notice) = content {
      if let name = notice.deviceName {
        frameOptions.device = deviceExample ?? systemState.devices.first(where: { $0.name == name })
        if let exampleFinish { frameOptions.preferences.headphoneFinish = exampleFinish }
        if deviceExample == nil, name != systemState.output?.name { frameOptions.outputKind = nil }
      }
    }
    let presented: TopSurfacePanelContent =
      expandedChoice == .applications && content.level == .expanded && !content.isNotice
        && applicationsAvailable
      ? .applications(returningTo: content) : content
    topSurfaceController.showOnDisplays(
      presented, render: frameOptions, visibility: islandVisibility,
      inactiveCalendar: compactCalendarState, showsFocusTitle: preferences.showsFocusTitle,
      focusMetrics: { preferences.focusMetrics(on: $0, contentClass: contentClass) })
    if liveSourcesEnabled {
      let source =
        isScreenLocked
        ? nil
        : topSurfaceController.waveformSource(
          render: islandRender,
          reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      spectrum.update(source: source, enabled: source != nil)
    }
  }

  fileprivate func applyIslandOptions(_ old: IslandOptions, _ new: IslandOptions) {
    if liveSourcesEnabled && old.collectMenuBar != new.collectMenuBar {
      preferences.island.menuBar.setActive(new.collectMenuBar)
    }
    if lockPresenter.isPreviewing, new.changedOnlyLockPosition(from: old) {
      lockPresenter.repositionPreview(new)
    } else if new.lockPresentationChanged(from: old) {
      lockPresenter.clearContent()
      if isScreenLocked, lockMediaSource != nil { stopMediaSubscription() }
    }
    islandRender.preferences = islandOptions
    configureSystemSources()
    if old.focusRules != new.focusRules && activeProfile != nil {
      rotationCoordinator.setRotationEnabled(
        preferences.isAutomaticRotationEnabled && !prioritizesWork)
      applyFocusSelectionIfReady(changed: true)
    }
    if old.expandOnHover != new.expandOnHover || old.hoverDelay != new.hoverDelay {
      timeline.cancelHover()
      hoveredWing = false
    }
    if !new.collectMenuBar && expandedChoice == .applications { dismissSurfaceNavigation() }
    if old.pairing != new.pairing {
      selectedMediaPage = nil
      if expandedChoice != .applications { expandedChoice = nil }
    }
    let policy = CalendarReadPolicy(options: new)
    if CalendarReadPolicy(options: old) != policy {
      timeline.cancelDeferredMeeting()
      journey.stop()
      preferences.island.routeStatus = nil
      if timeline.notice?.isCalendar == true { timeline.clear(notify: false) }
      topSurfaceController.purgeSnapshots()
      calendarSessionCoordinator.setPolicy(policy)
    }
    if let notice = timeline.notice,
      !notice.isAllowed(using: islandOptions, focused: islandRender.focused)
    {
      timeline.clear(notify: false)
    }
    if old.restingChoice != new.restingChoice || old.pinRestingChoice != new.pinRestingChoice {
      reconcileRestingSelection(preferencesChanged: true)
      updateMediaPauseTimer()
    }
    if old.calendarLeadMinutes != new.calendarLeadMinutes || old.showOngoing != new.showOngoing
      || old.departureReminder != new.departureReminder || old.travelMinutes != new.travelMinutes
      || old.estimateTravel != new.estimateTravel || old.transport != new.transport
      || old.departureBufferMinutes != new.departureBufferMinutes
      || old.calendarPeek != new.calendarPeek || old.calendarAtStart != new.calendarAtStart
    {
      updateCalendarActivity()
      reconcileRestingSelection()
    }
    refreshIslandVisibility()
    renderSelectedSurface()
  }

  fileprivate func refreshIslandVisibility() {
    guard liveSourcesEnabled, isSurfaceAvailable, !isScreenLocked else { return }
    visibilityScan?.cancel()
    let current = islandOptions
    visibilityScan = Task { @MainActor [weak self] in
      let next = await IslandVisibility.observe(options: current)
      guard let self, !Task.isCancelled, self.isSurfaceAvailable,
        !self.isScreenLocked, next != self.islandVisibility
      else { return }
      self.islandVisibility = next
      self.renderSelectedSurface()
    }
  }

  fileprivate func updateCalendarActivity() {
    calendarRefresh?.cancel()
    calendarRefresh = nil
    calendarDelivery?.cancel()
    calendarDelivery = nil
    guard isSurfaceAvailable, !isScreenLocked, calendarState.hasReadableContent,
      calendarSessionCoordinator.isAuthorized
    else {
      journey.stop()
      preferences.island.routeStatus = nil
      if !calendarPreferences.isEnabled { calendarPlan = CalendarAlertPlan() }
      return
    }
    guard case .content(_, false, _) = calendarState else { return }
    let events = calendarSessionCoordinator.prepareAlerts(
      journey: liveSourcesEnabled ? journey : nil, options: islandOptions)
    scheduleCalendarNotices(events: events, refresh: true)
  }

  fileprivate func scheduleCalendarNotices(events: [CalendarEvent], refresh: Bool) {
    let result = calendarPlan.evaluate(
      events: events, now: .now, options: islandOptions,
      travelTime: journey.estimates, pendingRoutes: journey.pending,
      deliver: { [weak self] notice in
        self?.showNotice(notice) == true
      })
    if let retry = result.retry, retry < result.refresh {
      calendarDelivery = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .seconds(retry)) } catch { return }
        guard let self, self.isSurfaceAvailable, !self.isScreenLocked,
          self.calendarSessionCoordinator.validateAccess()
        else { return }
        self.scheduleCalendarNotices(
          events: self.calendarSessionCoordinator.alertEvents, refresh: false)
      }
    }
    guard refresh else { return }
    let midnight = Calendar.current.dateInterval(of: .day, for: Date.now)?.end
    let delay = min(result.refresh, max(0.25, (midnight?.timeIntervalSinceNow ?? 300) + 0.1))
    calendarRefresh = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, self.isSurfaceAvailable, !self.isScreenLocked else { return }
      self.calendarSessionCoordinator.refresh()
    }
  }

  @discardableResult
  fileprivate func showNotice(_ notice: IslandNotice) -> Bool {
    if isScreenLocked {
      guard monitoringLock else { return false }
      return lockPresenter.showNotice(notice, focused: systemMonitor.state.focused)
    }
    guard isSurfaceAvailable,
      notice.isAllowed(using: islandOptions, focused: islandRender.focused),
      !topSurfaceController.isKeyboardNavigationActive
    else { return false }
    // Don't cover controls while the user is operating an expanded island.
    guard surfaceNavigationCoordinator.state.level != .expanded else { return false }
    if notice.isCalendar {
      guard calendarSessionCoordinator.isAuthorized, timeline.notice == nil,
        IslandDisplay.selected(IslandDisplay.current(), options: islandOptions)
          .contains(where: { islandVisibility.allows($0.descriptor, options: islandOptions) })
      else { return false }
    }
    deviceExample = nil
    exampleFinish = nil
    if notice.isAdjustment {
      islandRender.adjustmentEvent &+= 1
      mediaSurfaceInteractionModel.reset()
    }
    surfaceGestureRecognizer.cancel()
    topSurfaceController.showTravel(.zero)
    guard timeline.present(notice, options: islandOptions) else { return false }
    if liveSourcesEnabled, let cue = IslandChime(notice, profile: systemState.focusProfile),
      cue.enabled(using: islandOptions)
    {
      chimePlayer.play(cue)
    }
    return true
  }

  fileprivate func openCurrentNotice() {
    let notice = timeline.notice
    timeline.clear(notify: false)
    if notice?.isCalendar == true, surfaceNavigationCoordinator.isAvailable(.calendar) {
      surfaceNavigationCoordinator.select(.calendar)
    }
    if surfaceNavigationCoordinator.state.availableComponents.isEmpty {
      renderSelectedSurface()
      return
    }
    surfaceNavigationCoordinator.setLevel(.expanded, cause: .pointer)
    if let event = notice?.calendarEvent,
      CalendarReadPolicy(options: islandOptions).permits(event.source?.id, compact: false),
      islandOptions.showMonth
        || !calendarState.events.contains(where: {
          $0.occurrence == event.occurrence
        })
    {
      calendarSessionCoordinator.handle(.select(event.startDate))
    }
    renderSelectedSurface()
  }

  fileprivate func openFromTopEdge() {
    topEdgeDeadline = .now + .milliseconds(125)
    if timeline.notice != nil {
      openCurrentNotice()
      return
    }
    guard !surfaceNavigationCoordinator.state.availableComponents.isEmpty else { return }
    timeline.cancelHover()
    surfaceNavigationCoordinator.expand(cause: .pointer, preferMonth: prefersMonthOnExpansion)
  }

  fileprivate func pointerChanged(_ inside: Bool) {
    hoverExit?.cancel()
    timeline.cancelHover()
    guard !isScreenLocked, isSurfaceAvailable else { return }
    if !inside {
      let reconcile = { @MainActor [weak self] in
        guard let self, !self.isScreenLocked, self.isSurfaceAvailable else { return }
        self.reconcilePointerAfterNotice()
      }
      if MediaPlaybackRateMenu.deferPointerExit(reconcile) { return }
    }
    if !inside, ContinuousClock.now < topEdgeDeadline {
      let deadline = topEdgeDeadline
      hoverExit = Task { @MainActor [weak self] in
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        guard let self else { return }
        let over =
          self.topSurfaceController.visibleInteractionFrameInScreen?
          .contains(NSEvent.mouseLocation) == true
        if !over { self.pointerChanged(false) }
      }
      return
    }
    if !inside { hoveredWing = false }
    if timeline.notice != nil {
      if !inside { surfaceNavigationCoordinator.setHovering(false, collapseExpansion: false) }
      return
    }
    let collapse =
      expandedChoice == .applications
      || (surfaceNavigationCoordinator.userExpanded
        && !topSurfaceController.isKeyboardNavigationActive)
    surfaceNavigationCoordinator.setHovering(inside, collapseExpansion: collapse)
    guard inside, surfaceNavigationCoordinator.state.level != .expanded else { return }
    if shouldGiveFeedback() { surfaceHapticFeedback.performNavigationGesture() }
    if islandOptions.expandOnHover {
      let generation = surfaceNavigationCoordinator.state.generation
      timeline.scheduleHover(after: islandOptions.hoverDelay) { [weak self] in
        guard let self, self.isSurfaceAvailable, !self.isScreenLocked,
          self.surfaceNavigationCoordinator.state.isHovering,
          self.surfaceNavigationCoordinator.state.generation == generation
        else { return }
        self.surfaceNavigationCoordinator.expand(
          cause: .pointer, preferMonth: self.prefersMonthOnExpansion)
      }
    }
  }

  fileprivate func reconcilePointerAfterNotice() {
    let inside =
      topSurfaceController.visibleInteractionFrameInScreen?.contains(NSEvent.mouseLocation) == true
    if surfaceNavigationCoordinator.state.isHovering != inside {
      pointerChanged(inside)
    }
    if !inside { reconcileRestingSelection() }
  }

  fileprivate func leftWingChanged(_ inside: Bool) {
    hoveredWing = inside
    guard !islandOptions.expandOnHover else { return }
    timeline.cancelHover()
    guard inside else { return }
    let component = surfaceNavigationCoordinator.state.selectedComponent
    timeline.scheduleHover(after: 0.15) { [weak self] in
      guard let self, self.hoveredWing, self.isSurfaceAvailable, !self.isScreenLocked,
        self.surfaceNavigationCoordinator.state.selectedComponent == component,
        self.surfaceNavigationCoordinator.state.effectiveLevel == .compact
      else { return }
      switch component {
      case .media:
        if let snapshot = self.currentMediaSnapshot {
          self.mediaSurfaceInteractionModel.previewCurrentTrack(snapshot)
        }
      case .calendar:
        if let event = self.compactCalendarState.events.first,
          self.calendarSessionCoordinator.alertEvents.contains(event)
        {
          self.showNotice(.calendar(event))
        }
      case .priorities: break
      }
    }
  }

  fileprivate func shouldGiveFeedback() -> Bool {
    guard islandOptions.haptics, lastHaptic.duration(to: .now) >= .milliseconds(100) else {
      return false
    }
    lastHaptic = .now
    return true
  }

  fileprivate func cycleExpanded(_ direction: SurfaceNavigationDirection) {
    guard islandOptions.swipeToCycle, timeline.notice == nil,
      surfaceNavigationCoordinator.state.level == .expanded,
      let next = currentExpandedChoice.neighbour(direction, in: expandedChoices)
    else { return }
    selectExpanded(next)
  }

  fileprivate func selectExpanded(_ choice: ExpandedSurfaceChoice) {
    guard expandedChoices.contains(choice), isSurfaceAvailable, !isScreenLocked,
      !lockPresenter.isPreviewing, timeline.notice == nil
    else { return }
    if choice == .applications {
      if expandedChoice == .applications {
        dismissSurfaceNavigation()
        return
      }
      guard topSurfaceController.visibleInteractionFrameInScreen != nil else { return }
      timeline.cancelHover()
      hoveredWing = false
      hoverExit?.cancel()
      surfaceGestureRecognizer.cancel()
      topSurfaceController.showTravel(.zero)
      preferences.island.menuBar.beginApplications()
      expandedChoice = .applications
      // Preserve the selected source and its automatic/manual selection history.
      if surfaceNavigationCoordinator.state.level == .expanded {
        renderSelectedSurface()
      } else {
        surfaceNavigationCoordinator.setLevel(.expanded, cause: .pointer)
      }
      return
    }
    guard let owner = choice.owner, surfaceNavigationCoordinator.state.level == .expanded else {
      return
    }
    if expandedChoice?.otherPlayerID != choice.otherPlayerID {
      browserFocusTask?.cancel()
      mediaSurfaceInteractionModel.reset()
      surfaceGestureRecognizer.cancel()
      topSurfaceController.showTravel(.zero)
    }
    expandedChoice = choice
    selectedMediaPage = choice.preferredMediaPage
    surfaceNavigationCoordinator.select(owner)
  }

  private func openApplication(_ icon: MenuBarIcon) {
    Task { [weak self] in
      guard let self, self.expandedChoice == .applications,
        let target = await self.preferences.island.menuBar.destination(for: icon),
        self.expandedChoice == .applications, self.isSurfaceAvailable, !self.isScreenLocked,
        !self.lockPresenter.isPreviewing, self.applicationsAvailable
      else { return }
      self.topSurfaceController.performActionWithoutRestoringPreviousApplication {
        self.dismissSurfaceNavigation()
        target.open()
      }
    }
  }

  fileprivate func openCalendar(_ event: CalendarEvent?, join: Bool) {
    guard !isScreenLocked, isSurfaceAvailable, calendarSessionCoordinator.validateAccess() else {
      return
    }
    if let event, !calendarSessionCoordinator.canOpen(event) || (join && event.endDate <= .now) {
      return
    }
    let day = event == nil ? calendarSessionCoordinator.agenda.month?.selection : nil
    let meeting = join ? event?.meeting : nil
    guard !join || meeting != nil else { return }
    calendarOpenTask?.cancel()
    topSurfaceController.performActionWithoutRestoringPreviousApplication {
      calendarOpenTask = Task { @MainActor [weak self] in
        guard let self, !Task.isCancelled, !self.isScreenLocked, self.isSurfaceAvailable,
          self.calendarSessionCoordinator.validateAccess()
        else { return }
        if let event, !self.calendarSessionCoordinator.canOpen(event) { return }
        if let meeting {
          guard await WorkspaceNavigation.join(meeting) else {
            if !Task.isCancelled, !self.isScreenLocked,
              self.calendarSessionCoordinator.validateAccess(),
              let event, self.calendarSessionCoordinator.canOpen(event)
            {
              WorkspaceNavigation.offerMeetingLink(meeting)
            }
            return
          }
        } else if !(await CalendarNavigation.open(event, selectedDay: day)) {
          if !Task.isCancelled { NSSound.beep() }
          return
        }
        if !Task.isCancelled,
          self.surfaceNavigationCoordinator.state.selectedComponent == .calendar,
          self.expandedChoice != .applications
        {
          self.surfaceNavigationCoordinator.dismissExpansion()
        }
      }
    }
  }

  fileprivate func updateLinkedMeetings() {
    let meetings = calendarSessionCoordinator.linkedMeetings.filter { $0.end > .now }
    appModel.showCalendarMeetings(meetings)
  }

  fileprivate func cancelPendingMeetingReturns() {
    timeline.cancelDeferredMeeting()
    calendarSessionCoordinator.cancelPendingReturns()
  }

  fileprivate func cancelMeetingReturn() {
    timeline.cancelDeferredMeeting()
    guard calendarReturn != nil else { return }
    calendarReturn?.cancel()
    calendarReturn = nil
    rotationCoordinator.resumeResettingToCurrentFocus()
  }

  fileprivate func returnAfterMeeting(to priority: UUID) {
    guard isSurfaceAvailable, !isScreenLocked, !lockPresenter.isPreviewing,
      calendarState.hasReadableContent, calendarSessionCoordinator.isAuthorized,
      !topSurfaceController.isKeyboardNavigationActive,
      !islandOptions.pinRestingChoice,
      !islandRender.focused || islandOptions.allowCalendarDuringFocus,
      appModel.unsavedCards[priority] == nil, state.items.contains(where: { $0.id == priority }),
      calendarReturn == nil
    else { return }
    if timeline.deferMeetingIfBusy(priority) { return }
    guard let previous = surfaceNavigationCoordinator.beginMeetingReturn() else { return }
    rotationCoordinator.pause()
    interactionModel.showRotatedItem(priority)
    calendarReturn = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(12)) } catch { return }
      guard let self else { return }
      self.calendarReturn = nil
      self.rotationCoordinator.resumeResettingToCurrentFocus()
      self.surfaceNavigationCoordinator.endMeetingReturn(previous)
      self.reconcileRestingSelection()
    }
  }

  fileprivate func previewLock() {
    guard !isScreenLocked else { return }
    lockPresenter.preview(.demo(options: islandOptions), options: islandOptions)
  }

  fileprivate func handleLockTransition(_ cue: IslandLockCue) {
    let options = islandOptions
    if cue == .unlock, options.lockGlyph, options.lockWidgets,
      displayLifecycleCoordinator.isAvailable, !isScreenLocked, timeline.notice == nil
    {
      timeline.present(.unlocked, options: options)
    }
    if liveSourcesEnabled, cue.enabled(in: options) { lockAudio.play(cue) }
  }

  fileprivate func makeLockSummary() -> IslandLockSummary? {
    let next =
      islandOptions.lockCalendar && calendarSessionCoordinator.isAuthorized
      ? compactCalendarState.events.first(where: { !$0.isAllDay && $0.startDate > .now })?
        .startDate : nil
    var status = systemState
    if islandOptions.lockBattery, status.power?.level == nil {
      status.power = .sample()
    }
    let track = approvedLockSource()?.track(
      for: currentMediaSnapshot, options: islandOptions, policy: mediaPreferences.sourcePolicy)
    let visible = IslandLockSummary.make(
      options: islandOptions, status: status, nowPlaying: track,
      nextStart: next,
      weather: islandOptions.automaticWeatherLocation && !forecast.canShowNearby
        ? nil : islandRender.weather)
    if visible == nil && islandOptions.lockWidgets
      && (islandOptions.lockGlyph || islandOptions.lockSound || islandOptions.unlockSound
        || islandOptions.hasLockNotices || islandOptions.lockAwakeMinutes > 0
        || islandOptions.lockFocus || islandOptions.lockDevices)
    {
      return IslandLockSummary()
    }
    return visible
  }

  fileprivate func updateLock(_ locked: Bool) {
    if locked {
      playerBrowser.reset()
      stopMediaInterruptions()
      calendarOpenTask?.cancel()
      browserFocusTask?.cancel()
      mediaPauseTimer.cancel()
      lockMediaSource = approvedLockSource()
      if lockMediaSource != nil { updateLockPlayback(currentMediaSnapshot) }
      cancelIslandInteractions()
      surfaceNavigationCoordinator.dismissExpansion()
      calendarSessionCoordinator.invalidateAndClear()
      mediaApplicationLifecycleTask?.cancel()
      mediaCommandCoordinator.cancel()
      mediaSurfaceInteractionModel.reset()
      if lockMediaSource == nil { stopMediaSubscription() }
      topSurfaceController.remove()
    } else {
      if lockMediaSource != nil { stopMediaSubscription() }
      guard displayLifecycleCoordinator.isAvailable else { return }
      guard isSurfaceAvailable else {
        activateSurface()
        return
      }
      configureSystemSources()
      refreshIslandVisibility()
      calendarSessionCoordinator.refresh()
      startMediaSubscription()
      renderSelectedSurface()
    }
  }

  private func approvedLockSource() -> IslandLockMediaSource? {
    guard let payload = sourceMediaPayload, let snapshot = currentMediaSnapshot,
      snapshot.contentRevision == payload.contentRevision,
      snapshot.capabilityRevision == payload.capabilityRevision,
      snapshot.playbackState == .playing, snapshot.subscriptionEpoch == activeMediaEpoch,
      let source = IslandLockMediaSource(
        payload: payload, epoch: activeMediaEpoch, options: islandOptions,
        frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
      source.track(for: snapshot, options: islandOptions, policy: mediaPreferences.sourcePolicy)
        != nil
    else { return nil }
    return source
  }

  private func updateLockPlayback(_ snapshot: MediaSessionSnapshot?) {
    guard isScreenLocked, let lockMediaSource else { return }
    let track = lockTransport.receive(
      snapshot, from: lockMediaSource, epoch: activeMediaEpoch, options: islandOptions,
      policy: mediaPreferences.sourcePolicy,
      output: monitoringLock ? systemMonitor.state.output : nil)
    lockMediaSnapshot = track == nil ? nil : snapshot
    lockPresenter.updatePlayback(track)
  }

  private func handleLockControl(_ request: IslandLockRequest) async -> Bool {
    guard liveSourcesEnabled, isSurfaceAvailable, isScreenLocked,
      displayLifecycleCoordinator.isAvailable, lockPresenter.accepts(request)
    else { return false }
    return await lockTransport.perform(
      request, confirmed: true, from: lockMediaSource, epoch: activeMediaEpoch,
      options: islandOptions, policy: mediaPreferences.sourcePolicy,
      output: monitoringLock ? systemMonitor.state.output : nil,
      revalidate: { self.lockPresenter.accepts(request) },
      setVolume: { [weak self] value in
        guard let self, self.monitoringLock, self.lockPresenter.accepts(request) else { return }
        self.systemMonitor.setVolume(value)
      })
  }

  private func monitorLock(_ active: Bool) {
    guard liveSourcesEnabled else { return }
    if monitoringLock {
      monitoringLock = false
      systemMonitor.stop()
    }
    guard active, isScreenLocked, displayLifecycleCoordinator.isAvailable else {
      if lockMediaSource != nil { lockTransport.cancel() }
      return
    }
    if let monitor = islandOptions.lockMonitorOptions(hasPlayer: lockMediaSource != nil) {
      monitoringLock = true
      systemMonitor.canHandleKeys = { false }
      systemMonitor.onChange = { [weak self] state in
        guard let self, self.monitoringLock, self.isScreenLocked else { return }
        self.lockPresenter.updateStatus(state)
        if self.islandOptions.lockVolume { self.updateLockPlayback(self.lockMediaSnapshot) }
      }
      systemMonitor.onNotice = { [weak self] notice in
        guard let self, self.monitoringLock, self.isScreenLocked else { return }
        self.showNotice(notice)
      }
      systemMonitor.update(monitor)
    }
    updateLockPlayback(lockMediaSnapshot)
  }

  fileprivate func configureSystemSources() {
    guard liveSourcesEnabled, isSurfaceAvailable, !isScreenLocked else { return }
    systemMonitor.onChange = { [weak self] state in
      guard let self, self.isSurfaceAvailable && !self.isScreenLocked else { return }
      let previousProfile = self.activeProfile
      self.systemState = state
      self.islandRender.focused = state.focused
      self.islandRender.focusProfile = state.focusProfile
      self.islandRender.preferences = self.islandOptions
      self.islandRender.remainingMinutes =
        state.power?.external == false ? state.power?.remainingMinutes : nil
      self.islandRender.outputKind = state.output?.kind
      self.islandRender.decibels = state.output?.decibels
      let model = self.preferences.island
      if model.activeProfile != self.activeProfile { model.activeProfile = self.activeProfile }
      if model.connectedDevices != state.devices { model.connectedDevices = state.devices }
      if model.currentOutput != state.output?.name { model.currentOutput = state.output?.name }
      if model.power != state.power { model.power = state.power }
      if previousProfile != self.activeProfile {
        if let notice = self.timeline.notice,
          !notice.isAllowed(using: self.islandOptions, focused: state.focused)
        {
          self.timeline.clear(notify: false)
        }
        self.rotationCoordinator.setRotationEnabled(
          self.preferences.isAutomaticRotationEnabled && !self.prioritizesWork)
        self.applyFocusSelectionIfReady(changed: true)
        self.updateCalendarActivity()
      }
      self.islandRender.outputName = state.output?.name
      self.islandRender.outputLevel =
        state.output?.adjustable == true
        ? state.output?.volume.map(Double.init) : nil
      self.preferences.island.handlesKeys = state.handlesKeys
      self.preferences.island.brightnessAvailable = state.brightness != nil
      self.renderSelectedSurface()
    }
    systemMonitor.onNotice = { [weak self] notice in self?.showNotice(notice) }
    systemMonitor.onChime = { [weak self] in
      guard let self, self.liveSourcesEnabled, !self.isScreenLocked, self.isSurfaceAvailable,
        self.islandOptions.hourlyChime
      else { return }
      self.chimePlayer.play(.hour)
    }
    systemMonitor.canHandleKeys = { [weak self] in
      guard let self, self.isSurfaceAvailable, !self.isScreenLocked,
        self.surfaceNavigationCoordinator.state.level != .expanded,
        !self.topSurfaceController.isKeyboardNavigationActive
      else { return false }
      return IslandDisplay.selected(IslandDisplay.current(), options: self.islandOptions).contains {
        self.islandVisibility.allows($0.descriptor, options: self.islandOptions)
      }
    }
    systemMonitor.update(preferences.island.options)
    refreshIslandVisibility()
    forecast.configure(islandOptions)
    environmentRefresh?.cancel()
    environmentRefresh = nil
    if islandOptions.hideInFullscreen || islandOptions.hideInMissionControl {
      environmentRefresh = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(180)) } catch {
            return
          }
          guard let self else { return }
          if !self.surfaceNavigationCoordinator.state.availableComponents.isEmpty
            || self.timeline.notice != nil || self.islandOptions.replaceSystemHUD
          {
            self.refreshIslandVisibility()
          }
        }
      }
    }
  }

  fileprivate func cancelIslandInteractions() {
    visibilityScan?.cancel()
    visibilityScan = nil
    chimePlayer.stop()
    systemMonitor.stop()
    spectrum.stop()
    journey.stop()
    forecast.stop(keepingLockPermission: lockPresenter.shouldWatchWeatherPermission)
    islandRender.weather = nil
    environmentRefresh?.cancel()
    environmentRefresh = nil
    hoverExit?.cancel()
    hoverExit = nil
    calendarRefresh?.cancel()
    calendarRefresh = nil
    calendarDelivery?.cancel()
    calendarDelivery = nil
    cancelMeetingReturn()
    timeline.clear(notify: false)
    topSurfaceController.purgeSnapshots()
    expandedChoice = nil
    hoveredWing = false
    surfaceGestureRecognizer.cancel()
  }
}
