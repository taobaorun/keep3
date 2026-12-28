import Foundation
import Testing

@testable import Keep3

@MainActor
struct MediaInterruptionTests {
  private final class Audio: MediaAudioObserving {
    var frontmostBundleID: String?
    var active = Set<MediaAudioStream>()
    var change: ((Set<MediaAudioStream>) -> Void)?
    private(set) var starts = 0

    func start(onChange: @escaping (Set<MediaAudioStream>) -> Void) {
      starts += 1
      change = onChange
      onChange(active)
    }

    func publish(_ streams: Set<MediaAudioStream>) {
      active = streams
      change?(streams)
    }

    func isActive(_ stream: MediaAudioStream) -> Bool { active.contains(stream) }
    func stop() { change = nil }
  }

  private final class Clock: AppTimerScheduling {
    private final class Cancellation: AppTimerCancellation {
      func cancel() {}  // Deliberately deliver stale callbacks too.
    }
    var actions: [(TimeInterval, @MainActor () -> Void)] = []
    func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
      -> any AppTimerCancellation
    {
      actions.append((delay, action))
      return Cancellation()
    }

    func fire() {
      let due = actions
      actions.removeAll()
      for (_, action) in due { action() }
    }
  }

  private let audio = Audio()
  private let clock = Clock()
  private let music = "com.apple.Music"
  private let video = MediaAudioStream(
    pid: 102, bundleID: "com.apple.QuickTimePlayerX", direction: .output)
  private let ding = MediaAudioStream(
    pid: 103, bundleID: "dd.work.exclusive4antding", direction: .output)
  private let voice = MediaAudioStream(
    pid: 103, bundleID: "dd.work.exclusive4antding", direction: .input)
  private func snapshot(
    _ state: MediaPlaybackState = .playing, id: String? = "com.apple.Music", pid: Int32 = 101,
    epoch: UInt64 = 1, revision: UInt64 = 1, controls: [String] = ["playPause"]
  ) throws -> MediaSessionSnapshot {
    let session = try #require(
      MediaSession.normalize(
        .init(
          sessionID: id.map { "\($0):\(pid)" } ?? "media:global", sourceBundleIdentifier: id,
          title: "Test", artist: nil, duration: 90, progress: 15, capabilities: controls)))
    return .init(
      session: session, playbackState: state, subscriptionEpoch: epoch,
      capabilityRevision: 1, contentRevision: revision)
  }

  @Test func handoffOnlyPausesTheSamePlayingItemAfterAnAutomaticTransfer() throws {
    let before = try snapshot()
    let original = try #require(MediaInterruptionCoordinator.Player(before))
    let owner = try snapshot(id: video.bundleID, pid: video.pid)
    let request = try #require(original.pauseAfterHandoff(to: owner, source: .automatic))
    #expect(request.isInterruption)
    #expect(request.action == .pause)
    #expect(request.ownerID == owner.session.sessionID)
    #expect(request.sessionID == before.session.sessionID)
    #expect(original.pauseAfterHandoff(to: before, source: .automatic) == nil)
    for option: MediaPlaybackSource in [.system, .music, .spotify] {
      #expect(original.pauseAfterHandoff(to: owner, source: option) == nil)
    }
    for replacement in [
      try snapshot(.paused, id: video.bundleID, pid: video.pid),
      try snapshot(id: video.bundleID, pid: video.pid, epoch: 2),
      try snapshot(id: "com.apple.FaceTime", pid: 400),
    ] {
      #expect(original.pauseAfterHandoff(to: replacement, source: .automatic) == nil)
    }
    for state: MediaPlaybackState in [.playing, .paused, .unknown] {
      let live = MediaAdapterSnapshot(
        session: before.session, playbackState: state,
        capabilityRevision: 1, contentRevision: 1, isSystemPlayer: false)
      #expect(request.matches(live) == (state == .playing))
    }
  }

  @Test func onlyANewSustainedOutputInterruptsOnce() throws {
    var pauses = [MediaCommandTarget]()
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) {
      pauses.append($0.target)
    }
    audio.active = [video]
    try coordinator.update(snapshot(), policy: .init(source: .music))
    audio.publish([video, ding])
    audio.publish([video])
    clock.fire()
    #expect(pauses.isEmpty)
    audio.publish([])
    audio.publish([ding])
    try coordinator.update(snapshot(revision: 2), policy: .init(source: .music))
    #expect(audio.starts == 1)
    clock.fire()
    audio.publish([ding, voice])
    audio.publish([])
    clock.fire()
    #expect(
      pauses == [
        .init(
          sessionID: "com.apple.Music:101", capabilityRevision: 1,
          contentRevision: 2, requiresClient: true)
      ])
  }

  @Test(arguments: [
    "com.apple.avconferenced", "com.apple.FaceTime",
    "com.apple.telephonyutilities.callservicesd", "com.apple.Phone",
    "dd.work.exclusive4antding", "com.alibaba.DingTalkMac",
    "5ZSL2CJU2T.com.dingtalk.meeting",
  ])
  func aCallCanStartBeforeTheOtherPartySpeaks(_ id: String) throws {
    var count = 0
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) { _ in
      count += 1
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([.init(pid: 205, bundleID: id, direction: .input)])
    let delay = try #require(clock.actions.first?.0)
    #expect(delay < 0.5)
    clock.fire()
    #expect(count == 1)
  }

  @Test func ignoresTheSourceItsHelpersOwnCuesAndUnrelatedRecording() throws {
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) { _ in
      Issue.record("Unexpected pause")
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([
      .init(pid: 101, bundleID: "", direction: .output),
      .init(pid: 1011, bundleID: "com.apple.Music.helper", direction: .output),
      .init(pid: 1012, bundleID: "com.apple.Music", direction: .output),
      .init(pid: getpid(), bundleID: "", direction: .output),
      .init(pid: 1013, bundleID: "dev.keep3.Keep3", direction: .output),
      .init(pid: 1014, bundleID: "com.apple.notificationcenterui", direction: .output),
      .init(pid: 1015, bundleID: "org.example.Recorder", direction: .input),
    ])
    #expect(clock.actions.isEmpty)
    let webKit = MediaAudioStream(pid: 201, bundleID: "com.apple.WebKit.GPU", direction: .output)
    #expect(webKit.interruptionDelay(for: "com.apple.Safari", pid: 122) == nil)
  }

  @Test func rejectsStaleCallbacksAndDoesNotFightManualResume() throws {
    var count = 0
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) { _ in
      count += 1
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([ding])
    audio.active = []  // A process can disappear without a stop notification.
    clock.fire()
    #expect(count == 0)
    audio.publish([])
    audio.publish([voice])
    try coordinator.update(snapshot(.paused), policy: .init())
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([voice])
    clock.fire()
    #expect(count == 0)
    audio.publish([])
    audio.publish([voice, ding])
    clock.fire()
    #expect(count == 1)
    try coordinator.update(snapshot(.paused), policy: .init())
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([voice, ding])
    audio.publish([])
    clock.fire()
    #expect(count == 1)
  }

  @Test func ignoresIneligiblePlayersAndCancelsOnStop() throws {
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) { _ in
      Issue.record("Unexpected pause")
    }
    for state: MediaPlaybackState in [.paused, .stopped, .unknown, .interrupted] {
      try coordinator.update(snapshot(state), policy: .init())
    }
    try coordinator.update(snapshot(id: nil), policy: .init())
    try coordinator.update(snapshot(pid: 0), policy: .init())
    try coordinator.update(snapshot(controls: []), policy: .init())
    try coordinator.update(snapshot(), policy: .init(source: .spotify))
    try coordinator.update(snapshot(), policy: .init(suppressedBundleIdentifiers: [music]))
    try coordinator.update(snapshot(), policy: .init(isMediaFirstEnabled: false))
    #expect(audio.starts == 0)
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([ding])
    coordinator.stop()
    #expect(audio.change == nil)
    clock.fire()
  }

  @Test func aLateNotificationCannotPauseTheNewOwner() throws {
    var targets = [String]()
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) {
      targets.append($0.bundleID)
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([ding])
    try coordinator.update(snapshot(id: video.bundleID, pid: video.pid), policy: .init())
    audio.publish([video, ding])
    clock.fire()
    #expect(targets == [music])
  }

  @Test func aRejectedPauseDoesNotBlockFutureInterruptions() throws {
    var requests = [MediaInterruptionCoordinator.Player]()
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) {
      requests.append($0)
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([video])
    coordinator.pauseFailed(for: try #require(requests.first))
    audio.publish([video])
    #expect(requests.count == 1)
    audio.publish([])
    audio.publish([voice])
    clock.fire()
    #expect(requests.count == 2)
  }

  @Test func renewedStreamHasItsOwnGracePeriod() throws {
    var targets = [String]()
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) {
      targets.append($0.bundleID)
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([ding])
    let first = try #require(clock.actions.first)
    #expect(first.0 > 2.5)
    audio.publish([])
    audio.publish([ding])
    first.1()
    #expect(targets.isEmpty)
    clock.fire()
    #expect(targets == [music])
  }

  @Test func backgroundAlertsGetMoreTimeThanAnActiveConversation() {
    #expect(ding.interruptionDelay(for: music, pid: 101) == 3)
    #expect(ding.interruptionDelay(for: music, pid: 101, frontmostBundleID: ding.bundleID) == 1.2)
    #expect(voice.interruptionDelay(for: music, pid: 101) == 0.15)
    #expect(video.interruptionDelay(for: music, pid: 101) == 0)
  }

  @Test func changingSettingsAndClearingTheSubscriptionDiscardPendingPauses() throws {
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) { _ in
      Issue.record("Pause escaped a cancelled subscription")
    }
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([ding])
    try coordinator.update(snapshot(), policy: .init(suppressedBundleIdentifiers: [music]))
    clock.fire()
    audio.publish([])
    try coordinator.update(snapshot(), policy: .init())
    audio.publish([ding])
    coordinator.update(nil, policy: .init())
    clock.fire()
    #expect(audio.change == nil)
  }

  @Test(arguments: [MediaPlaybackSource.automatic, .system])
  func nowPlayingHandoffTargetsOnlyTheOldPlayer(_ source: MediaPlaybackSource) throws {
    var targets = [MediaCommandTarget]()
    let coordinator = MediaInterruptionCoordinator(observer: audio, scheduler: clock) {
      targets.append($0.target)
    }
    try coordinator.update(snapshot(), policy: .init(source: source))
    audio.publish([video])
    #expect(targets.count == 1)
    try coordinator.update(
      snapshot(id: video.bundleID, pid: video.pid), policy: .init(source: source))
    clock.fire()
    audio.publish([video])
    clock.fire()
    #expect(targets.map(\.sessionID) == ["com.apple.Music:101"])
    #expect(targets.first?.requiresClient == true)
    try coordinator.update(snapshot(epoch: 2), policy: .init(source: source))
    #expect(targets.count == 1)
  }
}

