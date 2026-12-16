import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class IslandExperienceTests: XCTestCase {
  func testRegistrationUsesOnlyTemporaryRootAndRespectsUnrelatedFiles() throws {
    let resources = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("PlayingTab"))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let executable = try XCTUnwrap(Bundle.main.executableURL)
    let registration = PlayingTabRegistration(
      support: folder, executable: executable, resources: resources)
    XCTAssertFalse(registration.registered)
    try registration.install()
    XCTAssertTrue(registration.registered)
    let json = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(contentsOf: registration.manifest))
        as? [String: Any])
    XCTAssertEqual(json["allowed_origins"] as? [String], [PlayingTabBridge.origin])
    XCTAssertEqual(json["path"] as? String, executable.path)
    XCTAssertEqual(json["type"] as? String, "stdio")
    let worker = registration.folder.appendingPathComponent("worker.js")
    XCTAssertTrue(FileManager.default.fileExists(atPath: worker.path))
    try registration.install()
    let extra = registration.folder.appendingPathComponent("untouched.txt")
    try Data("sample".utf8).write(to: extra)
    try registration.remove()
    XCTAssertFalse(registration.registered)
    XCTAssertFalse(FileManager.default.fileExists(atPath: worker.path))
    XCTAssertEqual(try Data(contentsOf: extra), Data("sample".utf8))
    try Data("{}".utf8).write(to: registration.manifest)
    XCTAssertThrowsError(try registration.install())
    XCTAssertThrowsError(try registration.remove())
    XCTAssertEqual(try Data(contentsOf: registration.manifest), Data("{}".utf8))
  }

  func testMovingKeep3RepairsOnlyAnExistingOrphanedChromeRegistration() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: folder) }
    let resources = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("PlayingTab"))
    let oldPath = folder.appendingPathComponent("Downloads/Keep3.app/Contents/MacOS/Keep3")
    let original = PlayingTabRegistration(
      support: folder, executable: oldPath, resources: resources)
    let moved = PlayingTabRegistration(
      support: folder,
      executable: try XCTUnwrap(Bundle.main.executableURL), resources: resources)
    XCTAssertFalse(try moved.repairMovedConnection())
    try original.install()
    try fm.createDirectory(
      at: oldPath.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: oldPath)
    XCTAssertFalse(try moved.repairMovedConnection())
    try fm.removeItem(at: oldPath)
    XCTAssertTrue(try moved.repairMovedConnection())
    XCTAssertTrue(moved.registered)
    XCTAssertFalse(original.registered)
    XCTAssertFalse(try moved.repairMovedConnection())
    try moved.remove()
    XCTAssertFalse(try moved.repairMovedConnection())
    XCTAssertFalse(fm.fileExists(atPath: moved.manifest.path))
    try original.install()
    let foreign = try Data(contentsOf: moved.manifest)
    let replaced = Data(
      String(decoding: foreign, as: UTF8.self)
        .replacingOccurrences(of: PlayingTabBridge.host, with: "another.host").utf8)
    try replaced.write(to: moved.manifest)
    XCTAssertFalse(try moved.repairMovedConnection())
    XCTAssertEqual(try Data(contentsOf: moved.manifest), replaced)
  }

  func testCompanionWireIsLengthPrefixedAndContainsOnlyAnActionAndTimestamp() throws {
    XCTAssertFalse(PlayingTabBridge.isCompanion(["Keep3"]))
    XCTAssertFalse(PlayingTabBridge.isCompanion(["Keep3", "other"]))
    XCTAssertTrue(PlayingTabBridge.isCompanion(["Keep3", PlayingTabBridge.origin]))
    let sample = try PlayingTabBridge.frame(at: Date(timeIntervalSince1970: 40))
    let size = sample.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    XCTAssertEqual(Int(size), sample.count - 4)
    let body = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(sample.dropFirst(4))) as? [String: Any])
    XCTAssertEqual(Set(body.keys), ["action", "time"])
    XCTAssertEqual(body["action"] as? String, "revealAudible")
    XCTAssertEqual(body["time"] as? Int, 40_000)
  }

  func testErrorStatesInPermissionsCenterStayDistinct() {
    let options: [AutomationPermissionOutcome] = [
      .notRequested, .granted, .denied, .timedOut, .providerNotRunning, .missingScriptingSupport,
    ]
    XCTAssertEqual(Set(options.map(\.notice)).count, options.count)
  }

  func testGuideAndDeviceSettingsRenderAtMinimumWidth() throws {
    let suite = "Keep3.Preview." + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let model = IslandPreferences(defaults: prefs)
    let content = HStack(alignment: .top, spacing: 20) {
      VStack(alignment: .leading, spacing: 12) {
        Text("使用指南").font(.title.bold())
        IslandGuideView(model: model, navigate: { _ in })
      }.padding(20).frame(width: 510).background(.white, in: RoundedRectangle(cornerRadius: 18))
      VStack(alignment: .leading, spacing: 16) {
        Text("设备与电量").font(.title.bold())
        IslandDeviceSettings(model: model)
      }.padding(20).frame(width: 510).background(.white, in: RoundedRectangle(cornerRadius: 18))
    }.padding(24).background(Color(white: 0.92)).environment(\.colorScheme, .light)
    let hosting = NSHostingView(rootView: content)
    hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
    hosting.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let image = NSImage(size: hosting.frame.size)
    image.addRepresentation(bitmap)
    XCTAssertLessThanOrEqual(hosting.frame.width, 1090)
    XCTAssertGreaterThan(hosting.frame.height, 500)
    let proof = XCTAttachment(image: image)
    proof.name = "Keep3-Guide"
    proof.lifetime = .keepAlways
    add(proof)
  }

  func testPracticeProgressRequiresBothOpeningAndSwitching() {
    var demo = IslandPractice()
    demo.action(.collapse)
    XCTAssertFalse(demo.completed)
    for stage in [IslandPractice.Step.open, .skip, .collapse, .cycle, .cycle] { demo.action(stage) }
    XCTAssertTrue(demo.completed && demo.calendar)
    XCTAssertEqual(demo.track, 1)
    demo.action(.skip, reverse: true)
    XCTAssertFalse(demo.calendar)
    XCTAssertEqual(demo.track, 0)
  }

  func testOriginalSoundsEachHaveTheirOwnPCMAndSwitch() throws {
    var options = IslandOptions()
    let all = IslandChime.allCases.map(\.wave) + IslandLockCue.allCases.map(\.wave)
    XCTAssertEqual(Set(all).count, all.count)
    for sound in IslandChime.allCases {
      XCTAssertFalse(sound.enabled(using: options))
      let wave = sound.wave
      let voice = try XCTUnwrap(NSSound(data: wave))
      XCTAssertTrue((0.15...0.5).contains(voice.duration), sound.title)
      let pcm = stride(from: 44, to: wave.count, by: 2).map { i in
        Int(Int16(bitPattern: UInt16(wave[i]) | UInt16(wave[i + 1]) << 8))
      }
      XCTAssertEqual(pcm.first, 0)
      XCTAssertEqual(pcm.last, 0)
      let peak = try XCTUnwrap(pcm.map(abs).max())
      XCTAssertTrue((1600...11000).contains(peak), "\(sound) \(peak)")
    }
    options.sound = true
    options.mutedChimes = [.connected, .focus]
    XCTAssertTrue(IslandChime.calendar.enabled(using: options))
    XCTAssertFalse(IslandChime.connected.enabled(using: options))
    XCTAssertFalse(IslandChime.hour.enabled(using: options))
    XCTAssertEqual(IslandChime(.focus(true), profile: .sleep), .sleep)
    XCTAssertEqual(IslandChime(.focus(false), profile: .sleep), .focus)
    XCTAssertNil(IslandChime(.volume(level: 100, muted: false), profile: .other))
    XCTAssertNil(IslandChime(.unlocked, profile: .other))
  }

  func testIndependentGaugeTimingAndRuleOverridesAreRestored() throws {
    var options = IslandOptions()
    options.notifyBrightness = true
    options.notifyVolume = true
    options.hudDuration = 2
    options.alertDuration = 8
    options.focusAlertDuration = 3
    options.batteryAlertDuration = 1
    options.brightnessGauge = .init(
      style: .glow, response: .instant, percentage: false, duration: 4)
    XCTAssertEqual(IslandNotice.brightness(0).duration(using: options), 2)
    options.linkAdjustments = false
    XCTAssertEqual(IslandNotice.brightness(42).duration(using: options), 4)
    XCTAssertEqual(IslandNotice.volume(level: 100, muted: false).duration(using: options), 2)
    XCTAssertEqual(IslandNotice.focus(true).duration(using: options), 3)
    XCTAssertEqual(IslandNotice.charging(90).duration(using: options), 1)
    XCTAssertEqual(IslandNotice.connected("输出").duration(using: options), 8)
    options.brightnessGauge.duration = .infinity
    XCTAssertEqual(options.validated.brightnessGauge.duration, 1.5)
    var work = options.rule(for: .work)
    work.volume = false
    work.brightness = true
    work.showsSymbol = true
    options.focusRules[IslandFocusProfile.work.rawValue] = work
    let focused = options.resolved(for: .work)
    XCTAssertTrue(focused.focusInsteadOfWaveform)
    XCTAssertTrue(focused.pinRestingChoice)
    XCTAssertEqual(focused.restingChoice, .priorities)
    XCTAssertFalse(
      IslandNotice.volume(level: 20, muted: false).isAllowed(using: focused, focused: true))
    XCTAssertTrue(IslandNotice.brightness(40).isAllowed(using: focused, focused: true))
    XCTAssertTrue(
      IslandNotice.calendar(
        .init(
          id: "meeting", title: "A", startDate: .now, endDate: .now.addingTimeInterval(200),
          isAllDay: false)
      ).isAllowed(using: focused, focused: true))
    XCTAssertEqual(options.resolved(for: nil), options)
    XCTAssertFalse(options.resolved(for: .sleep).pinRestingChoice)
  }

  func testPreferencesMigrateWithoutTurningOnSensorsAndRoundTrip() throws {
    let suite = "IslandExperienceTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(
      Data(
        #"{"hudDuration":2.5,"sound":true,"alertDuration":8,"weatherCity":"杭州","lockWidgets":true,"lockPlayer":true,"lockSound":true}"#
          .utf8), forKey: "island.options.v1")
    let model = IslandPreferences(defaults: defaults)
    XCTAssertFalse(model.options.notifyRoutes || model.options.automaticWeatherLocation)
    XCTAssertTrue(
      model.options.linkAdjustments && model.options.lockPlayer && model.options.lockSound)
    XCTAssertEqual(IslandNotice.focus(true).duration(using: model.options), 8)
    XCTAssertEqual(model.options.gauge(for: .brightness(60)).duration, 2.5)
    model.options.linkAdjustments = false
    model.options.brightnessGauge.style = .glow
    model.options.headphoneFinish = .violet
    model.options.focusRules["work"] = model.options.rule(for: .work)
    model.options.mutedChimes.insert(.focus)
    model.options.focusAlertDuration = 7
    XCTAssertEqual(IslandPreferences(defaults: defaults).options, model.options)
    model.connectedDevices = [.example(.seal)]
    model.currentOutput = "Private user device"
    let bytes = try XCTUnwrap(defaults.data(forKey: "island.options.v1"))
    XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("Private user device"))
  }

  func testLowThresholdUsesOnlyReportedEarLevels() {
    let mono = IslandHeadset.reading(name: "Mono", values: ["batteryPercentSingle": 64])
    XCTAssertEqual(mono.charge, 64)
    XCTAssertEqual(mono.displayLevels.map(\.0), ["电量"])
    let battery = IslandHeadset.reading(
      name: "Buds",
      values: ["batteryPercentRight": 78, "batteryPercentLeft": 12, "batteryPercentCase": 3])
    XCTAssertEqual(battery.charge, 12)
    XCTAssertEqual(battery.displayLevels.map(\.1), [12, 78, 3])
    let prior = IslandHeadset.reading(
      name: "Buds", values: ["batteryPercentLeft": 48, "batteryPercentCase": 5])
    XCTAssertEqual(battery.change(from: [prior], threshold: 20), .accessoryLow("Buds", 12))
    XCTAssertNil(battery.change(from: [battery], threshold: 20))
    let partial = IslandHeadset.reading(
      name: "Buds",
      values: ["batteryPercentLeft": 100, "batteryPercentRight": -1, "batteryPercentCase": 255])
    XCTAssertEqual(partial.displayLevels.map(\.0), ["左"])
    let missing = IslandHeadset.reading(name: "Buds", values: [:])
    XCTAssertTrue(missing.displayLevels.isEmpty)
    XCTAssertNil(missing.change(from: [battery], threshold: 20))
    XCTAssertNil(IslandPowerReading.estimate(-1))
    XCTAssertNil(IslandPowerReading.estimate(.infinity))
    XCTAssertNil(
      IslandPowerReading(level: 72, external: true, lowPower: false, remainingMinutes: 36)
        .remainingLabel)
    XCTAssertEqual(IslandPowerReading.estimate(3630), 61)
  }

  func testSingleBatteryIgnoresEmptyAndStaleEarSlotsAndUsesItsOwnThreshold() {
    var raw = [
      "isMultiBatteryDevice": 0, "batteryPercentSingle": 60,
      "batteryPercentLeft": 0, "batteryPercentRight": 0, "batteryPercentCase": 0,
      "batteryPercentCombined": 0,
    ]
    let reading = IslandHeadset.reading(name: "Headphones", values: raw)
    XCTAssertEqual(reading.charge, 60)
    XCTAssertEqual(reading.displayLevels.map(\.0), ["电量"])
    XCTAssertEqual(reading.displayLevels.map(\.1), [60])
    XCTAssertNil(reading.change(from: [.init(name: reading.name, charge: 70)], threshold: 20))
    raw["batteryPercentLeft"] = 95
    raw["batteryPercentCase"] = 83
    raw["batteryPercentSingle"] = 17
    let next = IslandHeadset.reading(name: reading.name, values: raw)
    XCTAssertEqual(next.displayLevels.map(\.1), [17])
    XCTAssertEqual(next.change(from: [reading], threshold: 20), .accessoryLow(reading.name, 17))
  }

  func testMissingBatteryCapabilityFallsBackWithoutInventingDrainedParts() {
    var raw = [
      "batteryPercentLeft": 0, "batteryPercentRight": 0, "batteryPercentCase": 0,
      "batteryPercentSingle": 0, "batteryPercentCombined": 0,
    ]
    let missing = IslandHeadset.reading(name: "Headset", values: raw)
    XCTAssertTrue(missing.displayLevels.isEmpty)
    XCTAssertNil(missing.charge)
    XCTAssertNil(missing.change(from: [.init(name: missing.name, charge: 81)], threshold: 20))
    raw["batteryPercentSingle"] = 60
    XCTAssertEqual(IslandHeadset.reading(name: "Headset", values: raw).displayLevels.map(\.1), [60])
    raw["batteryPercentSingle"] = 255
    raw["batteryPercentCombined"] = 43
    XCTAssertEqual(IslandHeadset.reading(name: "Headset", values: raw).displayLevels.map(\.1), [43])
    raw["batteryPercentCombined"] = 0
    raw["batteryPercent"] = 100
    XCTAssertEqual(IslandHeadset.reading(name: "Headset", values: raw).charge, 100)
  }

  func testSplitBatteryRetainsARealEmptyEarAndCaseNeverDrivesListeningAlerts() {
    let device = IslandHeadset.reading(
      name: "Buds",
      values: [
        "isMultiBatteryDevice": 1, "batteryPercentSingle": 80, "batteryPercentLeft": 0,
        "batteryPercentRight": 45, "batteryPercentCase": 7,
      ])
    XCTAssertEqual(device.displayLevels.map(\.1), [0, 45, 7])
    XCTAssertEqual(device.charge, 0)
    let box = IslandHeadset.reading(
      name: device.name,
      values: [
        "isMultiBatteryDevice": 1, "batteryPercentSingle": 0, "batteryPercentCase": 7,
      ])
    XCTAssertEqual(box.displayLevels.map(\.0), ["盒"])
    XCTAssertNil(box.charge)
    XCTAssertNil(box.change(from: [.init(name: box.name, charge: 82)], threshold: 20))
  }

  func testSilverHeadsetMatchesBothIDsAfterRenamingAndDoesNotClaimOtherModels() {
    let reading = IslandHeadset.reading(
      name: "Travel",
      values: [
        "vendorID": 0x009E, "productID": 0x4020, "isMultiBatteryDevice": 0,
        "batteryPercentSingle": 60, "batteryPercentLeft": 0, "batteryPercentRight": 0,
        "batteryPercentCase": 0,
      ])
    XCTAssertEqual(reading.kind, .qc35ii)
    XCTAssertEqual(reading.name, "Travel")
    XCTAssertEqual(reading.displayName, "Travel · Bose QC35 II")
    XCTAssertEqual(reading.displayLevels.map(\.1), [60])
    XCTAssertEqual(reading.kind.asset, "DeviceQC35II")
    XCTAssertEqual(IslandHeadset.example(.qc35ii).displayName, "Bose QC35 II")
    XCTAssertEqual(IslandDeviceKind.detect("Bose QuietComfort 35 II"), .qc35ii)
    XCTAssertEqual(IslandDeviceKind.detect("QC35-II"), .qc35ii)
    XCTAssertEqual(IslandDeviceKind.detect("Other", productID: 0x4020, vendorID: 0x05A7), .qc35ii)
    XCTAssertEqual(IslandDeviceKind.detect("AirPods", productID: 0x4020, vendorID: 0x009E), .qc35ii)
    XCTAssertEqual(IslandDeviceKind.detect("Other", productID: 0x4020, vendorID: 0x004C), .cushion)
    XCTAssertEqual(IslandDeviceKind.detect("Other", productID: 0x4020), .cushion)
    XCTAssertEqual(IslandDeviceKind.detect("Other", productID: 0x2024, vendorID: 0x009E), .cushion)
    XCTAssertEqual(IslandDeviceKind.detect("Other", productID: 0x2024, vendorID: 0x004C), .seal)
    XCTAssertEqual(IslandDeviceKind.detect("Bose QC35"), .cushion)
    XCTAssertEqual(IslandDeviceKind.detect("Bose QuietComfort 45"), .cushion)
    XCTAssertEqual(
      IslandDeviceKind.detect("Bose QC35 II", productID: 0x4039, vendorID: 0x009E), .cushion)
  }

  func testDevicePreviewMaintainsFrameOrderAndStopsWhenHiddenOrRemoved() throws {
    let panel = NSPanel(
      contentRect: CGRect(x: 0, y: 0, width: 112, height: 112),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let view = IslandDeviceTurntableView(frame: panel.contentRect(forFrameRect: panel.frame))
    defer { panel.contentView = nil }
    panel.contentView = view
    view.configure(
      kind: .qc35ii, finish: .automatic, grid: try XCTUnwrap(IslandDeviceFrames.atlas(.qc35ii)))
    view.layoutSubtreeIfNeeded()
    let layer = try XCTUnwrap(view.layer?.sublayers?.first)
    let animation = try XCTUnwrap(layer.animation(forKey: "turntable") as? CAKeyframeAnimation)
    XCTAssertEqual(animation.calculationMode, .discrete)
    XCTAssertEqual(animation.duration, 4.8)
    let cells = try XCTUnwrap(animation.values as? [NSValue])
    XCTAssertEqual(cells.count, 144)
    XCTAssertEqual(layer.contentsRect, cells[0].rectValue)
    XCTAssertNil(view.hitTest(.init(x: 33, y: 38)))
    for (i, cell) in cells.enumerated() {
      let r = cell.rectValue
      XCTAssertEqual(r.width * 12, 1, accuracy: 0.0001)
      XCTAssertEqual(r.height * 12, 1, accuracy: 0.0001)
      XCTAssertEqual(Int((r.minX * 12).rounded()), i % 12)
      XCTAssertEqual(11 - Int((r.minY * 12).rounded()), i / 12)
    }
    func pixels(_ draw: (CGContext) -> Void) throws -> Data {
      let c = try XCTUnwrap(
        CGContext(
          data: nil, width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: 448,
          space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      draw(c)
      return Data(bytes: try XCTUnwrap(c.data), count: 448 * 112)
    }
    view.stop()
    for frame in [0, 11, 12, 36, 72, 108, 143] {
      let image = try XCTUnwrap(IslandDeviceFrames.frame(.qc35ii, index: frame))
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.contentsRect = cells[frame].rectValue
      CATransaction.commit()
      let actual = try pixels { layer.render(in: $0) }
      let expected = try pixels { $0.draw(image, in: CGRect(x: 0, y: 0, width: 112, height: 112)) }
      XCTAssertEqual(actual, expected, "Incorrect frame \(frame)")
    }
    view.isHidden = true
    XCTAssertNil(layer.animation(forKey: "turntable"))
    view.isHidden = false
    XCTAssertNotNil(layer.animation(forKey: "turntable"))
    let band = try XCTUnwrap(IslandDeviceFrames.atlas(.band))
    view.configure(kind: .band, finish: .silver, grid: band)
    let silver = try pixels { layer.render(in: $0) }
    view.configure(kind: .band, finish: .blue, grid: band)
    XCTAssertNotEqual(try pixels { layer.render(in: $0) }, silver)
    panel.contentView = nil
    XCTAssertNil(layer.animation(forKey: "turntable"))
  }

  func testHardwareMappingAndAllAtlasFramesAreAvailable() throws {
    XCTAssertEqual(IslandDeviceKind.detect("My buds", productID: 0x2024), .seal)
    XCTAssertEqual(IslandDeviceKind.detect("Family", transport: .airPlay), .stereo)
    XCTAssertEqual(IslandDeviceKind.detect("My Studio", transport: .display), .monitor)
    XCTAssertEqual(IslandHeadphoneFinish.infer("AirPods Max 星光色"), .sand)
    XCTAssertEqual(IslandHeadphoneFinish.infer("Sky Blue"), .azure)
    XCTAssertEqual(IslandDeviceFrames.index(-2), 0)
    XCTAssertEqual(IslandDeviceFrames.index(.infinity), 0)
    XCTAssertEqual(IslandDeviceFrames.index(IslandDeviceFrames.duration), 0)
    for kind in IslandDeviceKind.allCases {
      XCTAssertEqual(IslandDeviceKind.detect(kind.example), kind)
      for index in [0, 1, 71, 143] {
        let frame = try XCTUnwrap(IslandDeviceFrames.frame(kind, index: index), kind.rawValue)
        XCTAssertEqual(frame.width, 112)
        XCTAssertEqual(frame.height, 112)
      }
      XCTAssertNil(IslandDeviceFrames.frame(kind, index: 144))
    }
  }

  private final class ForecastPermission: IslandWeatherAuthorizing {
    var state: IslandLocationAccess = .allowed
    var onChange: (() -> Void)?
  }

  func testRevocationImmediatelyClearsNearbyWeatherAlsoWhenSuspended() async throws {
    let binding = ForecastPermission()
    let source = IslandForecastSource(authorization: binding)
    var seen: String?
    var removed = 0
    source.onUpdate = { text, _ in seen = text }
    source.onRevoke = { removed += 1 }
    source.loadNearby = {
      IslandForecast(city: "附近", temperature: 1, code: 1, sunrise: nil, sunset: nil, rain: nil)
    }
    var options = IslandOptions()
    options.weatherEnabled = true
    options.automaticWeatherLocation = true
    source.configure(options)
    for _ in 0..<20 where seen == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(source.canShowNearby)
    XCTAssertNotNil(seen)
    binding.state = .denied
    binding.onChange?()
    XCTAssertEqual(removed, 1)
    XCTAssertNil(seen)
    binding.state = .allowed
    binding.onChange?()
    for _ in 0..<20 where seen == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNotNil(seen)
    source.stop(keepingLockPermission: true)
    binding.state = .denied
    binding.onChange?()
    XCTAssertEqual(removed, 2)
    XCTAssertNil(seen)
    source.stop()
    XCTAssertNil(binding.onChange)
  }

  func testNearbyResultCannotRacePastRevocationOrStartInManualMode() async throws {
    let binding = ForecastPermission()
    let source = IslandForecastSource(authorization: binding)
    var seen: [String] = []
    var revoked = false
    source.onUpdate = { text, _ in if let text { seen.append(text) } }
    source.onRevoke = { revoked = true }
    source.loadNearby = {
      binding.state = .denied
      return IslandForecast(
        city: "附近", temperature: 17, code: 1, sunrise: nil, sunset: nil, rain: nil)
    }
    var options = IslandOptions()
    options.weatherEnabled = true
    source.configure(options)
    XCTAssertNil(binding.onChange)
    options.automaticWeatherLocation = true
    source.configure(options)
    for _ in 0..<20 where !revoked { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(revoked)
    XCTAssertTrue(seen.isEmpty)
    source.stop()
  }

  func testAutomaticWeatherNeverUsesThePreciseCoordinatesOrCity() throws {
    let query = try XCTUnwrap(IslandForecast.nearbyQuery(latitude: 31.21658, longitude: 121.4908))
    let parts = try XCTUnwrap(URLComponents(url: query, resolvingAgainstBaseURL: false))
    XCTAssertEqual(parts.host, "api.open-meteo.com")
    XCTAssertEqual(parts.queryItems?.first { $0.name == "latitude" }?.value, "31.2")
    XCTAssertEqual(parts.queryItems?.first { $0.name == "longitude" }?.value, "121.5")
    XCTAssertFalse(query.absoluteString.contains("name="))
    XCTAssertNil(IslandForecast.nearbyQuery(latitude: 100, longitude: 0))
    XCTAssertNil(IslandForecast.nearbyQuery(latitude: 0, longitude: .nan))
  }

  func testModeChangeCancelsUnfinishedNearbyWeather() async throws {
    let source = IslandForecastSource(authorization: ForecastPermission()) { city in
      IslandForecast(city: city, temperature: 9, code: 0, sunrise: nil, sunset: nil, rain: nil)
    }
    var requested = false
    source.loadNearby = {
      requested = true
      try? await Task.sleep(for: .seconds(3))
      return IslandForecast(
        city: "附近", temperature: 1, code: 1, sunrise: nil, sunset: nil, rain: nil)
    }
    var options = IslandOptions()
    options.automaticWeatherLocation = true
    options.weatherEnabled = true
    var published: [String] = []
    source.onUpdate = {
      if let text = $0 { published.append(text) }
      _ = $1
    }
    source.configure(options)
    for _ in 0..<30 where !requested { try await Task.sleep(for: .milliseconds(4)) }
    XCTAssertTrue(requested)
    options.weatherCity = "城市"
    options.automaticWeatherLocation = false
    source.configure(options)
    try await Task.sleep(for: .milliseconds(80))
    source.stop()
    XCTAssertEqual(published, ["城市  9°  晴"])
  }

  func testDeviceNoticePreviewOnBothSurfaces() throws {
    let board = VStack(spacing: 14) {
      ForEach([IslandDeviceKind.seal, .band, .qc35ii, .mini, .laptop], id: \.self) { kind in
        let reading = IslandHeadset.example(kind)
        let camera = CGSize(width: 166, height: 32)
        HStack(alignment: .top, spacing: 22) {
          IslandNoticeView(
            notice: .connected(kind.example), style: .notchAttached(notchSize: camera),
            size: CGSize(width: 316, height: 64), onOpen: {})
          IslandNoticeView(
            notice: .connected(kind.example), style: .floatingCapsule,
            size: CGSize(width: 288, height: 52), onOpen: {})
        }.environment(\.islandOptions, .init(device: reading))
      }
    }.padding(22).background(Color(white: 0.7))
    let r = ImageRenderer(content: board)
    r.scale = 2
    let image = try XCTUnwrap(r.cgImage)
    let attachment = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
    attachment.name = "Device-notices"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
