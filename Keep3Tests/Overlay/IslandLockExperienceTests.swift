import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class IslandLockExperienceTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_925_000_000)

  private func screen(notched: Bool, width: CGFloat = 1728, height: CGFloat = 1117) -> IslandDisplay
  {
    let frame = CGRect(x: -width, y: -44, width: width, height: height)
    return .init(
      id: "example", name: "Display", builtIn: notched,
      descriptor:
        .init(
          frame: frame,
          visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: width, height: height - 38),
          safeAreaInsets: .init(top: notched ? 32 : 0, left: 0, bottom: 0, right: 0),
          auxiliaryTopLeftArea: notched
            ? CGRect(x: frame.minX, y: frame.maxY - 32, width: 771, height: 32) : nil,
          auxiliaryTopRightArea: notched
            ? CGRect(x: frame.minX + 956, y: frame.maxY - 32, width: 772, height: 32) : nil))
  }

  func testIndependentWidgetsFitNotchCapsuleAndSmallExternalDisplays() throws {
    var options = IslandOptions()
    let example = IslandLockSummary.demo(options: options, at: now)
    for display in [
      screen(notched: true), screen(notched: false, width: 1280, height: 720),
      screen(notched: false, width: 1920, height: 1080),
      screen(notched: false, width: 360, height: 640),
    ] {
      let bounds = display.descriptor.frame
      for preview in [false, true] {
        let layout = IslandLockLayout(
          display: display, summary: example, options: options, preview: preview)
        let badge = try XCTUnwrap(layout.badge)
        let status = try XCTUnwrap(layout.status)
        let player = try XCTUnwrap(layout.player)
        for area in [badge.surfaceFrameInScreen, status, player] {
          XCTAssertTrue(bounds.contains(area))
        }
        XCTAssertLessThan(status.maxY, badge.surfaceFrameInScreen.minY)
        XCTAssertLessThan(player.maxY, status.minY)
        XCTAssertGreaterThan(player.minY - bounds.minY, bounds.height * 0.17)
        XCTAssertEqual(player.midX, bounds.midX, accuracy: 0.5)
        let cap = IslandLockCap(
          style: badge.presentationStyle, size: badge.surfaceFrameInPanel.size, motion: .close)
        if let size = badge.obstructionSize {
          XCTAssertLessThan(cap.centerX + 10, (badge.surfaceFrameInPanel.width - size.width) / 2)
          XCTAssertEqual(badge.surfaceFrameInScreen.maxY, bounds.maxY)
        } else {
          XCTAssertEqual(cap.centerX, badge.surfaceFrameInPanel.width / 2)
        }
      }
    }
    options.lockGlyph = false
    let tiny = IslandLockLayout(
      display: screen(notched: false, width: 400, height: 355), summary: example, options: options,
      preview: false)
    XCTAssertNil(tiny.badge)
    XCTAssertNil(tiny.player)
    XCTAssertNotNil(tiny.status)
    let onlyStatus = IslandLockLayout(
      display: screen(notched: true), summary: .init(items: example.items), options: options,
      preview: false)
    XCTAssertNil(onlyStatus.player)
  }

  func testSoundWaveformsAreDistinctPlayableBoundedAndRespectSeparateSwitches() throws {
    var settings = IslandOptions()
    XCTAssertFalse(IslandLockCue.lock.enabled(in: settings))
    XCTAssertFalse(IslandLockCue.unlock.enabled(in: settings))
    settings.lockWidgets = true
    for lock in [false, true] {
      for unlock in [false, true] {
        settings.lockSound = lock
        settings.unlockSound = unlock
        XCTAssertEqual(IslandLockCue.lock.enabled(in: settings), lock)
        XCTAssertEqual(IslandLockCue.unlock.enabled(in: settings), unlock)
      }
    }
    settings.lockWidgets = false
    XCTAssertFalse(IslandLockCue.unlock.enabled(in: settings))
    XCTAssertFalse(IslandLockCue.lock.enabled(in: settings))
    XCTAssertNotEqual(IslandLockCue.lock.wave, IslandLockCue.unlock.wave)
    for cue in IslandLockCue.allCases {
      let wav = cue.wave
      XCTAssertEqual(wav, cue.wave)
      XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
      let sound = try XCTUnwrap(NSSound(data: wav))
      XCTAssertTrue((0.18...0.35).contains(sound.duration))
      let samples = pcmSamples(wav)
      XCTAssertEqual(samples.first, 0)
      XCTAssertEqual(samples.last, 0)
      let peak = try XCTUnwrap(samples.map(abs).max())
      XCTAssertGreaterThan(peak, 2000)
      XCTAssertLessThan(peak, 12000)
    }
  }

  private func pcmSamples(_ wav: Data) -> [Double] {
    stride(from: 44, to: wav.count, by: 2).map { i in
      Double(Int16(bitPattern: UInt16(wav[i]) | UInt16(wav[i + 1]) << 8))
    }
  }

  func testThreeKnocksHaveOppositeContoursAndSeparateAttacks() {
    // Listen for the three pitches in the rendered 48 kHz PCM, independently
    // of the oscillator parameters. Each note needs a quiet gap before it.
    func rms(_ frames: ArraySlice<Double>) -> Double {
      sqrt(frames.reduce(0) { $0 + $1 * $1 } / Double(frames.count))
    }
    func amplitude(_ frames: ArraySlice<Double>, hz: Double) -> Double {
      var sine = 0.0
      var cosine = 0.0
      for (i, sample) in frames.enumerated() {
        let phase = Double(i) * 2 * .pi * hz / 48_000
        sine += sample * sin(phase)
        cosine += sample * cos(phase)
      }
      return 2 * hypot(sine, cosine) / Double(frames.count)
    }
    for cue in IslandLockCue.allCases {
      let samples = pcmSamples(cue.wave)
      let onsets = cue == .lock ? [1, 57, 99] : [1, 43, 112]
      let pitches: [Double] = cue == .lock ? [770, 616, 462] : [462, 616, 770]
      guard samples.count >= 48 * 134 else { return XCTFail("Cue too short for three notes") }
      for (ms, pitch) in zip(onsets, pitches) {
        let gap = samples[(max(0, ms - 10) * 48)..<(ms * 48)]
        let note = samples[((ms + 2) * 48)..<((ms + 22) * 48)]
        XCTAssertGreaterThan(rms(note), max(500, rms(gap) * 3), "\(cue) at \(ms) ms")
        XCTAssertGreaterThan(amplitude(note, hz: pitch), rms(note) * 0.8, "\(cue) at \(pitch) Hz")
      }
      XCTAssertLessThan(rms(samples.suffix(480)), 40, "Fade out before the cue ends")
    }
  }

  func testProgressAdvancesAtRateAndNeverInventsAPlaybackTime() throws {
    var track = IslandLockTrack(
      title: "Sample", duration: 240, elapsed: 10, sampledAt: now, rate: 1.5)
    XCTAssertEqual(track.position(at: now.addingTimeInterval(2)), 13)
    XCTAssertEqual(track.position(at: now.addingTimeInterval(-4)), 10)
    XCTAssertEqual(track.position(at: now.addingTimeInterval(400)), 240)
    track.playing = false
    XCTAssertEqual(track.position(at: now.addingTimeInterval(30)), 10)
    for t in [nil, 0, -1, Double.infinity, Double.nan, Double.greatestFiniteMagnitude] as [Double?]
    {
      track.duration = t
      XCTAssertNil(track.position(at: now))
    }
    track.duration = 80
    track.elapsed = nil
    XCTAssertNil(track.position(at: now))
    track.elapsed = Double.nan
    XCTAssertNil(track.position(at: now))
  }

  func testArtworkAndLivePlaybackAreLimitedToTheExistingSourceAndEpoch() throws {
    var opts = IslandOptions()
    opts.lockWidgets = true
    func snapshot(
      _ source: String = "test.music", _ epoch: UInt64 = 7,
      _ state: MediaPlaybackState = .playing
    ) throws -> MediaSessionSnapshot {
      let session = try XCTUnwrap(
        MediaSession.normalize(
          .init(
            sessionID: "track", sourceBundleIdentifier: source, title: "Title", artist: "A",
            artworkData: Data([8, 5, 3]), artworkMIMEType: "image/png", duration: 180, progress: 12,
            capabilities: ["playPause"])))
      return .init(
        session: session, playbackState: state, subscriptionEpoch: epoch, capabilityRevision: 1,
        contentRevision: 1)
    }
    let first = try snapshot()
    let payload = MediaSurfacePayload(
      sessionID: "track", contentRevision: 1, isExpanded: false,
      areControlsEnabled: true, session: first.session, playbackState: .playing)
    XCTAssertNil(IslandLockMediaSource(payload: payload, epoch: 7, options: opts))
    opts.lockPlayer = true
    XCTAssertNil(IslandLockMediaSource(payload: payload, epoch: nil, options: opts))
    let source = try XCTUnwrap(IslandLockMediaSource(payload: payload, epoch: 7, options: opts))
    let foreground = try XCTUnwrap(
      IslandLockMediaSource(
        payload: payload, epoch: 7, options: opts, frontmostBundleIdentifier: "test.music"))
    XCTAssertNil(
      foreground.track(for: first, options: opts, policy: .init(hidesFrontmostSource: true)))
    XCTAssertNotNil(
      source.track(for: first, options: opts, policy: .init(hidesFrontmostSource: true)))
    let hidden = try XCTUnwrap(source.track(for: first, options: opts, policy: .init()))
    XCTAssertNil(hidden.artwork)
    XCTAssertNil(hidden.artist)
    opts.lockArtwork = true
    let visible = try XCTUnwrap(source.track(for: first, options: opts, policy: .init()))
    XCTAssertEqual(visible.artist, "A")
    XCTAssertEqual(visible.artwork, Data([8, 5, 3]))
    XCTAssertNil(source.track(for: try snapshot("test.other"), options: opts, policy: .init()))
    XCTAssertNil(source.track(for: try snapshot("test.music", 6), options: opts, policy: .init()))
    XCTAssertNil(
      source.track(for: try snapshot("test.music", 7, .stopped), options: opts, policy: .init()))
    XCTAssertFalse(
      try XCTUnwrap(
        source.track(for: try snapshot("test.music", 7, .paused), options: opts, policy: .init())
      ).playing)
    XCTAssertNil(
      source.track(
        for: first, options: opts, policy: .init(suppressedBundleIdentifiers: ["test.music"])))
    XCTAssertNil(source.track(for: first, options: opts, policy: .init(isMediaFirstEnabled: false)))
    opts.lockWidgets = false
    XCTAssertNil(source.track(for: first, options: opts, policy: .init()))
  }

  func testOldPreferencesAndThreeStylesRoundTripWithoutLeakingNewFields() throws {
    let name = "IslandLockExperienceTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(
      Data(#"{"lockWidgets":true,"lockPlayer":true,"lockDevices":true,"sound":true}"#.utf8),
      forKey: "island.options.v1")
    let prefs = IslandPreferences(defaults: defaults)
    XCTAssertTrue(
      prefs.options.lockWidgets && prefs.options.lockPlayer && prefs.options.lockDevices)
    XCTAssertTrue(prefs.options.lockGlyph)
    XCTAssertFalse(prefs.options.lockArtwork)
    XCTAssertFalse(prefs.options.lockSound)
    XCTAssertFalse(prefs.options.unlockSound)
    XCTAssertEqual(prefs.options.lockMaterial, .clear)
    for style in IslandLockMaterial.allCases {
      prefs.options.lockMaterial = style
      prefs.options.lockSound = true
      prefs.options.unlockSound = false
      prefs.options.lockArtwork = true
      let saved = IslandPreferences(defaults: defaults)
      XCTAssertEqual(saved.options.lockMaterial, style)
      XCTAssertTrue(saved.options.lockArtwork && saved.options.lockSound)
      XCTAssertFalse(saved.options.unlockSound)
    }
    let sample = IslandLockSummary.demo(options: prefs.options, at: now)
    XCTAssertEqual(sample.playback?.title, "沿海公路")
    let stored = try XCTUnwrap(defaults.data(forKey: "island.options.v1"))
    XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("沿海公路"))
  }

  func testAllMaterialsOnLightAndDarkBackgrounds() throws {
    let board = VStack(alignment: .leading, spacing: 20) {
      Text("Keep3  ·  锁屏音乐卡片").font(.system(size: 24, weight: .semibold))
      HStack(spacing: 16) {
        ForEach(IslandLockMaterial.allCases, id: \.self) { style in
          VStack(alignment: .leading, spacing: 12) {
            Text(style.title).font(.system(size: 17, weight: .semibold))
            IslandLockExample(material: style)
            IslandLockExample(material: style, bright: true)
          }.frame(width: 400)
        }
      }
    }.padding(28).background(Color(white: 0.95)).environment(\.colorScheme, .light)
    let r = ImageRenderer(content: board)
    r.scale = 2
    let cg = try XCTUnwrap(r.cgImage)
    XCTAssertGreaterThan(cg.width, 2200)
    XCTAssertGreaterThan(cg.height, 1000)
    let item = XCTAttachment(image: NSImage(cgImage: cg, size: .zero))
    item.name = "Keep3-Lock-Materials"
    item.lifetime = .keepAlways
    add(item)
  }

  func testOffsetAndControlBoundsRespectClockStatusAndLoginReserves() throws {
    var options = IslandOptions()
    options.lockWidgets = true
    options.lockPlayer = true
    options.lockControls = true
    options.lockFocus = true
    options.lockDevices = true
    options.lockCalendar = true
    let summary = IslandLockSummary.demo(options: options, at: now)
    for display in [
      screen(notched: true), screen(notched: false, width: 1280, height: 720),
      screen(notched: false, width: 360, height: 640),
      screen(notched: false, width: 280, height: 840),
      screen(notched: false, width: 2560, height: 1440),
    ] {
      let frame = display.descriptor.frame
      for preview in [true, false] {
        for volume in [false, true] {
          options.lockVolume = volume
          for x in [-320.0, 0.0, 320.0] {
            options.lockPlayerX = x
            for y in [-240.0, 0.0, 240.0] {
              options.lockPlayerY = y
              let layout = IslandLockLayout(
                display: display, summary: summary, options: options, preview: preview)
              let card = try XCTUnwrap(layout.player)
              let status = try XCTUnwrap(layout.status)
              XCTAssertTrue(frame.contains(card))
              XCTAssertLessThan(card.maxY, status.minY)
              XCTAssertGreaterThanOrEqual(
                card.minY - frame.minY + 0.1, min(246, frame.height * 0.29))
              if frame.width >= 1280 { XCTAssertEqual(card.midX, frame.midX + x, accuracy: 0.5) }
              let controls = try XCTUnwrap(layout.controls)
              XCTAssertEqual(controls.roles.contains(.volume), volume)
              for role in controls.roles {
                let box = controls.screenRect(role, in: card)
                XCTAssertTrue(card.contains(box))
                for other in controls.roles where role != other {
                  XCTAssertFalse(box.intersects(controls.screenRect(other, in: card)))
                }
              }
            }
          }
        }
      }
    }
    let tiny = IslandLockLayout(
      display: screen(notched: false, width: 400, height: 360),
      summary: summary, options: options, preview: false)
    XCTAssertNil(tiny.player)
    XCTAssertNil(tiny.controls)
  }

  func testLiveStatusUpdatesPreserveOrderAndSelectedStaticFields() {
    var options = IslandOptions()
    options.lockWidgets = true
    options.lockWeather = true
    options.weatherEnabled = true
    options.lockFocus = true
    options.lockDevices = true
    options.lockCalendar = true
    options.lockStatusOrder = ["devices", "calendar", "battery", "weather", "focus"]
    var summary = IslandLockSummary.demo(options: options, at: now)
    XCTAssertEqual(
      summary.items.compactMap(\.field), [.devices, .calendar, .battery, .weather, .focus])
    let time = summary.items[1]
    let weather = summary.items[3]
    summary.updateStatus(
      .init(power: .init(level: 43, external: true, lowPower: false), focused: false),
      options: options)
    XCTAssertEqual(summary.items.compactMap(\.field), [.calendar, .battery, .weather])
    XCTAssertEqual(summary.items.first, time)
    XCTAssertEqual(summary.items[1].text, "43%")
    XCTAssertEqual(summary.items.last, weather)
  }

  func testInteractiveMaterialsStandardAndCompactOnLightAndDarkBackgrounds() throws {
    let demo = IslandLockTrackFeed.demo()
    let limited = IslandLockTrackFeed.demo(volume: false)
    var paused = try XCTUnwrap(limited.track)
    paused.playing = false
    paused.controls?.seek = false
    paused.controls?.previous = false
    limited.replace(paused)
    let board = HStack(alignment: .top, spacing: 16) {
      ForEach(IslandLockMaterial.allCases, id: \.self) { material in
        VStack(alignment: .leading, spacing: 10) {
          Text(material.title).font(.system(size: 17, weight: .semibold))
          IslandLockExample(material: material, feed: demo)
          IslandLockExample(material: material, bright: true, feed: demo)
          HStack(alignment: .center) {
            IslandLockInteractiveCard(
              feed: limited, material: material,
              layout: .init(size: CGSize(width: 282, height: 184), volume: true))
          }
          .frame(maxWidth: .infinity)
          .background(Color.indigo)
          .clipShape(.rect(cornerRadius: 16))
        }.frame(width: 422)
      }
    }.padding(22).background(Color(white: 0.94)).environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: board)
    renderer.scale = 2
    let rendered = try XCTUnwrap(renderer.cgImage)
    XCTAssertGreaterThan(rendered.width, 2400)
    XCTAssertGreaterThan(rendered.height, 1600)
    let attachment = XCTAttachment(image: NSImage(cgImage: rendered, size: .zero))
    attachment.name = "Keep3-Lock-Controls"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testSyntheticLightnessEstimationHandlesHighlightsAndConservativeFallback() throws {
    func estimate(_ view: some View) throws -> Double {
      let image = try XCTUnwrap(ImageRenderer(content: view.frame(width: 80, height: 64)).cgImage)
      return try XCTUnwrap(IslandLockBackdrop.luminance(of: image))
    }
    let dark = try estimate(Color.black)
    let light = try estimate(Color.white)
    let gray = try estimate(Color(white: 0.5))
    let mixed = try estimate(
      HStack(spacing: 0) {
        Color.black
        Color.white.frame(width: 16)
      })
    XCTAssertEqual(dark, 0, accuracy: 0.02)
    XCTAssertEqual(light, 1, accuracy: 0.02)
    XCTAssertGreaterThan(gray, dark)
    XCTAssertLessThan(gray, light)
    XCTAssertGreaterThan(mixed, 0.9)
    XCTAssertLessThan(
      IslandLockBackdrop(luminance: dark).shading,
      IslandLockBackdrop(luminance: gray).shading)
    XCTAssertEqual(IslandLockBackdrop(luminance: light), IslandLockBackdrop())
    for invalid in [Double.nan, -0.01, 1.01, .infinity] {
      XCTAssertEqual(IslandLockBackdrop(luminance: invalid), IslandLockBackdrop())
    }
  }

  func testEncodedSyntheticPicturesAreDownsampledWithoutFiles() throws {
    let content = HStack(spacing: 0) {
      Color.black
      Color.white.frame(width: 160)
    }.frame(width: 800, height: 400)
    let picture = try XCTUnwrap(ImageRenderer(content: content).cgImage)
    let pixels = NSBitmapImageRep(cgImage: picture)
    let png = try XCTUnwrap(pixels.representation(using: .png, properties: [:]))
    let bright = try XCTUnwrap(IslandLockBackdrop.estimate(encodedPicture: png))
    XCTAssertGreaterThan(bright, 0.9)
    XCTAssertNil(IslandLockBackdrop.estimate(encodedPicture: Data()))
    XCTAssertNil(IslandLockBackdrop.estimate(encodedPicture: Data([0, 17, 15, 19])))
  }

  func testSecondaryTextContrastOnSyntheticBlackWhiteAndMismatchedWallpapers() throws {
    func measure(_ material: IslandLockMaterial, base: Color, hint: Double?, text: Bool) throws
      -> Double
    {
      let view = IslandLockCardSurface(material: material)
        .frame(width: 300, height: 170)
        .overlay { if text { Color.white.opacity(0.8) } }
        .background(base)
        .environment(\.lockBackdrop, .init(luminance: hint))
      let renderer = ImageRenderer(content: view)
      renderer.scale = 1
      let image = try XCTUnwrap(renderer.cgImage)
      let sample = try XCTUnwrap(image.cropping(to: .init(x: 96, y: 25, width: 120, height: 110)))
      return try XCTUnwrap(IslandLockBackdrop.luminance(of: sample))
    }
    for material in IslandLockMaterial.allCases {
      for (base, hint) in [(Color.black, 0.0 as Double?), (.white, 1), (.white, nil), (.white, 0)] {
        let lower = try measure(material, base: base, hint: hint, text: false)
        let upper = try measure(material, base: base, hint: hint, text: true)
        let ratio = (upper + 0.05) / (lower + 0.05)
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(material), \(base), \(String(describing: hint))")
      }
    }
  }

  func testTallAndAsymmetricallyInsetScreensReserveSpaceWithoutOverlappingWidgets() throws {
    var options = IslandOptions()
    options.lockWidgets = true
    options.lockPlayer = true
    options.lockControls = true
    options.lockVolume = true
    let demo = IslandLockSummary.demo(options: options, at: now)
    let short = IslandLockLayout(
      display: screen(notched: false, width: 640, height: 640), summary: demo, options: options,
      preview: true)
    let tall = IslandLockLayout(
      display: screen(notched: false, width: 640, height: 1920), summary: demo, options: options,
      preview: false)
    XCTAssertTrue(short.controls?.compact == true)
    XCTAssertTrue(tall.controls?.compact == false)
    XCTAssertGreaterThan(tall.clockReserve.height, 280)
    XCTAssertGreaterThan(tall.userReserve.height, 280)
    for height in [360.0, 580, 640, 720, 900, 1100, 1920] {
      let frame = CGRect(x: -1190, y: 713, width: 482, height: height)
      let display = IslandDisplay(
        id: "safe", name: "Sample", builtIn: false,
        descriptor: .init(
          frame: frame, visibleFrame: frame,
          safeAreaInsets: .init(top: 74, left: 69, bottom: 24, right: 18),
          auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil))
      for x in [-320.0, 320.0] {
        for y in [-240.0, 240.0] {
          options.lockPlayerX = x
          options.lockPlayerY = y
          let layout = IslandLockLayout(
            display: display, summary: demo, options: options, preview: false)
          for region in [layout.status, layout.player].compactMap({ $0 }) {
            XCTAssertTrue(frame.contains(region))
            XCTAssertGreaterThanOrEqual(region.minX, frame.minX + 69)
            XCTAssertLessThanOrEqual(region.maxX, frame.maxX - 18)
            XCTAssertGreaterThanOrEqual(region.minY + 0.01, layout.userReserve.maxY)
            XCTAssertLessThanOrEqual(region.maxY, layout.clockReserve.minY + 0.01)
          }
          if let card = layout.player {
            let status = try XCTUnwrap(layout.status)
            XCTAssertGreaterThanOrEqual(status.minY - card.maxY + 0.01, 14)
          }
        }
      }
    }
  }

  func testSyntheticReservedAreasRenderOnTallAndCompactDisplays() throws {
    for tall in [false, true] {
      let display = screen(notched: false, width: 620, height: tall ? 1360 : 640)
      let bounds = display.descriptor.frame
      var options = IslandOptions()
      options.lockWidgets = true
      options.lockPlayer = true
      options.lockControls = true
      options.lockArtwork = true
      options.lockVolume = true
      options.lockDevices = true
      options.lockFocus = true
      options.lockCalendar = true
      options.lockPlayerX = tall ? 320 : -320
      options.lockPlayerY = tall ? -240 : 240
      let example = IslandLockSummary.demo(options: options, at: now)
      let layout = IslandLockLayout(
        display: display, summary: example, options: options, preview: false)
      let status = try XCTUnwrap(layout.status)
      let frame = try XCTUnwrap(layout.player)
      let controls = try XCTUnwrap(layout.controls)
      let feed = IslandLockTrackFeed.demo()
      let guide = tall ? Color.black.opacity(0.65) : Color.white.opacity(0.78)
      let board = ZStack(alignment: .topLeading) {
        LinearGradient(
          colors: tall ? [Color.white, Color(white: 0.95)] : [.indigo, Color(white: 0.035)],
          startPoint: .topLeading, endPoint: .bottomTrailing)
        VStack(spacing: 0) {
          Text("时钟预留区").frame(height: layout.clockReserve.height - 1)
          Rectangle().fill(guide.opacity(0.35)).frame(height: 1)
          Spacer()
          Rectangle().fill(guide.opacity(0.35)).frame(height: 1)
          Text("用户与提示信息预留区").frame(height: layout.userReserve.height - 1)
        }.font(.system(size: 14)).foregroundStyle(guide)
        IslandLockStatusRow(items: example.items)
          .frame(width: status.width, height: status.height)
          .position(x: status.midX - bounds.minX, y: bounds.maxY - status.midY)
        IslandLockInteractiveCard(
          feed: feed, material: tall ? .glass : .clear, layout: controls
        )
        .position(x: frame.midX - bounds.minX, y: bounds.maxY - frame.midY)
      }
      .frame(width: bounds.width, height: bounds.height)
      .environment(\.lockBackdrop, .init(luminance: tall ? 1 : 0))
      let renderer = ImageRenderer(content: board)
      renderer.scale = 1
      let image = try XCTUnwrap(renderer.cgImage)
      XCTAssertEqual(image.width, Int(bounds.width))
      XCTAssertEqual(image.height, Int(bounds.height))
      let item = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
      item.name = tall ? "Keep3-Lock-Tall-Spacing" : "Keep3-Lock-Compact-Spacing"
      item.lifetime = .keepAlways
      add(item)
    }
  }
}
