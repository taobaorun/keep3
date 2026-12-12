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
  private var pendingDormantUpgrade: DispatchWorkItem?
  private var pendingAvailabilityRecovery: DispatchWorkItem?
  private var availabilityRecoveryPolicy =
    MediaRemoteAvailabilityRecoveryPolicy()
  private var monitoringGeneration: UInt64 = 0
  private var monitoringClientGeneration: UInt64?
  private var snapshots = MediaRemoteSnapshotEncoder()
  private var currentClient: AnyObject?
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
    reply: @escaping @Sendable (Bool) -> Void
  ) {
    let context = WorkspaceContext(
      runningApplications: runningApplications, frontmostBundleIdentifier: frontmostBundleIdentifier
    )
    guard let clientGeneration = currentClientGeneration() else {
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
    value: NSNumber?,
    reply: @escaping @Sendable (Bool) -> Void
  ) {
    guard let clientGeneration = currentClientGeneration(),
      let command = MediaRemoteCommandName(rawValue: action),
      let revision = capabilityRevision.exactUInt64
    else {
      reply(false)
      return
    }
    queue.async { [weak self] in
      guard let self, let runtime = self.runtime,
        self.monitoringClientGeneration == clientGeneration, self.acceptsClient(clientGeneration),
        self.snapshots.currentSessionID == sessionID,
        self.snapshots.currentCapabilityRevision == revision,
        self.snapshots.currentCapabilities.contains(command.requiredCapability)
      else {
        reply(false)
        return
      }
      let generation = self.monitoringGeneration
      let shouldUpgradeDormantPlayer =
        command == .togglePlayPause
        && !self.snapshots.hasMetadata
      runtime.send(
        command: command,
        value: value,
        to: self.currentClient,
        on: self.queue
      ) { [weak self] accepted in
        guard let self,
          self.isCurrent(runtime: runtime, generation: generation),
          self.snapshots.currentSessionID == sessionID,
          self.snapshots.currentCapabilityRevision == revision
        else {
          reply(false)
          return
        }
        if accepted, shouldUpgradeDormantPlayer {
          self.scheduleDormantUpgrade(generation: generation)
        }
        reply(accepted)
      }
    }
  }

  private func installObservers(generation: UInt64) {
    let names = [
      "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
      "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
      "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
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
        discoveredPlayerBundleIdentifiers.contains($0.bundleIdentifier)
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

  private func refresh(generation: UInt64) {
    guard generation == monitoringGeneration, let runtime else {
      publishUnavailable(generation: generation)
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
    _ information: NSDictionary, runtime: MediaRemoteRuntime, generation: UInt64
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
        runtime.getSupportedCapabilities(on: self.queue) { [weak self] capabilities in
          guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
          guard capabilities.contains(.playPause) else {
            self.refreshInactiveClient(runtime: runtime, generation: generation)
            return
          }
          self.publish(
            information: information,
            playbackState: isPlaying ? .playing : .paused,
            application: application, capabilities: capabilities,
            selectedClient: nil, generation: generation
          )
        }
      }
    }
  }

  private func refreshInactiveClient(
    runtime: MediaRemoteRuntime,
    generation: UInt64
  ) {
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
    generation: UInt64
  ) {
    // Skip non-running clients without recursing for each entry in the discovery list.
    for position in index..<clients.count {
      let client = clients[position]
      guard let bundleID = runtime.bundleIdentifier(for: client),
        let application = workspace.applications.first(where: { $0.bundleIdentifier == bundleID })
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
    resolveDormantPlayer(runtime: runtime, generation: generation)
  }

  private func checkInactiveClient(
    _ client: AnyObject, application: MediaRemoteRunningApplication,
    runtime: MediaRemoteRuntime, generation: UInt64,
    onUnsupported: @escaping () -> Void
  ) {
    runtime.getSupportedCapabilities(
      for: client,
      on: queue
    ) { [weak self] capabilities in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      guard capabilities.contains(.playPause) else {
        onUnsupported()
        return
      }

      runtime.getNowPlayingInfo(for: client, on: self.queue) {
        [weak self] information in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
        let information = information ?? [:]
        self.publish(
          information: information,
          playbackState: Self.playbackState(in: information),
          application: application,
          capabilities: capabilities,
          selectedClient: client,
          generation: generation
        )
      }
    }
  }

  private func resolveDormantPlayer(
    runtime: MediaRemoteRuntime,
    generation: UInt64
  ) {
    guard
      let selected = MediaRemoteDormantPlayerPolicy.select(
        from: workspace.applications,
        discoveredBundleIdentifiers: discoveredPlayerBundleIdentifiers,
        frontmostBundleIdentifier: workspace.frontmostBundleIdentifier,
        previouslySelectedBundleIdentifier: snapshots.currentSourceBundleIdentifier
      ),
      let client = runtime.createClient(
        processIdentifier: selected.processIdentifier,
        bundleIdentifier: selected.bundleIdentifier
      )
    else {
      publishUnavailable(generation: generation)
      return
    }

    runtime.getNowPlayingInfoForResolvedPlayer(for: client, on: queue) {
      [weak self] information in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      let information = information ?? [:]
      self.loadDormantArtwork(
        for: client, information: information, runtime: runtime, generation: generation
      ) { [weak self] resolved in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
        runtime.getSupportedCapabilitiesForResolvedPlayer(for: client, on: self.queue) {
          [weak self] capabilities in
          guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
          self.publish(
            information: resolved,
            playbackState: Self.playbackState(in: resolved),
            application: selected,
            capabilities: MediaRemoteDormantPlayerPolicy.resolvedCapabilities(
              reported: capabilities),
            selectedClient: client, generation: generation
          )
        }
      }
    }
  }

  private func loadDormantArtwork(
    for client: AnyObject, information: NSDictionary,
    runtime: MediaRemoteRuntime, generation: UInt64,
    completion: @escaping (NSDictionary) -> Void
  ) {
    guard information.count > 0 else {
      completion(information)
      return
    }
    runtime.getNowPlayingArtworkForResolvedPlayer(for: client, on: queue) { [weak self] artwork in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      guard let artwork else {
        completion(information)
        return
      }
      let enriched = NSMutableDictionary(dictionary: information)
      enriched["kMRMediaRemoteNowPlayingInfoArtworkData"] = artwork.data
      if let mimeType = artwork.mimeType {
        enriched["kMRMediaRemoteNowPlayingInfoArtworkMIMEType"] = mimeType
      }
      completion(enriched)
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
    capabilities: Set<MediaCapability>,
    selectedClient: AnyObject?,
    generation: UInt64
  ) {
    guard isMonitoring(generation) else { return }
    pendingAvailabilityRecovery?.cancel()
    pendingAvailabilityRecovery = nil
    availabilityRecoveryPolicy.reset()
    guard
      let snapshot = snapshots.snapshot(
        information: information, playbackState: playbackState,
        application: application, capabilities: capabilities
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
      capabilities.contains(.playPause)
    {
      discoveredPlayerBundleIdentifiers.insert(bundleIdentifier)
    }
    client?.mediaRemoteDidUpdate(snapshot)
  }

  private func publishUnavailable(generation: UInt64) {
    guard isMonitoring(generation) else { return }
    currentClient = nil
    let snapshot = snapshots.unavailable()
    client?.mediaRemoteDidUpdate(snapshot)
    scheduleAvailabilityRecovery(generation: generation)
  }

  private func stopMonitoringOnQueue() {
    monitoringGeneration &+= 1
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
