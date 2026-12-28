import AppKit

/// The system transport and the card being inspected are independent. All
/// secondary snapshots are local to one subscription and one running process.
struct MediaPlayerSelection: Equatable, Sendable {
  let primary: MediaSessionSnapshot
  let pageIDs: [String]
  let alternate: MediaSessionSnapshot?

  var isBusy = false
  var commandFailed = false

  var controls: Set<MediaCapability> {
    guard let alternate else { return [] }
    if alternate.playbackState == .unknown { return [.playPause] }
    return alternate.session.capabilities.intersection([.previous, .playPause, .next])
  }

  func command(for action: MediaSurfaceAction) -> MediaPlayerCommand? {
    guard !isBusy, let alternate else { return nil }
    let operation: MediaPlayerCommand.Action
    if alternate.playbackState == .unknown, action == .togglePlayPause {
      // On a recently closed registration only a verified Play can be safe.
      operation = .play
    } else {
      guard let choice = MediaPlayerCommand.Action(action: action, state: alternate.playbackState)
      else { return nil }
      operation = choice
    }
    guard controls.contains(operation.capability) else { return nil }
    return .init(ownerID: primary.session.sessionID, player: alternate.session, action: operation)
  }

  var displayed: MediaSessionSnapshot { alternate ?? primary }
  var isBrowsing: Bool { alternate != nil }
}

struct MediaPlayerCatalog {
  private(set) var primary: MediaSessionSnapshot?
  private var others: [MediaSessionSnapshot] = []
  private var selectedID: String?
  private var visibleOrder: [String] = []
  private var revision: UInt64 = 0

  var alternate: MediaSessionSnapshot? {
    others.first { $0.session.sessionID == selectedID }
  }

  var selection: MediaPlayerSelection? {
    guard let primary, !others.isEmpty else { return nil }
    let active = [primary.session.sessionID] + others.map(\.session.sessionID)
    guard !visibleOrder.isEmpty else {
      return MediaPlayerSelection(primary: primary, pageIDs: active, alternate: alternate)
    }
    let current = Set(active)
    let previous = Set(visibleOrder)
    let pages =
      visibleOrder.filter { current.contains($0) } + active.filter { !previous.contains($0) }
    return MediaPlayerSelection(primary: primary, pageIDs: pages, alternate: alternate)
  }

  mutating func follow(_ next: MediaSessionSnapshot?) {
    guard let next, next.session.processIdentifier != nil,
      MediaApplicationRole(next.session.sourceBundleIdentifier) == .player
    else {
      self = .init()
      return
    }
    if next.subscriptionEpoch != primary?.subscriptionEpoch { self = .init() }
    if let previous = primary, previous.session.sessionID != next.session.sessionID {
      others.removeAll { $0.session.sessionID == next.session.sessionID }
      if previous.session.hasPlayableItem {
        // Do not extrapolate a retired player's clock or assume it paused.
        others.insert(
          .init(
            session: previous.session,
            playbackState: previous.playbackState == .paused ? .paused : .unknown,
            subscriptionEpoch: previous.subscriptionEpoch,
            capabilityRevision: previous.capabilityRevision,
            contentRevision: previous.contentRevision,
            artworkRevision: previous.artworkRevision, isSystemPlayer: false), at: 0)
      }
      others = Array(others.prefix(MediaPlayerHistory.limit))
      if selectedID == next.session.sessionID { selectedID = nil }
    }
    primary = next
  }

  mutating func prune(
    policy: MediaSourcePolicy, frontmost: String?, running: (MediaSession) -> Bool
  ) {
    guard policy.source == .automatic, policy.isMediaFirstEnabled else {
      self = .init()
      return
    }
    others.removeAll {
      !policy.allows($0.session, frontmostBundleIdentifier: frontmost) || !running($0.session)
    }
    if alternate == nil { selectedID = nil }
  }

