import AppKit
import Foundation

actor UnavailableMediaRemoteAdapter: MediaSessionAdapter {
  func start() -> MediaCompatibilityReport {
    .unavailable
  }

  func stop() {}

  func send(
    _: MediaSurfaceAction,
    to _: MediaCommandTarget
  ) -> MediaCommandDispatchResult {
    .rejected
  }
}

actor MediaRemoteAdapter: MediaSessionAdapter {
  static let serviceName = "com.apple.controlcenter.Keep3MediaService"
  private static let requestTimeout: TimeInterval = 2

  private let onSnapshot: MediaAdapterSnapshotDelivery
  private var source = MediaPlaybackSource.automatic
  private var connection: NSXPCConnection?
  private var receiver: MediaRemoteClientReceiver?
  private var connectionGeneration = MediaAdapterConnectionGeneration()
  private var connectionRecoveryPolicy =
    MediaAdapterConnectionRecoveryPolicy()
  private var connectionRecoveryTask: Task<Void, Never>?

  init(onSnapshot: @escaping MediaAdapterSnapshotDelivery = { _ in }) {
    self.onSnapshot = onSnapshot
  }

  func selectSource(_ source: MediaPlaybackSource) async {
    self.source = source
  }

  func start() async -> MediaCompatibilityReport {
    connectionRecoveryTask?.cancel()
    connectionRecoveryTask = nil
    connectionRecoveryPolicy.beginMonitoring()
    return await establishConnection()
  }

  private func establishConnection() async -> MediaCompatibilityReport {
    invalidateConnection()
    let generation = connectionGeneration.advance()

    let compatibilityRequest = OneShotRequest<MediaCompatibilityReport>()
    let connection = NSXPCConnection(serviceName: Self.serviceName)
    connection.remoteObjectInterface = MediaRemoteXPCInterface.service()
    connection.exportedInterface = MediaRemoteXPCInterface.client()

    let receiver = MediaRemoteClientReceiver(
      connectionGeneration: generation
    ) { [weak self] deliveryGeneration, snapshot in
      Task {
        await self?.receive(
          snapshot,
          from: deliveryGeneration
        )
      }
    }
    connection.exportedObject = receiver
    let connectionUnavailable: @Sendable () -> Void = { [weak self] in
      compatibilityRequest.complete(with: .unavailable)
      Task {
        await self?.connectionDidBecomeUnavailable(
          generation: generation
        )
      }
    }
    connection.interruptionHandler = connectionUnavailable
    connection.invalidationHandler = connectionUnavailable
    self.connection = connection
    self.receiver = receiver
    connection.resume()

    guard
      let service = remoteService(
        from: connection,
        onError: {
          compatibilityRequest.complete(with: .unavailable)
        }
      )
    else {
      invalidateConnection()
      return .unavailable
    }

    service.compatibilityReport { propertyList in
      compatibilityRequest.complete(
        with:
          MediaCompatibilityReport(propertyList: propertyList)
          ?? .unavailable
      )
    }

    let report = await compatibilityRequest.value(
      timeout: Self.requestTimeout,
      fallback: .unavailable
    )
    guard connectionGeneration.accepts(generation),
      connectionRecoveryPolicy.isMonitoring,
      self.connection === connection
    else {
      return .unavailable
    }
    guard report.status == .available else {
      invalidateConnection()
      return report
    }

    let workspaceContext = await Self.workspaceContext()
    let monitoringRequest = OneShotRequest<Bool>()
    service.startMonitoring(
      runningApplications:
        workspaceContext.0.map(\.propertyList) as NSArray,
      frontmostBundleIdentifier: workspaceContext.1,
      source: source.rawValue
    ) { started in
      monitoringRequest.complete(with: started)
    }
    guard
      await monitoringRequest.value(
        timeout: Self.requestTimeout,
        fallback: false
      ),
      connectionGeneration.accepts(generation),
      connectionRecoveryPolicy.isMonitoring,
      self.connection === connection
    else {
      invalidateConnection()
      return .unavailable
    }
    connectionRecoveryPolicy.didRecover()
    return report
  }

  func refreshWorkspaceContext() async {
    let workspaceContext = await Self.workspaceContext()
    guard let connection,
      let service = remoteService(from: connection)
    else {
      return
    }
    service.updateWorkspaceContext(
      runningApplications:
        workspaceContext.0.map(\.propertyList) as NSArray,
      frontmostBundleIdentifier: workspaceContext.1
    )
  }

  func otherPlayers(for sessionID: String) async -> [MediaAdapterSnapshot]? {
    guard source == .automatic, !Task.isCancelled, let connection,
      connectionRecoveryPolicy.isMonitoring
    else { return nil }
    let request = OneShotRequest<[MediaAdapterSnapshot]?>()
    guard let service = remoteService(from: connection, onError: { request.complete(with: nil) })
    else { return nil }
    service.otherPlayers(for: sessionID) { list in
      guard let items = list as? [NSDictionary], items.count <= MediaPlayerHistory.limit else {
        request.complete(with: nil)
        return
      }
      request.complete(with: items.compactMap { MediaAdapterSnapshot(propertyList: $0) })
    }
    let result = await request.value(timeout: 1, fallback: nil)
    guard !Task.isCancelled, self.connection === connection, source == .automatic else {
      return nil
    }
    return result
  }

  func stop() async {
    connectionRecoveryPolicy.endMonitoring()
    connectionRecoveryTask?.cancel()
    connectionRecoveryTask = nil
    if let connection,
      let service = remoteService(from: connection)
    {
      service.stopMonitoring()
    }
    let receiver = receiver
    invalidateConnection()
    receiver?.publishUnavailable()
  }

  func send(
    _ action: MediaSurfaceAction,
    to target: MediaCommandTarget
  ) async -> MediaCommandDispatchResult {
    guard let command = action.remoteCommand else { return .rejected }
    return await send(command, to: target)
  }

  func sendPlayerCommand(_ command: MediaPlayerCommand) async -> MediaPlayerCommand.Result {
    guard source == .automatic, !Task.isCancelled, connectionRecoveryPolicy.isMonitoring,
      let connection, let data = try? PropertyListEncoder().encode(command)
    else { return .rejected }
    let response = OneShotRequest<MediaPlayerCommand.Result>()
    guard
      let service = remoteService(from: connection, onError: { response.complete(with: .rejected) })
    else { return .rejected }
    service.sendPlayerCommand(data) { value in
      response.complete(with: MediaPlayerCommand.Result(rawValue: value) ?? .rejected)
    }
    let result = await response.value(timeout: 1.5, fallback: .rejected)
    guard !Task.isCancelled, self.connection === connection, source == .automatic else {
      return .rejected
    }
    return result
  }

  func pauseForInterruption(_ target: MediaCommandTarget) async -> Bool {
    guard !Task.isCancelled, target.requiresClient else { return false }
    return await send(MediaRemoteCommand(name: .pause, value: nil), to: target) == .accepted
  }

  private func send(
    _ command: MediaRemoteCommand, to target: MediaCommandTarget
  ) async -> MediaCommandDispatchResult {
    guard let connection,
      let service = remoteService(from: connection)
    else {
      return .rejected
    }

    let request = OneShotRequest<Bool>()
    service.sendCommand(
      command.name.rawValue,
      sessionID: target.sessionID,
      capabilityRevision: NSNumber(value: target.capabilityRevision),
      contentRevision: NSNumber(value: target.contentRevision),
      requiresClient: target.requiresClient,
      value: command.value
    ) { accepted in
      request.complete(with: accepted)
    }
    return
      await request.value(
        timeout: Self.requestTimeout,
        fallback: false
      ) ? .accepted : .rejected
  }

  private func remoteService(
    from connection: NSXPCConnection,
    onError: @escaping () -> Void = {}
  ) -> (any MediaRemoteServiceProtocol)? {
    connection.remoteObjectProxyWithErrorHandler { _ in
      onError()
    } as? MediaRemoteServiceProtocol
  }

  @MainActor
  private static func workspaceContext()
    -> ([MediaRemoteRunningApplication], String?)
  {
    let applications = NSWorkspace.shared.runningApplications.compactMap {
      application -> MediaRemoteRunningApplication? in
      guard !application.isTerminated,
        let bundleIdentifier = application.bundleIdentifier
      else {
        return nil
      }
      return MediaRemoteRunningApplication(
        processIdentifier: application.processIdentifier,
        bundleIdentifier: bundleIdentifier,
        applicationName: application.localizedName
      )
    }
    return (
      applications,
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    )
  }

  private func receive(
    _ snapshot: MediaAdapterSnapshot?,
    from generation: UInt64
  ) async {
    guard connectionGeneration.accepts(generation) else {
      return
    }
    await onSnapshot(snapshot)
  }

  private func connectionDidBecomeUnavailable(
    generation: UInt64
  ) async {
    guard connectionRecoveryPolicy.isMonitoring,
      connectionGeneration.accepts(generation)
    else {
      return
    }
    await onSnapshot(nil)
    guard connectionRecoveryPolicy.isMonitoring,
      connectionGeneration.accepts(generation)
    else {
      return
    }
    invalidateConnection()
    scheduleConnectionRecovery()
  }

  private func scheduleConnectionRecovery() {
    guard connectionRecoveryTask == nil,
      let delay = connectionRecoveryPolicy.nextRetryDelay()
    else {
      return
    }
    connectionRecoveryTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(delay))
      } catch {
        return
      }
      await self?.performConnectionRecovery()
    }
  }

  private func performConnectionRecovery() async {
    connectionRecoveryTask = nil
    guard connectionRecoveryPolicy.isMonitoring else {
      return
    }
    let report = await establishConnection()
    guard connectionRecoveryPolicy.isMonitoring,
      report.status != .available
    else {
      return
    }
    scheduleConnectionRecovery()
  }

  private func invalidateConnection() {
    connectionGeneration.invalidate()
    let connection = connection
    self.connection = nil
    receiver = nil
    connection?.interruptionHandler = nil
    connection?.invalidationHandler = nil
    connection?.invalidate()
  }
}

