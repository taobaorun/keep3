import Foundation

enum MediaCommandDispatchResult: Equatable, Sendable {
  case rejected
  case accepted
  case confirmed
}

struct ConfirmedMediaTrackChange: Equatable, Sendable {
  let direction: MediaTrackDirection
  let snapshot: MediaSessionSnapshot
}

protocol MediaCommandSending: Sendable {
  func send(
    _ action: MediaSurfaceAction,
    to target: MediaCommandTarget
  ) async -> MediaCommandDispatchResult
}

@MainActor
final class MediaCommandCoordinator {
  private static let confirmationTimeout: TimeInterval = 2

  private struct PendingCommand: Equatable {
    let token: UUID
    let action: MediaSurfaceAction
    let sessionID: String
    let subscriptionEpoch: UInt64
    let capabilityRevision: UInt64
    let contentRevisionBeforeDispatch: UInt64
    var hasBeenAccepted = false
    var candidateSnapshot: MediaSessionSnapshot?

    // The scrubber serializes its own releases. Disabling it while waiting
    // for a transport reply would swallow the user's next drag.
    var disablesControls: Bool {
      if case .seek = action { return false }
      return true
    }

    var requiresTrackConfirmation: Bool {
      action == .previous || action == .next
    }
  }

  private let sender: any MediaCommandSending
  private let requiresClient: Bool
  private let scheduler: any AppTimerScheduling
  private let onPendingActionChange: (MediaSurfaceAction?) -> Void
  private let onConfirmedTrackChange: (ConfirmedMediaTrackChange) -> Void
  private var currentSnapshot: MediaSessionSnapshot?
  private var isMediaActive = false
  private var pending: PendingCommand?
  private var timeout: (any AppTimerCancellation)?
  private var lastCompletedToken: UUID?
  private var afterSeek: CheckedContinuation<Bool, Never>?

  init(
    sender: any MediaCommandSending,
    requiresClient: Bool = false,
    scheduler: any AppTimerScheduling =
      TaskAppTimerScheduler(),
    onPendingActionChange: @escaping (MediaSurfaceAction?) -> Void = {
      _ in
    },
    onConfirmedTrackChange: @escaping (ConfirmedMediaTrackChange) -> Void = {
      _ in
    }
  ) {
    self.sender = sender
    self.requiresClient = requiresClient
    self.scheduler = scheduler
    self.onPendingActionChange = onPendingActionChange
    self.onConfirmedTrackChange = onConfirmedTrackChange
  }

  var pendingAction: MediaSurfaceAction? {
    pending?.action
  }

  func updateContext(
    snapshot: MediaSessionSnapshot?,
    isMediaActive: Bool
  ) {
    guard isMediaActive, let snapshot else {
      currentSnapshot = snapshot
      self.isMediaActive = false
      clearPending()
      return
    }

    if invalidatesPending(snapshot) { clearPending() }
    currentSnapshot = snapshot
    self.isMediaActive = true
  }

  @discardableResult
  func perform(
    _ action: MediaSurfaceAction, willSend: @MainActor () -> Void = {},
    revalidate: () -> Bool = { true }
  ) async -> Bool {
    guard isMediaActive, let original = currentSnapshot, supports(action, in: original.session)
    else { return false }

    // A seek may still be pending when another panel or a transport button
    // sends an action. Keep only the most recent follow-up.
    // An ordinary reply (even a rejection) releases it. Losing the track,
    // control permission or active session must discard it instead.
    if case .seek = pending?.action {
      let released = await withCheckedContinuation { next in
        afterSeek?.resume(returning: false)
        afterSeek = next
      }
      guard released, let latest = currentSnapshot,
        sameSeekTarget(original, latest), revalidate()
      else { return false }
    }
    guard !Task.isCancelled, isMediaActive, pending == nil, let snapshot = currentSnapshot,
      supports(action, in: snapshot.session)
    else { return false }

    let command = PendingCommand(
      token: UUID(),
      action: action,
      sessionID: snapshot.session.sessionID,
      subscriptionEpoch: snapshot.subscriptionEpoch,
      capabilityRevision: snapshot.capabilityRevision,
      contentRevisionBeforeDispatch: snapshot.contentRevision
    )
    lastCompletedToken = nil
    pending = command
    if command.disablesControls { onPendingActionChange(action) }

    willSend()
    let result = await sender.send(
      action,
      to: MediaCommandTarget(
        sessionID: command.sessionID, capabilityRevision: command.capabilityRevision,
        contentRevision: command.contentRevisionBeforeDispatch, requiresClient: requiresClient)
    )
    guard pending?.token == command.token else {
      return lastCompletedToken == command.token
    }

    if case .seek = action {
      clearPending(releaseFollowUp: true)
      return result != .rejected
    }

    switch result {
    case .rejected:
      clearPending()
      return false
    case .confirmed:
      guard command.requiresTrackConfirmation else {
        complete(command)
        return true
      }
      pending?.hasBeenAccepted = true
      if let candidateSnapshot = pending?.candidateSnapshot {
        complete(command, confirmedSnapshot: candidateSnapshot)
      } else {
        scheduleTimeout(for: command)
      }
      return true
    case .accepted:
      guard command.requiresTrackConfirmation else {
        clearPending()
        return true
      }
      pending?.hasBeenAccepted = true
      if let candidateSnapshot = pending?.candidateSnapshot {
        complete(command, confirmedSnapshot: candidateSnapshot)
        return true
      }
      scheduleTimeout(for: command)
      return true
    }
  }