struct MediaInterruptionRoutingTests {
  private let music = MediaRemoteRunningApplication(
    processIdentifier: 101, bundleIdentifier: "com.apple.Music", applicationName: "Music")
  private let video = MediaRemoteRunningApplication(
    processIdentifier: 102, bundleIdentifier: "com.apple.QuickTimePlayerX",
    applicationName: "QuickTime")
  private var info: NSDictionary {
    ["kMRMediaRemoteNowPlayingInfoTitle": "Track", "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1]
  }
  private var client: MediaRemotePlayerIdentity {
    .system(
      pid: music.processIdentifier, clientBundleID: music.bundleIdentifier,
      clientPID: music.processIdentifier)
  }

  private func publish(
    _ encoder: inout MediaRemoteSnapshotEncoder, app: MediaRemoteRunningApplication,
    state: MediaPlaybackState = .playing,
    transport: MediaRemoteTransport = .init(capabilities: [.playPause])
  ) throws -> MediaCommandTarget {
    let encoded = encoder.snapshot(
      information: info, playbackState: state, application: app, transport: transport)
    let wire = try #require(encoded)
    let snapshot = try #require(MediaAdapterSnapshot(propertyList: wire))
    return .init(
      sessionID: snapshot.session.sessionID, capabilityRevision: snapshot.capabilityRevision,
      contentRevision: snapshot.contentRevision, requiresClient: true)
  }

  @Test func onlyPausesWhileTheOriginalPlayerStillOwnsTheTransport() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let target = try publish(&encoder, app: music)
    let before = encoder.interruptionDispatch(for: target, player: client, information: info)
    #expect(before?.command == 1)
    #expect(before?.nativeOptions == nil)
    #expect(before?.command != MediaRemoteCommandName.togglePlayPause.commandValue)
    let next = try publish(&encoder, app: video)
    let workspace = [music, video]
    #expect(!encoder.accepts(target, source: .automatic, applications: workspace))
    #expect(encoder.interruptionDispatch(for: target, player: client, information: info) == nil)
    #expect(encoder.interruptionDispatch(for: next, player: client, information: info) == nil)
    _ = encoder.unavailable()
    #expect(encoder.interruptionDispatch(for: target, player: client, information: info) == nil)
  }