private final class MediaRemoteClientReceiver: NSObject,
  MediaRemoteClientProtocol, @unchecked Sendable
{
  private let lock = NSLock()
  private let connectionGeneration: UInt64
  private let onUpdate: @Sendable (UInt64, MediaAdapterSnapshot?) -> Void
  private var didPublishUnavailable = false
  private var retainedArtwork: MediaArtworkPayload?

  init(
    connectionGeneration: UInt64,
    onUpdate: @escaping @Sendable (UInt64, MediaAdapterSnapshot?) -> Void
  ) {
    self.connectionGeneration = connectionGeneration
    self.onUpdate = onUpdate
  }

  func mediaRemoteDidUpdate(_ propertyList: NSDictionary) {
    let snapshot = lock.withLock { () -> MediaAdapterSnapshot? in
      didPublishUnavailable = false
      guard propertyList["isPresent"] as? Bool == true else {
        retainedArtwork = nil
        return nil
      }
      let artworkUpdate =
        (propertyList["artworkUpdate"] as? String)
        .flatMap(MediaArtworkWireUpdate.init(rawValue:))
        ?? (propertyList["artworkData"] is Data ? .replace : .clear)
      guard
        let snapshot = MediaAdapterSnapshot(
          propertyList: propertyList,
          retainedArtwork: retainedArtwork
        )
      else {
        return nil
      }
      switch artworkUpdate {
      case .unchanged:
        break
      case .replace:
        retainedArtwork = snapshot.session.artworkData.map {
          MediaArtworkPayload(
            data: $0,
            mimeType: snapshot.session.artworkMIMEType
          )
        }
      case .clear:
        retainedArtwork = nil
      }
      return snapshot
    }
    onUpdate(connectionGeneration, snapshot)
  }

  func publishUnavailable() {
    let shouldPublish = lock.withLock {
      guard !didPublishUnavailable else {
        return false
      }
      didPublishUnavailable = true
      retainedArtwork = nil
      return true
    }
    guard shouldPublish else {
      return
    }
    onUpdate(connectionGeneration, nil)
  }
}