  func receive(_ snapshot: MediaSessionSnapshot) {
    defer {
      currentSnapshot = snapshot
    }
    guard isMediaActive, let pending,
      pending.requiresTrackConfirmation,
      snapshot.subscriptionEpoch == pending.subscriptionEpoch,
      snapshot.session.sessionID == pending.sessionID,
      snapshot.capabilityRevision == pending.capabilityRevision,
      snapshot.contentRevision > pending.contentRevisionBeforeDispatch
    else {
      if invalidatesPending(snapshot) { clearPending() }
      return
    }

    guard pending.hasBeenAccepted else {
      self.pending?.candidateSnapshot = snapshot
      return
    }
    complete(pending, confirmedSnapshot: snapshot)
  }

  private func invalidatesPending(_ snapshot: MediaSessionSnapshot) -> Bool {
    guard let pending, let currentSnapshot else { return false }
    if case .seek = pending.action { return !sameSeekTarget(currentSnapshot, snapshot) }
    return snapshot.subscriptionEpoch != pending.subscriptionEpoch
      || snapshot.session.sessionID != pending.sessionID
      || snapshot.capabilityRevision != pending.capabilityRevision
  }

  private func sameSeekTarget(_ a: MediaSessionSnapshot, _ b: MediaSessionSnapshot) -> Bool {
    a.subscriptionEpoch == b.subscriptionEpoch && a.session.sessionID == b.session.sessionID
      && a.capabilityRevision == b.capabilityRevision && a.contentRevision == b.contentRevision
      && a.session.sourceBundleIdentifier == b.session.sourceBundleIdentifier
      && a.session.duration == b.session.duration && a.playbackState == b.playbackState
      && a.session.playbackRate == b.session.playbackRate && b.session.capabilities.contains(.seek)
  }

  func cancel() {
    isMediaActive = false
    currentSnapshot = nil
    clearPending()
  }

  private func supports(
    _ action: MediaSurfaceAction,
    in session: MediaSession
  ) -> Bool {
    let requiredCapability: MediaCapability?
    switch action {
    case .openPlayer:
      return false
    case .previous:
      requiredCapability = .previous
    case .togglePlayPause:
      requiredCapability = .playPause
    case .next:
      requiredCapability = .next
    case .seek(let time):
      guard time.isFinite, time >= 0, !session.metadata.isLive,
        let duration = session.duration, duration > 0, time <= duration
      else { return false }
      requiredCapability = .seek
    case .setPlaybackRate(let rate):
      return session.capabilities.contains(.playbackRate) && session.playbackRates.contains(rate)
    case .skipForward(let interval):
      return session.capabilities.contains(.skipForward) && interval == session.skipForwardInterval
    case .skipBackward(let interval):
      return session.capabilities.contains(.skipBackward)
        && interval == session.skipBackwardInterval
    case .favorite:
      return !requiresClient && session.capabilities.contains(.favorite)
        && session.metadata.isFavorite != nil
    case .shuffle:
      requiredCapability = .shuffle
    case .repeatMode:
      requiredCapability = .repeatMode
    case .repeatOne:
      return !requiresClient && session.capabilities.contains(.repeatOne)
        && session.metadata.repeatMode != nil
    case .hideSource, .copySource:
      return false
    }
    return requiredCapability.map(session.capabilities.contains) ?? false
  }

  private func complete(
    _ command: PendingCommand,
    confirmedSnapshot: MediaSessionSnapshot? = nil
  ) {
    guard pending?.token == command.token else {
      return
    }
    lastCompletedToken = command.token
    clearPending()
    if command.requiresTrackConfirmation {
      guard let confirmedSnapshot,
        let direction = trackDirection(for: command.action)
      else {
        return
      }
      onConfirmedTrackChange(
        ConfirmedMediaTrackChange(
          direction: direction,
          snapshot: confirmedSnapshot
        )
      )
    }
  }

  private func trackDirection(
    for action: MediaSurfaceAction
  ) -> MediaTrackDirection? {
    switch action {
    case .previous:
      .previous
    case .next:
      .next
    default:
      nil
    }
  }

  private func scheduleTimeout(for command: PendingCommand) {
    timeout?.cancel()
    timeout = scheduler.schedule(after: Self.confirmationTimeout) {
      [weak self] in
      guard self?.pending?.token == command.token else {
        return
      }
      self?.clearPending()
    }
  }

  private func clearPending(releaseFollowUp: Bool = false) {
    let hadPending = pending?.disablesControls == true
    timeout?.cancel()
    timeout = nil
    pending = nil
    afterSeek?.resume(returning: releaseFollowUp)
    afterSeek = nil
    if hadPending {
      onPendingActionChange(nil)
    }
  }
}