  @Test func neverFallsBackToAGlobalCommandOrAReplacedProcess() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let target = try publish(&encoder, app: music)
    let global = MediaCommandTarget(
      sessionID: target.sessionID, capabilityRevision: target.capabilityRevision,
      contentRevision: target.contentRevision, requiresClient: false)
    #expect(
      encoder.interruptionDispatch(for: global, player: client, information: info) == nil
    )
    #expect(
      !encoder.accepts(target, source: .spotify, applications: [music]))
    let replacement = MediaRemoteRunningApplication(
      processIdentifier: 999,
      bundleIdentifier: music.bundleIdentifier, applicationName: nil)
    #expect(
      !encoder.accepts(target, source: .automatic, applications: [replacement]))
    for identity: MediaRemotePlayerIdentity in [
      .unidentifiedClient, .system(pid: 101, clientBundleID: nil, clientPID: nil),
      .registered(bundleID: music.bundleIdentifier, pid: 101),
      .system(pid: 999, clientBundleID: music.bundleIdentifier, clientPID: 999),
      .system(pid: 102, clientBundleID: video.bundleIdentifier, clientPID: 102),
      .registered(bundleID: music.bundleIdentifier, pid: 999),
      .registered(bundleID: music.bundleIdentifier, pid: nil),
      .registered(bundleID: video.bundleIdentifier, pid: 101),
    ] {
      #expect(encoder.interruptionDispatch(for: target, player: identity, information: info) == nil)
    }
  }

  @Test func staleItemsAndInactiveSessionsRejectPause() throws {
    var encoder = MediaRemoteSnapshotEncoder()
    let target = try publish(&encoder, app: music)
    let changed: NSDictionary = ["kMRMediaRemoteNowPlayingInfoTitle": "New Track"]
    let paused: NSDictionary = [
      "kMRMediaRemoteNowPlayingInfoTitle": "Track",
      "kMRMediaRemoteNowPlayingInfoPlaybackRate": 0,
    ]
    #expect(encoder.interruptionDispatch(for: target, player: client, information: changed) == nil)
    #expect(encoder.interruptionDispatch(for: target, player: client, information: paused) == nil)
    #expect(encoder.interruptionDispatch(for: target, player: client, information: nil) == nil)
    _ = try publish(&encoder, app: music, state: .paused)
    #expect(encoder.interruptionDispatch(for: target, player: client, information: info) == nil)
    var disabled = MediaRemoteTransport(capabilities: [.playPause])
    disabled.noteDisabled(1)
    let blocked = try publish(&encoder, app: music, transport: disabled)
    #expect(encoder.interruptionDispatch(for: blocked, player: client, information: info) == nil)
    #expect(
      MediaRemoteDispatch(action: .togglePlayPause, value: nil, transport: disabled, duration: nil)
        != nil)
    encoder.resetMonitoring()
    #expect(
      encoder.interruptionDispatch(for: target, player: client, information: info) == nil
    )
  }
}

struct PlayerPauseMenuTests {
  private struct Element {
    let title: String
    var children: [Element] = []
  }

  private func find(in menu: String, items: [String]) -> String? {
    let entries = items.map { Element(title: $0) }
    let container = Element(title: "Menu", children: entries)
    let bar = Element(title: "Bar", children: [.init(title: menu, children: [container])])
    return PlayerPlaybackMenu.items(in: bar, children: { $0.children }, title: { $0.title })[
      .pause]?.title
  }

  @Test func choosesOnlyAnExplicitPauseUnderPlaybackControls() {
    #expect(find(in: "控制", items: ["上一首", "暂停", "下一首"]) == "暂停")
    #expect(find(in: "Controls", items: ["Play", "Pause"]) == "Pause")
    #expect(find(in: "Playback", items: ["Pause Playback"]) == "Pause Playback")
    #expect(find(in: "播放", items: ["暫停"]) == "暫停")
    #expect(find(in: "控制", items: ["播放", "播放/暂停", "暂停下载"]) == nil)
    #expect(find(in: "Downloads", items: ["Pause"]) == nil)
    #expect(find(in: "Playback", items: ["Play/Pause"]) == nil)
    #expect(find(in: "Controls", items: ["Pause", "Pause"]) == nil)
  }
}