struct MediaRemoteCommand {
  let name: MediaRemoteCommandName
  let value: NSNumber?
}

extension MediaSurfaceAction {
  var remoteCommand: MediaRemoteCommand? {
    switch self {
    case .openPlayer:
      return nil
    case .previous:
      return MediaRemoteCommand(name: .previous, value: nil)
    case .togglePlayPause:
      return MediaRemoteCommand(name: .togglePlayPause, value: nil)
    case .next:
      return MediaRemoteCommand(name: .next, value: nil)
    case .seek(let time):
      guard time.isFinite, time >= 0 else {
        return nil
      }
      return MediaRemoteCommand(
        name: .seek,
        value: NSNumber(value: time)
      )
    case .setPlaybackRate(let rate):
      guard (0.1...8).contains(rate) else { return nil }
      return .init(name: .playbackRate, value: NSNumber(value: rate))
    case .skipForward(let interval), .skipBackward(let interval):
      guard (1...600).contains(interval) else { return nil }
      return .init(
        name: self == .skipForward(by: interval) ? .skipForward : .skipBackward,
        value: NSNumber(value: interval))
    case .shuffle:
      return MediaRemoteCommand(name: .shuffle, value: nil)
    case .repeatMode:
      return MediaRemoteCommand(name: .repeatMode, value: nil)
    case .favorite:
      return .init(name: .favorite, value: nil)
    case .repeatOne:
      return .init(name: .repeatOne, value: nil)
    case .hideSource, .copySource:
      return nil
    }
  }
}

private final class OneShotRequest<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value, Never>?
  private var result: Value?
  private var hasCompleted = false

  func value(
    timeout: TimeInterval,
    fallback: Value
  ) async -> Value {
    let timeoutWorkItem = DispatchWorkItem { [weak self] in
      self?.complete(with: fallback)
    }
    DispatchQueue.global(qos: .utility).asyncAfter(
      deadline: .now() + timeout,
      execute: timeoutWorkItem
    )

    let resolved: Value = await withCheckedContinuation { continuation in
      let existing = lock.withLock { () -> Value? in
        guard hasCompleted else {
          self.continuation = continuation
          return nil
        }
        return result
      }
      if let existing {
        continuation.resume(returning: existing)
      }
    }
    timeoutWorkItem.cancel()
    return resolved
  }

  func complete(with result: Value) {
    let continuation = lock.withLock {
      () -> CheckedContinuation<Value, Never>? in
      guard !hasCompleted else {
        return nil
      }
      hasCompleted = true
      self.result = result
      let pendingContinuation = self.continuation
      self.continuation = nil
      return pendingContinuation
    }
    continuation?.resume(returning: result)
  }
}
