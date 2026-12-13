import Foundation

final class MediaRemoteService: NSObject, MediaRemoteServiceProtocol,
  @unchecked Sendable
{
  private let queue = DispatchQueue(
    label: "dev.keep3.mediaremote.service",
    qos: .userInitiated
  )
  private let clientStateLock = NSLock()
  private var clientGeneration: UInt64 = 0
  private var activeClientGeneration: UInt64?
  private var client: (any MediaRemoteClientProtocol)?
  private var runtime: MediaRemoteRuntime?
  private var observerTokens: [NSObjectProtocol] = []
  private var pendingRefresh: DispatchWorkItem?
  private var refreshSequence: UInt64 = 0
  private var itemTimeout: DispatchWorkItem?
  private struct Refresh {
    let monitoring: UInt64
    let sequence: UInt64
  }
  private var pendingDormantUpgrade: DispatchWorkItem?
  private var pendingAvailabilityRecovery: DispatchWorkItem?
  private var availabilityRecoveryPolicy =
    MediaRemoteAvailabilityRecoveryPolicy()
  private var monitoringGeneration: UInt64 = 0
  private var monitoringClientGeneration: UInt64?
  private var snapshots = MediaRemoteSnapshotEncoder()
  private var currentClient: AnyObject?
  private var source = MediaPlaybackSource.automatic
  // Learned only from MediaRemote sessions that expose playback control.
  // Keeping this across monitoring restarts lets a known player recover dormant.
  private var discoveredPlayerBundleIdentifiers: Set<String> = []
  private var workspace = WorkspaceContext()

  private struct WorkspaceContext: Sendable {
    let applications: [MediaRemoteRunningApplication]
    let frontmostBundleIdentifier: String?

    init(runningApplications: NSArray = [], frontmostBundleIdentifier: String? = nil) {
      applications = (runningApplications as? [NSDictionary] ?? [])
        .compactMap(MediaRemoteRunningApplication.init(propertyList:))
      self.frontmostBundleIdentifier = MediaSession.bounded(
        frontmostBundleIdentifier, maximum: MediaSession.maximumBundleIdentifierBytes
      )
    }
  }

  func attach(client: any MediaRemoteClientProtocol) {
    clientStateLock.withLock {
      clientGeneration &+= 1
      activeClientGeneration = clientGeneration
    }
    self.client = client
  }

  func invalidateClient() {
    clientStateLock.withLock {
      activeClientGeneration = nil
    }
    queue.async { [weak self] in
      guard let self else {
        return
      }
      self.stopMonitoringOnQueue()
      self.client = nil
    }
  }

  func compatibilityReport(
    reply: @escaping @Sendable (NSDictionary) -> Void
  ) {
    reply(MediaRemoteRuntime.compatibilityReport().propertyList)
  }

  func startMonitoring(
    runningApplications: NSArray,
    frontmostBundleIdentifier: String?,
    source: String,
    reply: @escaping @Sendable (Bool) -> Void
  ) {
    let context = WorkspaceContext(
      runningApplications: runningApplications, frontmostBundleIdentifier: frontmostBundleIdentifier
    )
    guard let source = MediaPlaybackSource(rawValue: source),
      let clientGeneration = currentClientGeneration()
    else {
      reply(false)
      return
    }
    queue.async { [weak self] in
      guard let self, self.acceptsClient(clientGeneration),
        self.client != nil
      else {
        reply(false)
        return
      }
      self.stopMonitoringOnQueue()
      self.workspace = context
      self.source = source
      guard let runtime = MediaRemoteRuntime() else {
        reply(false)
        return
      }

      self.runtime = runtime
      self.monitoringClientGeneration = clientGeneration
      let generation = self.monitoringGeneration
      runtime.registerNotifications(on: self.queue)
      self.installObservers(generation: generation)
      self.refresh(generation: generation)
      reply(true)
    }
  }

  func updateWorkspaceContext(
    runningApplications: NSArray,
    frontmostBundleIdentifier: String?
  ) {
    let context = WorkspaceContext(
      runningApplications: runningApplications, frontmostBundleIdentifier: frontmostBundleIdentifier
    )
    guard let clientGeneration = currentClientGeneration() else {
      return
    }
    queue.async { [weak self] in
      guard let self,
        self.acceptsClient(clientGeneration),
        self.monitoringClientGeneration == clientGeneration,
        self.runtime != nil
      else {
        return
      }
      self.workspace = context
      self.scheduleRefresh(generation: self.monitoringGeneration)
    }
  }

  func stopMonitoring() {
    queue.async { [weak self] in
      self?.stopMonitoringOnQueue()
    }
  }

  func sendCommand(
    _ action: String,
    sessionID: String,
    capabilityRevision: NSNumber,
    contentRevision: NSNumber,
    requiresClient: Bool,
    value: NSNumber?,
    reply: @escaping @Sendable (Bool) -> Void
  ) {
    guard let clientGeneration = currentClientGeneration(),
      let command = MediaRemoteCommandName(rawValue: action),
      let revision = capabilityRevision.exactUInt64,
      let content = contentRevision.exactUInt64
    else {
      reply(false)
      return
    }
    let target = MediaCommandTarget(
      sessionID: sessionID, capabilityRevision: revision, contentRevision: content,
      requiresClient: requiresClient)
    // Leave time for the native acknowledgment before the app times out.
    let deadline = DispatchTime.now() + .seconds(1)
    queue.async { [weak self] in
      guard let self, let runtime = self.runtime,
        self.monitoringClientGeneration == clientGeneration, self.acceptsClient(clientGeneration),
        self.snapshots.accepts(
          target, source: self.source, applications: self.workspace.applications)
      else {
        reply(false)
        return
      }
      let generation = self.monitoringGeneration
      let registered = self.currentClient != nil
      self.resolveCommandPlayer(runtime: runtime, command: command) {
        [weak self] identity, information, client, liveTransport in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else {
          reply(false)
          return
        }
        guard DispatchTime.now() < deadline, registered == (self.currentClient != nil),
          self.source.bundleIdentifier == nil || registered,
          self.snapshots.accepts(
            target, source: self.source, applications: self.workspace.applications),
          let route = self.snapshots.route(
            for: target, player: identity, information: information, useSystemSeek: command == .seek
          ),
          route == .system || client != nil,
          !command.isItemAction || route == .client
        else {
          self.scheduleRefresh(generation: generation)
          reply(false)
          return
        }
        let dispatch: MediaRemoteDispatch?
        if command.isItemAction {
          dispatch = self.snapshots.itemDispatch(
            action: command, value: value, target: target,
            bundleID: client.flatMap { runtime.bundleIdentifier(for: $0) },
            pid: client.flatMap { runtime.processIdentifier(for: $0) },
            information: information, liveTransport: liveTransport)
        } else {
          dispatch = MediaRemoteDispatch(
            action: command, value: value, transport: self.snapshots.currentTransport,
            duration: self.snapshots.currentDuration)
        }
        guard let dispatch else {
          self.scheduleRefresh(generation: generation)
          reply(false)
          return
        }
        let shouldUpgradeDormantPlayer = command == .togglePlayPause && !self.snapshots.hasMetadata
        runtime.send(dispatch, to: route == .client ? client : nil, on: self.queue) {
          [weak self] accepted in
          // Track changes may already have published new content before the reply.
          guard let self, self.isCurrent(runtime: runtime, generation: generation),
            self.snapshots.currentSessionID == target.sessionID,
            self.snapshots.currentCapabilityRevision == target.capabilityRevision
          else {
            reply(false)
            return
          }
          if accepted, shouldUpgradeDormantPlayer {
            self.scheduleDormantUpgrade(generation: generation)
          } else if accepted {
            self.scheduleRefresh(generation: generation)
          }
          reply(accepted)
        }
      }
    }
  }

  private func resolveCommandPlayer(
    runtime: MediaRemoteRuntime, command: MediaRemoteCommandName,
    completion: @escaping (
      MediaRemotePlayerIdentity, NSDictionary?, AnyObject?, MediaRemoteTransport?
    ) -> Void
  ) {
    let queue = self.queue
    if let client = currentClient {
      let resolveMissingTitle = source.bundleIdentifier != nil || snapshots.hasMetadata
      let readItem: (MediaRemoteTransport?) -> Void = { transport in
        let finish: (NSDictionary?) -> Void = { information in
          completion(runtime.registeredIdentity(for: client), information, client, transport)
        }
        runtime.getNowPlayingInfo(for: client, on: queue) { information in
          if resolveMissingTitle, information?["kMRMediaRemoteNowPlayingInfoTitle"] == nil {
            runtime.getNowPlayingInfoForResolvedPlayer(for: client, on: queue) { resolved in
              finish(resolved ?? information)
            }
          } else {
            finish(information)
          }
        }
      }
      if command.isItemAction {
        runtime.getSupportedCapabilities(for: client, on: queue) { transport in
          if transport.capabilities.contains(command.requiredCapability)
            || transport.disabledCommands.contains(command.commandValue)
          {
            readItem(transport)
          } else {
            runtime.getSupportedCapabilitiesForResolvedPlayer(for: client, on: queue) {
              readItem($0)
            }
          }
        }
      } else {
        readItem(nil)
      }
      return
    }

    // An active player can switch during the notification debounce or artwork
    // fetch. Re-read the selected client, item and PID on the service queue.
    runtime.getNowPlayingClient(on: queue) { client in
      let readItem: (MediaRemoteTransport?) -> Void = { transport in
        runtime.getNowPlayingInfo(on: queue) { information in
          runtime.getApplicationPID(on: queue) { pid in
            completion(
              runtime.systemIdentity(pid: pid, client: client), information, client, transport)
          }
        }
      }
      if command.isItemAction {
        runtime.getSupportedCapabilities(on: queue) { readItem($0) }
      } else {
        readItem(nil)
      }
    }
  }

  private func installObservers(generation: UInt64) {
    let names = [
      "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
      "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
      "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
      "kMRMediaRemoteSupportedCommandsDidChangeNotification",
      "kMRMediaRemoteAudioFormatContentInfoDidChange",
    ]
    observerTokens = names.map { name in
      NotificationCenter.default.addObserver(
        forName: Notification.Name(name),
        object: nil,
        queue: nil
      ) { [weak self] _ in
        self?.scheduleRefresh(generation: generation)
      }
    }
  }

  private func scheduleRefresh(generation: UInt64) {
    queue.async { [weak self] in
      guard let self, generation == self.monitoringGeneration else {
        return
      }
      self.pendingRefresh?.cancel()
      let work = DispatchWorkItem { [weak self] in
        self?.refresh(generation: generation)
      }
      self.pendingRefresh = work
      self.queue.asyncAfter(deadline: .now() + 0.1, execute: work)
    }
  }

  private func scheduleDormantUpgrade(
    generation: UInt64,
    attempt: Int = 0
  ) {
    guard generation == monitoringGeneration,
      MediaRemoteDormantPlayerPolicy.upgradeRetryDelays.indices.contains(
        attempt
      )
    else {
      return
    }
    pendingDormantUpgrade?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, generation == self.monitoringGeneration else {
        return
      }
      self.refresh(generation: generation)
      self.scheduleDormantUpgrade(
        generation: generation,
        attempt: attempt + 1
      )
    }
    pendingDormantUpgrade = work
    queue.asyncAfter(
      deadline:
        .now()
        + MediaRemoteDormantPlayerPolicy.upgradeRetryDelays[attempt],
      execute: work
    )
  }

  private func scheduleAvailabilityRecovery(generation: UInt64) {
    guard generation == monitoringGeneration,
      pendingAvailabilityRecovery == nil
    else {
      return
    }
    let hasDiscoveredPlayerRunning =
      workspace.applications.contains {
        source.accepts($0.bundleIdentifier)
          && (source.bundleIdentifier != nil
            || discoveredPlayerBundleIdentifiers.contains($0.bundleIdentifier))
      }
    guard
      let delay = availabilityRecoveryPolicy.nextRetryDelay(
        hasDiscoveredPlayerRunning: hasDiscoveredPlayerRunning
      )
    else {
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, generation == self.monitoringGeneration else {
        return
      }
      self.pendingAvailabilityRecovery = nil
      self.refresh(generation: generation)
    }
    pendingAvailabilityRecovery = work
    queue.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func refresh(generation monitoring: UInt64) {
    guard isMonitoring(monitoring), let runtime else { return }
    // Workspace changes, player notifications and command acknowledgments can
    // overlap within one subscription. Only the latest refresh may publish.
    cancelItemRequest()
    refreshSequence &+= 1
    let generation = Refresh(monitoring: monitoring, sequence: refreshSequence)
    if source.bundleIdentifier != nil {
      guard workspace.applications.contains(where: { source.accepts($0.bundleIdentifier) }) else {
        publishUnavailable(generation: generation)
        return
      }
      refreshInactiveClient(runtime: runtime, generation: generation)
      return
    }
    runtime.getNowPlayingInfo(on: queue) { [weak self] information in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      guard let information, information.count > 0 else {
        self.refreshInactiveClient(
          runtime: runtime,
          generation: generation
        )
        return
      }
      self.resolveActivePlayer(information, runtime: runtime, generation: generation)
    }
  }

  private func resolveActivePlayer(
    _ information: NSDictionary, runtime: MediaRemoteRuntime, generation: Refresh
  ) {
    runtime.getIsPlaying(on: queue) { [weak self] isPlaying in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      runtime.getApplicationPID(on: self.queue) { [weak self] pid in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
        let application = self.workspace.applications.first { $0.processIdentifier == pid }
        guard pid <= 0 || application != nil else {
          self.refreshInactiveClient(runtime: runtime, generation: generation)
          return
        }
        runtime.getSupportedCapabilities(on: self.queue) { [weak self] transport in
          guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
          guard transport.capabilities.contains(.playPause) else {
            self.refreshInactiveClient(runtime: runtime, generation: generation)
            return
          }
          runtime.getNowPlayingClient(on: self.queue) { [weak self] client in
            guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
            let identity = runtime.systemIdentity(pid: pid, client: client)
            guard identity.matches(application) else {
              self.refreshInactiveClient(runtime: runtime, generation: generation)
              return
            }
            var controls = transport
            if identity.systemOnly { controls.removeItemActions() }
            self.publish(
              information: information, playbackState: isPlaying ? .playing : .paused,
              application: application, transport: controls, selectedClient: nil,
              generation: generation)
          }
        }
      }
    }
  }

  private func refreshInactiveClient(
    runtime: MediaRemoteRuntime,
    generation: Refresh
  ) {
    if source == .system {
      publishUnavailable(generation: generation)
      return
    }
    runtime.getNowPlayingClient(on: queue) { [weak self] systemSelectedClient in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      runtime.getNowPlayingClients(on: self.queue) { [weak self] discovered in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }

        let orderedClients = MediaRemoteClientSelectionPolicy.orderedClients(
          discovered, systemSelected: systemSelectedClient, previouslySelected: self.currentClient
        )
        self.resolveInactiveClient(
          in: orderedClients,
          at: 0,
          runtime: runtime,
          generation: generation
        )
      }
    }
  }

  private func resolveInactiveClient(
    in clients: [AnyObject],
    at index: Int,
    runtime: MediaRemoteRuntime,
    generation: Refresh
  ) {
    // Skip non-running clients without recursing for each entry in the discovery list.
    for position in index..<clients.count {
      let client = clients[position]
      guard
        let application = runtime.registeredIdentity(for: client)
          .application(in: workspace.applications),
        source.accepts(application.bundleIdentifier)
      else { continue }
      checkInactiveClient(
        client, application: application, runtime: runtime, generation: generation
      ) {
        [weak self] in
        self?.resolveInactiveClient(
          in: clients, at: position + 1, runtime: runtime, generation: generation
        )
      }
      return
    }
    resolveDormantPlayer(
      runtime: runtime, generation: generation, registered: clients.map(runtime.registeredIdentity))
  }

  private func checkInactiveClient(
    _ client: AnyObject, application: MediaRemoteRunningApplication,
    runtime: MediaRemoteRuntime, generation: Refresh,
    onUnsupported: @escaping () -> Void
  ) {
    runtime.getSupportedCapabilities(
      for: client,
      on: queue
    ) { [weak self] transport in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      guard transport.capabilities.contains(.playPause) else {
        onUnsupported()
        return
      }

      runtime.getNowPlayingInfo(for: client, on: self.queue) {
        [weak self] information in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
        let deliver: (NSDictionary?) -> Void = { [weak self] candidate in
          guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
          let info = candidate ?? information ?? [:]
          self.publish(
            information: info, playbackState: Self.playbackState(in: info),
            application: application, transport: transport, selectedClient: client,
            generation: generation)
        }
        // Some players publish only to their resolved player path.
        if self.source.bundleIdentifier != nil,
          information?["kMRMediaRemoteNowPlayingInfoTitle"] == nil
        {
          runtime.getNowPlayingInfoForResolvedPlayer(
            for: client, on: self.queue, completion: deliver)
        } else {
          deliver(information)
        }
      }
    }
  }

  private func resolveDormantPlayer(
    runtime: MediaRemoteRuntime,
    generation: Refresh, registered: [MediaRemotePlayerIdentity]
  ) {
    guard
      let selected = MediaRemoteDormantPlayerPolicy.select(
        from: workspace.applications.filter { source.accepts($0.bundleIdentifier) },
        discoveredBundleIdentifiers: source.bundleIdentifier.map { [$0] }
          ?? discoveredPlayerBundleIdentifiers,
        frontmostBundleIdentifier: workspace.frontmostBundleIdentifier,
        previouslySelectedBundleIdentifier: snapshots.currentSourceBundleIdentifier,
        registeredClients: registered
      ),
      let client = runtime.createClient(
        processIdentifier: selected.processIdentifier,
        bundleIdentifier: selected.bundleIdentifier
      ),
      runtime.registeredIdentity(for: client).matches(selected)
    else {
      publishUnavailable(generation: generation)
      return
    }

    runtime.getNowPlayingInfoForResolvedPlayer(for: client, on: queue) {
      [weak self] information in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      let information = information ?? [:]
      runtime.getSupportedCapabilitiesForResolvedPlayer(for: client, on: self.queue) {
        [weak self] transport in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
        var transport = transport
        if self.source == .automatic,
          !transport.disabledCommands.contains(MediaRemoteCommandName.togglePlayPause.commandValue)
        {
          transport.capabilities = MediaRemoteDormantPlayerPolicy.resolvedCapabilities(
            reported: transport.capabilities)
        }
        guard transport.capabilities.contains(.playPause) else {
          self.publishUnavailable(generation: generation)
          return
        }
        self.publish(
          information: information, playbackState: Self.playbackState(in: information),
          application: selected, transport: transport, selectedClient: client,
          generation: generation, includeArtwork: true)
      }
    }
  }

  private static func playbackState(in information: NSDictionary) -> MediaPlaybackState {
    let rate = information["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber
    return MediaRemoteDormantPlayerPolicy.playbackState(
      forPlaybackRate: rate?.finiteDoubleExcludingBoolean
    )
  }

  private func publish(
    information: NSDictionary,
    playbackState: MediaPlaybackState,
    application: MediaRemoteRunningApplication?,
    transport: MediaRemoteTransport,
    selectedClient: AnyObject?,
    generation: Refresh,
    includeArtwork: Bool = false
  ) {
    guard isMonitoring(generation), source.accepts(application?.bundleIdentifier) else { return }
    let sampledAt = Date()
    var sentBaseline = false
    let publishItem: (MediaRemoteRuntime.ResolvedItem?) -> Void = { [weak self] item in
      guard let self, self.isMonitoring(generation) else { return }
      self.cancelItemRequest()
      if let selectedClient {
        guard let application,
          self.runtime?.registeredIdentity(for: selectedClient)
            .application(in: self.workspace.applications) == application
        else {
          self.publishUnavailable(generation: generation)
          return
        }
      }
      if sentBaseline, item?.hasDisplayUpdates != true { return }
      var info = information
      if let artwork = item?.artwork, item?.details?.matches(information) != false {
        let enriched = NSMutableDictionary(dictionary: information)
        enriched["kMRMediaRemoteNowPlayingInfoArtworkData"] = artwork.data
        if let mimeType = artwork.mimeType {
          enriched["kMRMediaRemoteNowPlayingInfoArtworkMIMEType"] = mimeType
        }
        info = enriched
      }
      self.deliver(
        information: info, playbackState: playbackState, application: application,
        transport: transport, selectedClient: selectedClient, generation: generation,
        sampledAt: sampledAt, details: item?.details)
    }

    guard let runtime, let application,
      information["kMRMediaRemoteNowPlayingInfoTitle"] is String
        || (includeArtwork && information.count > 0),
      let client = selectedClient
        ?? runtime.createClient(
          processIdentifier: application.processIdentifier,
          bundleIdentifier: application.bundleIdentifier)
    else {
      publishItem(nil)
      return
    }
    // Limit the delay to less than one refresh interval. A late result may still
    // enrich this very same sample until the next refresh begins.
    let timeout = DispatchWorkItem {
      publishItem(nil)
      sentBaseline = true
    }
    itemTimeout = timeout
    queue.asyncAfter(deadline: .now() + 0.075, execute: timeout)
    runtime.getNowPlayingItem(
      for: client, includeArtwork: includeArtwork, on: queue, completion: publishItem)
  }

  private func cancelItemRequest() {
    itemTimeout?.cancel()
    itemTimeout = nil
  }

  private func deliver(
    information: NSDictionary, playbackState: MediaPlaybackState,
    application: MediaRemoteRunningApplication?, transport: MediaRemoteTransport,
    selectedClient: AnyObject?, generation: Refresh, sampledAt: Date, details: MediaItemDetails?
  ) {
    pendingAvailabilityRecovery?.cancel()
    pendingAvailabilityRecovery = nil
    availabilityRecoveryPolicy.reset()
    guard
      let snapshot = snapshots.snapshot(
        information: information, playbackState: playbackState,
        application: application, transport: transport,
        details: details, sampledAt: sampledAt
      )
    else {
      publishUnavailable(generation: generation)
      return
    }
    if snapshots.hasMetadata {
      pendingDormantUpgrade?.cancel()
      pendingDormantUpgrade = nil
    }
    currentClient = selectedClient
    if let bundleIdentifier = snapshots.currentSourceBundleIdentifier,
      transport.capabilities.contains(.playPause)
    {
      discoveredPlayerBundleIdentifiers.insert(bundleIdentifier)
    }
    client?.mediaRemoteDidUpdate(snapshot)
  }

  private func publishUnavailable(generation: Refresh) {
    guard isMonitoring(generation) else { return }
    cancelItemRequest()
    currentClient = nil
    let snapshot = snapshots.unavailable()
    client?.mediaRemoteDidUpdate(snapshot)
    scheduleAvailabilityRecovery(generation: generation.monitoring)
  }

  private func stopMonitoringOnQueue() {
    monitoringGeneration &+= 1
    cancelItemRequest()
    pendingRefresh?.cancel()
    pendingRefresh = nil
    pendingDormantUpgrade?.cancel()
    pendingDormantUpgrade = nil
    pendingAvailabilityRecovery?.cancel()
    pendingAvailabilityRecovery = nil
    availabilityRecoveryPolicy.reset()
    observerTokens.forEach(NotificationCenter.default.removeObserver)
    observerTokens = []
    runtime?.unregisterNotifications()
    runtime = nil
    monitoringClientGeneration = nil
    currentClient = nil
    snapshots.resetMonitoring()
    workspace = WorkspaceContext()
  }

  private func isCurrent(runtime: MediaRemoteRuntime, generation: Refresh) -> Bool {
    self.runtime === runtime && isMonitoring(generation)
  }

  private func isMonitoring(_ generation: Refresh) -> Bool {
    generation.sequence == refreshSequence && isMonitoring(generation.monitoring)
  }

  private func isCurrent(
    runtime: MediaRemoteRuntime,
    generation: UInt64
  ) -> Bool {
    self.runtime === runtime && isMonitoring(generation)
  }

  private func isMonitoring(_ generation: UInt64) -> Bool {
    guard generation == monitoringGeneration, let monitoringClientGeneration else { return false }
    return acceptsClient(monitoringClientGeneration)
  }

  private func currentClientGeneration() -> UInt64? {
    clientStateLock.withLock {
      activeClientGeneration
    }
  }

  private func acceptsClient(_ generation: UInt64) -> Bool {
    clientStateLock.withLock {
      activeClientGeneration == generation
    }
  }
}
