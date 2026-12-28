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
    var systemOwner: MediaRemoteRunningApplication?
    var unsupportedItem: MediaRemoteSnapshotEncoder.ContentIdentity?
  }
  private var pendingDormantUpgrade: DispatchWorkItem?
  private var pendingAvailabilityRecovery: DispatchWorkItem?
  private var availabilityRecoveryPolicy =
    MediaRemoteAvailabilityRecoveryPolicy()
  private var monitoringGeneration: UInt64 = 0
  private var monitoringClientGeneration: UInt64?
  private var snapshots = MediaRemoteSnapshotEncoder()
  private var history = MediaPlayerHistory()

  // Only the helper can construct this from a published, non-system card.
  // It never grants the app a way to choose an arbitrary previous owner.
  private struct Fallback {
    let play: MediaPlayerCommand
    let unsupportedItem: MediaRemoteSnapshotEncoder.ContentIdentity?
  }
  private var fallback: Fallback?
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
    queue.async {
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
      self.history.prune(context.applications)
      self.scheduleRefresh(generation: self.monitoringGeneration)
    }
  }

  func stopMonitoring() {
    queue.async { [weak self] in
      self?.stopMonitoringOnQueue()
    }
  }

  // A read-only, bounded query for the expanded view. Each result is a
  // complete snapshot with its own encoder, never a delta against Now Playing.
  func otherPlayers(for sessionID: String, reply: @escaping @Sendable (NSArray?) -> Void) {
    queue.async { [weak self] in
      guard let self, self.delivery == nil, self.source == .automatic, let runtime = self.runtime,
        self.isMonitoring(self.monitoringGeneration), self.snapshots.currentSessionID == sessionID
      else { return reply(nil) }
      let generation = self.monitoringGeneration
      var finished = false
      var results: [NSDictionary?] = []
      let finish = { [weak self] (completed: Bool) in
        guard !finished else { return }
        finished = true
        guard completed, let self, self.isCurrent(runtime: runtime, generation: generation),
          self.snapshots.currentSessionID == sessionID
        else { return reply(nil) }
        reply(results.compactMap { $0 } as NSArray)
      }
      let timeout = DispatchWorkItem { finish(results.contains { $0 != nil }) }
      self.queue.asyncAfter(deadline: .now() + .milliseconds(700), execute: timeout)
      runtime.getNowPlayingClients(on: self.queue) { [weak self] clients in
        guard !finished, let self, self.isCurrent(runtime: runtime, generation: generation),
          self.snapshots.currentSessionID == sessionID
        else { return finish(false) }
        let identities = clients.map(runtime.registeredIdentity)
        let indices = self.history.candidates(
          identities, in: self.workspace.applications, excluding: sessionID
        ).prefix(MediaPlayerHistory.limit)
        var pending = indices.count
        guard pending > 0 else {
          timeout.cancel()
          return finish(true)
        }
        let artworkLimit = MediaPlayerHistory.artworkLimit(for: pending)
        results = Array(repeating: nil, count: pending)
        for (position, index) in indices.enumerated() {
          self.readPlayer(clients[index], runtime: runtime, resolveMissingTitle: true) {
            [weak self] info, transport, state in
            guard !finished else { return }
            defer {
              pending -= 1
              if pending == 0 {
                timeout.cancel()
                finish(true)
              }
            }
            guard let self, let info, let transport,
              let application = identities[index].application(in: self.workspace.applications)
            else { return }
            var encoder = MediaRemoteSnapshotEncoder()
            guard
              let wire = encoder.snapshot(
                information: info, playbackState: state,
                application: application, transport: transport, isSystemPlayer: false)
            else { return }
            guard
              encoder.hasMetadata || (encoder.currentDuration ?? 0) > 0
                || wire["isLive"] as? Bool == true
            else { return }
            // Do not multiply the primary player's 5 MB artwork budget by
            // the number of applications on every notification.
            if let art = wire["artworkData"] as? Data, art.count > artworkLimit {
              let small = NSMutableDictionary(dictionary: wire)
              small.removeObject(forKey: "artworkData")
              small.removeObject(forKey: "artworkMIMEType")
              small["artworkUpdate"] = MediaArtworkWireUpdate.clear.rawValue
              results[position] = small
            } else {
              results[position] = wire
            }
          }
        }
      }
    }
  }

  // All accesses run on the service queue. Suppress notifications caused by
  // the temporary target so only macOS's post-command choice can be published.
  private final class PlayerDelivery {
    let request: MediaPlayerCommand
    let player: MediaRemoteRunningApplication
    let generation: UInt64
    let deadline = DispatchTime.now() + .milliseconds(600)
    let reply: @Sendable (String) -> Void
    let resumeTarget: MediaCommandTarget?
    var displayedID: String { resumeTarget?.sessionID ?? request.ownerID }
    var temporaryTarget = false

    init(
      request: MediaPlayerCommand, player: MediaRemoteRunningApplication, generation: UInt64,
      resumeTarget: MediaCommandTarget?, reply: @escaping @Sendable (String) -> Void
    ) {
      self.request = request
      self.resumeTarget = resumeTarget
      self.player = player
      self.generation = generation
      self.reply = reply
    }
  }

  private var delivery: PlayerDelivery?

  func sendPlayerCommand(_ request: Data, reply: @escaping @Sendable (String) -> Void) {
    guard request.count <= 16_384, let generation = currentClientGeneration(),
      let command = try? PropertyListDecoder().decode(MediaPlayerCommand.self, from: request)
    else { return reply(MediaPlayerCommand.Result.rejected.rawValue) }
    queue.async { [weak self] in
      guard let self, self.delivery == nil, let runtime = self.runtime,
        self.monitoringClientGeneration == generation, self.isMonitoring(self.monitoringGeneration),
        self.source == .automatic, self.snapshots.currentSessionID == command.ownerID,
        command.ownerID != command.sessionID,
        let player = self.workspace.applications.first(where: { $0.sessionID == command.sessionID }
        ),
        MediaApplicationRole(player.bundleIdentifier) == .player
      else { return reply(MediaPlayerCommand.Result.rejected.rawValue) }
      self.beginDelivery(command, to: player, runtime: runtime, reply: reply)
    }
  }

  private func beginDelivery(
    _ command: MediaPlayerCommand, to player: MediaRemoteRunningApplication,
    runtime: MediaRemoteRuntime, resumeTarget: MediaCommandTarget? = nil,
    reply: @escaping @Sendable (String) -> Void
  ) {
    let pending = PlayerDelivery(
      request: command, player: player, generation: monitoringGeneration,
      resumeTarget: resumeTarget, reply: reply)
    delivery = pending
    cancelItemRequest()
    refreshSequence &+= 1
    let timeout = DispatchWorkItem { [weak self, weak pending] in
      guard let pending else { return }
      self?.finish(pending, .rejected)
    }
    queue.asyncAfter(deadline: .now() + .milliseconds(1100), execute: timeout)
    runtime.getNowPlayingClients(on: queue) { [weak self] clients in
      guard let self, self.canSend(pending) else { return }
      guard clients.contains(where: { runtime.registeredIdentity(for: $0).matches(player) })
      else { return self.finish(pending, .unavailable) }
      // The visible card and the actual media-key owner can differ even
      // when there is only one page left to show.
      if let fallback = self.fallback, pending.displayedID == fallback.play.sessionID {
        self.checkInactiveOwner(fallback, pending: pending, runtime: runtime)
      } else {
        self.selectTarget(pending, ownerID: command.ownerID, runtime: runtime)
      }
    }
  }

  // Recheck why the system owner was skipped. Never take over from a new
  // document, a resumed stream or an app that has regained playback controls.
  private func checkInactiveOwner(
    _ fallback: Fallback, pending: PlayerDelivery, runtime: MediaRemoteRuntime
  ) {
    let ownerID = fallback.play.ownerID
    runtime.getIsPlaying(on: queue) { [weak self] playing in
      guard let self, self.canSend(pending) else { return }
      guard !playing else { return self.finish(pending, .rejected) }
      runtime.getNowPlayingInfo(on: self.queue) { [weak self] info in
        guard let self, self.canSend(pending) else { return }
        guard let info, info.count > 0 else {
          return self.selectTarget(pending, ownerID: ownerID, runtime: runtime)
        }
        guard fallback.unsupportedItem == self.snapshots.identity(for: ownerID, information: info)
        else { return self.finish(pending, .rejected) }
        runtime.getSupportedCapabilities(on: self.queue) { [weak self] controls in
          guard let self, self.canSend(pending) else { return }
          guard !controls.capabilities.contains(.playPause) else {
            return self.finish(pending, .rejected)
          }
          self.selectTarget(pending, ownerID: ownerID, runtime: runtime)
        }
      }
    }
  }

  private func selectTarget(
    _ pending: PlayerDelivery, ownerID: String, runtime: MediaRemoteRuntime
  ) {
    runtime.getApplicationPID(on: queue) { [weak self] systemPID in
      guard let self, self.canSend(pending) else { return }
      let player = pending.player
      if pending.request.isInterruption && (systemPID <= 0 || systemPID == player.processIdentifier)
      {
        return self.finish(pending, .rejected)
      }
      if systemPID != player.processIdentifier {
        // Do not displace an unrelated process that took over after the click.
        guard
          systemPID <= 0
            || self.workspace.applications.contains(where: {
              $0.sessionID == ownerID && $0.processIdentifier == systemPID
            })
        else { return self.finish(pending, .rejected) }
        guard runtime.selectApplication(player.bundleIdentifier) else {
          return self.finish(pending, .unavailable)
        }
        pending.temporaryTarget = true
      }
      self.verifyTarget(pending, runtime: runtime)
    }
  }

  private func canSend(_ pending: PlayerDelivery) -> Bool {
    guard delivery === pending else { return false }
    guard isMonitoring(pending.generation), DispatchTime.now() < pending.deadline,
      snapshots.currentSessionID == pending.displayedID,
      workspace.applications.contains(where: { $0.sessionID == pending.player.sessionID })
    else {
      finish(pending, .rejected)
      return false
    }
    return true
  }

  private func verifyTarget(_ pending: PlayerDelivery, runtime: MediaRemoteRuntime) {
    guard canSend(pending) else { return }
    runtime.getNowPlayingClient(on: queue) { [weak self] client in
      guard let self, self.canSend(pending) else { return }
      guard let client, runtime.registeredIdentity(for: client).matches(pending.player) else {
        // Changing the route is asynchronous. Never issue a command on a
        // timer alone or assume an application with a matching name is safe.
        let retry = DispatchWorkItem { [weak self] in self?.verifyTarget(pending, runtime: runtime)
        }
        self.queue.asyncAfter(deadline: .now() + .milliseconds(20), execute: retry)
        return
      }
      self.readPlayer(client, runtime: runtime, resolveMissingTitle: true) {
        [weak self] information, transport, state in
        guard let self, self.canSend(pending) else { return }
        var encoder = MediaRemoteSnapshotEncoder()
        guard let information, let transport,
          let wire = encoder.snapshot(
            information: information, playbackState: state,
            application: pending.player, transport: transport, isSystemPlayer: false),
          let live = MediaAdapterSnapshot(propertyList: wire), pending.request.matches(live)
        else { return self.finish(pending, .rejected) }
        if let target = pending.resumeTarget {
          guard
            self.snapshots.route(
              for: target, player: runtime.registeredIdentity(for: client),
              information: information, useSystemSeek: false) == .client
          else { return self.finish(pending, .rejected) }
        }
        // An automatic pause must never use a combined toggle, even when
        // the player advertised that capability on the original page.
        if pending.request.isInterruption && !transport.supportsPause {
          return self.finish(pending, .unavailable)
        }
        guard
          let dispatch = MediaRemoteDispatch(
            playerAction: pending.request.action, transport: encoder.currentTransport)
        else { return self.finish(pending, .rejected) }
        runtime.getApplicationPID(on: self.queue) { [weak self] pid in
          guard let self, self.canSend(pending) else { return }
          guard pid == pending.player.processIdentifier,
            runtime.systemIdentity(pid: pid, client: client).matches(pending.player)
          else { return self.finish(pending, .rejected) }
          runtime.send(dispatch, to: client, on: self.queue) { [weak self] accepted in
            self?.finish(pending, accepted ? .accepted : .rejected)
          }
        }
      }
    }
  }

  private func finish(_ pending: PlayerDelivery, _ result: MediaPlayerCommand.Result) {
    guard delivery === pending else { return }
    if pending.temporaryTarget { _ = runtime?.selectApplication(nil) }
    delivery = nil
    pending.reply(result.rawValue)
    if isMonitoring(pending.generation) { scheduleRefresh(generation: pending.generation) }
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
      guard let self, self.delivery == nil, let runtime = self.runtime,
        self.monitoringClientGeneration == clientGeneration, self.acceptsClient(clientGeneration),
        self.snapshots.accepts(
          target, source: self.source, applications: self.workspace.applications)
      else {
        reply(false)
        return
      }
      let generation = self.monitoringGeneration
      if let play = self.fallback?.play,
        play.permitsResume(command, target: target, hasValue: value != nil),
        let client = self.currentClient,
        let player = runtime.registeredIdentity(for: client).application(
          in: self.workspace.applications),
        player.sessionID == target.sessionID
      {
        // Reuse the same bounded, verified route as an alternate-page Play.
        // The system selection is released on reply, timeout or disconnect.
        self.beginDelivery(play, to: player, runtime: runtime, resumeTarget: target) {
          reply($0 == MediaPlayerCommand.Result.accepted.rawValue)
        }
        return
      }
      let registered = self.currentClient != nil
      self.resolveCommandPlayer(runtime: runtime, command: command) {
        [weak self] identity, information, client, liveTransport in
        guard let self, self.isCurrent(runtime: runtime, generation: generation) else {
          reply(false)
          return
        }
        guard self.delivery == nil, DispatchTime.now() < deadline,
          registered == (self.currentClient != nil),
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
        if command == .pause {
          guard value == nil else { return reply(false) }
          dispatch = self.snapshots.interruptionDispatch(
            for: target, player: identity, information: information)
        } else if command.isItemAction {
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
        let manualToggle = command == .togglePlayPause && !target.requiresClient
        let sentAt = ContinuousClock.now
        if manualToggle && !self.snapshots.reserveToggle(at: sentAt) {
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
          if manualToggle && !accepted { self.snapshots.rejectToggle(sentAt: sentAt) }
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
    // Even a pinned player must still own the system transport at the
    // instant of an automatic pause. A client-only lookup cannot prove this.
    if command != .pause, let client = currentClient {
      let resolveMissingTitle = source.bundleIdentifier != nil || snapshots.hasMetadata
      let readItem: (MediaRemoteTransport?) -> Void = { transport in
        let finish: (NSDictionary?) -> Void = { information in
          // macOS can redirect even a client-addressed command if another
          // app owns Now Playing. Never send a stale or pinned card's action there.
          runtime.getApplicationPID(on: queue) { pid in
            let identity = runtime.registeredIdentity(for: client)
            guard identity.permitsTransport(systemPID: pid) else {
              return completion(.unidentifiedClient, nil, nil, nil)
            }
            completion(identity, information, client, transport)
          }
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
    guard delivery == nil, isMonitoring(monitoring), let runtime else { return }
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
        guard pid <= 0 || application != nil,
          MediaApplicationRole(application?.bundleIdentifier) == .player
        else {
          self.refreshInactiveClient(runtime: runtime, generation: generation)
          return
        }
        runtime.getSupportedCapabilities(on: self.queue) { [weak self] transport in
          guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
          guard transport.capabilities.contains(.playPause) else {
            var inactive = generation
            if let application {
              inactive.unsupportedItem = self.snapshots.identity(
                for: application.sessionID, information: information)
            }
            self.refreshInactiveClient(runtime: runtime, generation: inactive)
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
        var inactive = generation
        inactive.systemOwner = systemSelectedClient.flatMap {
          runtime.registeredIdentity(for: $0).application(in: self.workspace.applications)
        }
        let registered = orderedClients.map(runtime.registeredIdentity)
        let indices = self.history.candidates(
          registered, in: self.workspace.applications,
          preferred: inactive.systemOwner?.sessionID)
        self.resolveInactiveClient(
          in: indices.map { orderedClients[$0] }, registered: registered,
          at: 0,
          runtime: runtime,
          generation: inactive
        )
      }
    }
  }

  private func resolveInactiveClient(
    in clients: [AnyObject], registered: [MediaRemotePlayerIdentity],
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
          in: clients, registered: registered, at: position + 1, runtime: runtime,
          generation: generation
        )
      }
      return
    }
    resolveDormantPlayer(
      runtime: runtime, generation: generation, registered: registered)
  }

  private func checkInactiveClient(
    _ client: AnyObject, application: MediaRemoteRunningApplication,
    runtime: MediaRemoteRuntime, generation: Refresh,
    onUnsupported: @escaping () -> Void
  ) {
    readPlayer(client, runtime: runtime, resolveMissingTitle: source.bundleIdentifier != nil) {
      [weak self] information, transport, state in
      guard let self, self.isCurrent(runtime: runtime, generation: generation) else { return }
      guard let transport else { return onUnsupported() }
      let info = information ?? [:]
      self.publish(
        information: info, playbackState: state,
        application: application, transport: transport, selectedClient: client,
        generation: generation)
    }
  }

  private func readPlayer(
    _ client: AnyObject, runtime: MediaRemoteRuntime, resolveMissingTitle: Bool,
    completion: @escaping (NSDictionary?, MediaRemoteTransport?, MediaPlaybackState) -> Void
  ) {
    let queue = self.queue
    runtime.getSupportedCapabilities(for: client, on: queue) { transport in
      guard transport.capabilities.contains(.playPause) else {
        return completion(nil, nil, .unknown)
      }
      func deliver(_ info: NSDictionary?) {
        runtime.getPlaybackState(for: client, on: queue) { state in
          completion(info, transport, Self.playbackState(in: info ?? [:], clientState: state))
        }
      }
      runtime.getNowPlayingInfo(for: client, on: queue) { info in
        guard resolveMissingTitle, info?["kMRMediaRemoteNowPlayingInfoTitle"] == nil,
          info?["kMRMediaRemoteNowPlayingInfoDuration"] == nil
        else { return deliver(info) }
        runtime.getNowPlayingInfoForResolvedPlayer(for: client, on: queue) {
          deliver(($0?.count ?? 0) > 0 ? $0 : info)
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
        from: workspace.applications.filter {
          source.accepts($0.bundleIdentifier)
            && MediaApplicationRole($0.bundleIdentifier) == .player
        },
        discoveredBundleIdentifiers: source.bundleIdentifier.map { [$0] }
          ?? discoveredPlayerBundleIdentifiers,
        frontmostBundleIdentifier: workspace.frontmostBundleIdentifier,
        previouslySelectedBundleIdentifier: history.recent.first.flatMap { id in
          workspace.applications.first { $0.sessionID == id }?.bundleIdentifier
        } ?? snapshots.currentSourceBundleIdentifier,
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

  private static func playbackState(in information: NSDictionary, clientState: UInt32? = nil)
    -> MediaPlaybackState
  {
    let rate = information["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber
    return MediaRemoteDormantPlayerPolicy.playbackState(
      forPlaybackRate: rate?.finiteDoubleExcludingBoolean, clientState: clientState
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
        isSystemPlayer: selectedClient == nil, details: details, sampledAt: sampledAt
      )
    else {
      publishUnavailable(generation: generation)
      return
    }
    if snapshots.hasMetadata || (snapshots.currentDuration ?? 0) > 0 {
      if let application { history.record(application) }
      pendingDormantUpgrade?.cancel()
      pendingDormantUpgrade = nil
    }
    if selectedClient != nil, let owner = generation.systemOwner,
      let displayed = MediaAdapterSnapshot(propertyList: snapshot),
      let play = MediaPlayerCommand.fallbackPlay(for: displayed, behind: owner, source: source)
    {
      fallback = Fallback(play: play, unsupportedItem: generation.unsupportedItem)
    } else {
      fallback = nil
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
    fallback = nil
    let snapshot = snapshots.unavailable()
    client?.mediaRemoteDidUpdate(snapshot)
    scheduleAvailabilityRecovery(generation: generation.monitoring)
  }

  private func stopMonitoringOnQueue() {
    monitoringGeneration &+= 1
    if let delivery { finish(delivery, .rejected) }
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
    fallback = nil
    snapshots.resetMonitoring()
    history = MediaPlayerHistory()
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