  /// A refresh cannot replace the primary, cross a restart, or make an
  /// unverified client a system target. Stale display data is never actionable.
  mutating func merge(
    _ players: [MediaAdapterSnapshot], for sessionID: String, epoch: UInt64,
    policy: MediaSourcePolicy, frontmost: String?, running: (MediaSession) -> Bool
  ) {
    guard let primary, primary.session.sessionID == sessionID, primary.subscriptionEpoch == epoch,
      policy.source == .automatic, policy.isMediaFirstEnabled
    else { return }
    prune(policy: policy, frontmost: frontmost, running: running)
    var seen = Set([sessionID])
    var fresh: [MediaSessionSnapshot] = []
    for item in players.prefix(MediaPlayerHistory.limit) {
      let session = item.session
      guard session.processIdentifier != nil, !item.isSystemPlayer,
        item.playbackState == .paused || item.playbackState == .playing,
        session.hasPlayableItem, running(session),
        policy.allows(session, frontmostBundleIdentifier: frontmost),
        seen.insert(session.sessionID).inserted
      else { continue }
      let old = others.first { $0.session.sessionID == session.sessionID }
      let updated = session.reusingCover(from: old?.session)
      let sameItem =
        old?.session.title == session.title && old?.session.artist == session.artist
        && old?.session.album == session.album && old?.session.duration == session.duration
      revision =
        max(
          revision, old?.contentRevision ?? 0, old?.capabilityRevision ?? 0,
          old?.artworkRevision ?? 0) &+ 1
      fresh.append(
        .init(
          session: updated, playbackState: item.playbackState, subscriptionEpoch: epoch,
          capabilityRevision: old?.session.capabilities == updated.capabilities
            ? old?.capabilityRevision ?? revision : revision,
          contentRevision: sameItem ? old?.contentRevision ?? revision : revision,
          artworkRevision: old?.session.artworkData == updated.artworkData
            ? old?.artworkRevision ?? revision : revision, isSystemPlayer: false))
    }
    // A player can drop its registration while paused. Keep the card for
    // that process only, without granting transport based on old metadata.
    for old in others where !seen.contains(old.session.sessionID) {
      // A closed document or browser tab must not linger as a playable card
      // just because QuickTime or the browser itself is still running.
      guard old.session.metadata.kind != .video,
        old.session.sourceBundleIdentifier != "com.apple.QuickTimePlayerX",
        !old.session.metadata.isLive
      else { continue }
      fresh.append(
        .init(
          session: old.session, playbackState: .unknown, subscriptionEpoch: epoch,
          capabilityRevision: old.capabilityRevision, contentRevision: old.contentRevision,
          artworkRevision: old.artworkRevision, isSystemPlayer: false))
    }
    others = Array(fresh.prefix(MediaPlayerHistory.limit))
    if alternate == nil { selectedID = nil }
  }

  @discardableResult
  mutating func select(_ id: String?) -> Bool {
    guard let id else {
      selectedID = nil
      return true
    }
    guard let selection, id != selection.primary.session.sessionID, selection.pageIDs.contains(id)
    else {
      selectedID = nil
      return false
    }
    // Once paging starts, owner changes and directory refreshes must not
    // reshuffle the remaining players in this pass through the components.
    visibleOrder = selection.pageIDs
    selectedID = id
    return true
  }

  mutating func collapse() {
    selectedID = nil
    visibleOrder = []
  }
}

/// Discovery runs only while the media pane is expanded. It never selects
/// a system player and never drives interruption, lock or media-key policy.
@MainActor
final class MediaPlayerBrowser {
  typealias IsRunning = (MediaSession) -> Bool
  private let adapter: any MediaSessionAdapter
  private let isRunning: IsRunning
  private let menu: PlayerPlaybackMenu.Perform
  private let onChange: () -> Void
  private var catalog = MediaPlayerCatalog()
  private var policy = MediaSourcePolicy()
  private var frontmost: String?
  private var expanded = false
  private var query: Task<Void, Never>?
  private var failureNotice: Task<Void, Never>?
  private var transport: Task<Void, Never>?
  private var refreshPending = false
  private var nextPageRefresh = ContinuousClock.now

  init(
    adapter: any MediaSessionAdapter,
    menu: @escaping PlayerPlaybackMenu.Perform = PlayerPlaybackMenu.perform,
    isRunning: @escaping IsRunning = { session in
      guard let pid = session.processIdentifier,
        let app = NSRunningApplication(processIdentifier: pid)
      else { return false }
      return !app.isTerminated && app.bundleIdentifier == session.sourceBundleIdentifier
    }, onChange: @escaping () -> Void
  ) {
    self.adapter = adapter
    self.menu = menu
    self.isRunning = isRunning
    self.onChange = onChange
  }

  var selection: MediaPlayerSelection? {
    guard expanded, var value = catalog.selection else { return nil }
    value.commandFailed = failureNotice != nil
    value.isBusy = transport != nil
    return value
  }

  func update(
    _ snapshot: MediaSessionSnapshot?, policy: MediaSourcePolicy, frontmost: String?
  ) {
    let policyChanged =
      policy != self.policy || (policy.hidesFrontmostSource && frontmost != self.frontmost)
    self.policy = policy
    self.frontmost = frontmost
    guard let snapshot, policy.source == .automatic,
      policy.allows(snapshot, frontmostBundleIdentifier: frontmost)
    else {
      reset()
      return
    }
    let changed =
      catalog.primary?.session.sessionID != snapshot.session.sessionID
      || catalog.primary?.subscriptionEpoch != snapshot.subscriptionEpoch
    let previous = catalog.alternate
    catalog.follow(snapshot)
    catalog.prune(policy: policy, frontmost: frontmost, running: isRunning)
    if changed { cancelQuery() }
    if previous?.session.sessionID != catalog.alternate?.session.sessionID {
      cancelControl()
    }
    if changed || policyChanged { refresh() }
  }

  func setExpanded(_ showing: Bool) {
    guard showing != expanded else { return }
    expanded = showing
    if showing {
      catalog.prune(policy: policy, frontmost: frontmost, running: isRunning)
      refresh()
    } else {
      cancelQuery()
      cancelControl()
      catalog.collapse()
    }
  }

  func reset() {
    setExpanded(false)
    catalog = .init()
  }

  /// Reconcile the expanded page synchronously before rendering any controls.
  /// Nil follows the primary. Only asynchronous changes request another render.
  @discardableResult
  func select(_ id: String?) -> Bool {
    guard id != catalog.alternate?.session.sessionID else { return true }
    guard expanded else { return false }
    catalog.prune(policy: policy, frontmost: frontmost, running: isRunning)
    cancelControl()
    guard catalog.select(id) else { return false }
    if catalog.alternate != nil {
      // A fast pass through ten pages should reuse the directory fetched
      // on expansion. Player and workspace notifications still refresh immediately.
      if query == nil && ContinuousClock.now >= nextPageRefresh { refresh() }
    }
    return true
  }

  /// Coalesce overlapping player and workspace notifications. A slow reply
  /// from an old owner must never update the next owner's card list.
  func refresh() {
    guard expanded, let primary = catalog.primary else { return }
    guard query == nil else {
      refreshPending = true
      return
    }
    let id = primary.session.sessionID
    let epoch = primary.subscriptionEpoch
    query = Task { [weak self, adapter] in
      let players = await adapter.otherPlayers(for: id)
      guard let self, !Task.isCancelled, self.expanded,
        self.catalog.primary?.session.sessionID == id,
        self.catalog.primary?.subscriptionEpoch == epoch
      else { return }
      self.query = nil
      let before = self.selection
      if let players {
        self.nextPageRefresh = .now + .seconds(1)
        self.catalog.merge(
          players, for: id, epoch: epoch, policy: self.policy, frontmost: self.frontmost,
          running: self.isRunning)
      } else {
        self.catalog.prune(policy: self.policy, frontmost: self.frontmost, running: self.isRunning)
      }
      if before?.alternate?.playbackState != self.catalog.alternate?.playbackState
        || before?.alternate?.contentRevision != self.catalog.alternate?.contentRevision
        || before?.alternate?.capabilityRevision != self.catalog.alternate?.capabilityRevision
      {
        self.cancelControl()
      }
      if before != self.selection { self.onChange() }
      if self.refreshPending {
        self.refreshPending = false
        self.refresh()
      }
    }
  }

  func perform(_ action: MediaSurfaceAction) {
    guard let selection, let card = selection.alternate, isRunning(card.session),
      let command = selection.command(for: action)
    else { return }
    cancelControl()
    transport = Task { [weak self, adapter, menu] in
      guard !Task.isCancelled else { return }
      let result = await adapter.sendPlayerCommand(command)
      guard let self, !Task.isCancelled else { return }
      guard self.isRunning(card.session),
        self.catalog.alternate?.session.sessionID == command.sessionID
      else {
        self.catalog.prune(policy: self.policy, frontmost: self.frontmost, running: self.isRunning)
        self.transport = nil
        self.onChange()
        return
      }
      let sent: Bool
      if result == .unavailable {
        sent = await menu(command.action, card)
      } else {
        sent = result == .accepted
      }
      guard !Task.isCancelled else { return }
      if sent {
        // The helper has already released its short-lived selection.
        // The next native publication decides which player is now primary.
        await adapter.refreshWorkspaceContext()
        guard !Task.isCancelled else { return }
      } else {
        self.failureNotice = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          self?.failureNotice = nil
          self?.onChange()
        }
      }
      self.transport = nil
      self.onChange()
      self.refresh()
    }
    onChange()
  }

  private func cancelControl() {
    failureNotice?.cancel()
    failureNotice = nil
    transport?.cancel()
    transport = nil
  }

  private func cancelQuery() {
    query?.cancel()
    query = nil
    refreshPending = false
  }
}
