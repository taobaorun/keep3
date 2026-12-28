import AppKit
import SwiftUI
import XCTest
import os

@testable import Keep3

@MainActor
final class ApplicationSurfaceTests: XCTestCase {
  private func window(
    _ id: UInt32, _ x: CGFloat, pid: Int32 = 42, y: CGFloat = 0,
    width: CGFloat = 32, title: String = "Item-0"
  ) -> StatusWindow {
    StatusWindow(
      id: id, pid: pid, frame: CGRect(x: x, y: y, width: width, height: 32),
      visible: x >= 0, name: "sample", title: title)
  }

  private var display: DisplayDescriptor {
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    return DisplayDescriptor(
      frame: frame, visibleFrame: CGRect(x: 0, y: 50, width: 1440, height: 818),
      safeAreaInsets: .init(top: 32, left: 0, bottom: 0, right: 0),
      auxiliaryTopLeftArea: CGRect(x: 0, y: 868, width: 630, height: 32),
      auxiliaryTopRightArea: CGRect(x: 810, y: 868, width: 630, height: 32))
  }

  func testDisabledOnUpgradeAndPersistsOnlyPreference() throws {
    let key = "ApplicationSurfaceTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
    defer { defaults.removePersistentDomain(forName: key) }
    defaults.set(Data(#"{"hoverDelay":1.25}"#.utf8), forKey: "island.options.v1")
    let preferences = IslandPreferences(defaults: defaults)
    XCTAssertFalse(preferences.options.collectMenuBar)
    XCTAssertEqual(preferences.options.hoverDelay, 1.25)
    XCTAssertEqual(preferences.menuBar.mode, .inactive)
    preferences.options.collectMenuBar = true
    XCTAssertTrue(IslandPreferences(defaults: defaults).options.collectMenuBar)
    preferences.options.collectMenuBar = false
    XCTAssertFalse(IslandPreferences(defaults: defaults).options.collectMenuBar)
  }

  func testOnlyContiguousItemsOnCorrectDisplayAndSideAreIncluded() {
    let marker = window(20, -3400, pid: 77, width: 5016)
    let windows = [
      window(2, -3432), window(1, -3464), window(7, -3432, y: 930),
      window(3, 1616), marker, window(9, -4900), window(11, -3432, pid: 77),
    ]
    XCTAssertEqual(StatusWindow.left(of: marker, in: windows).map(\.id), [1, 2])
    XCTAssertFalse(windows[0].matches(window(2, 33, pid: 18)))
    XCTAssertFalse(windows[0].matches(window(2, 33, title: "Item-3")))
    XCTAssertTrue(windows[0].matches(window(2, 33)))
  }

  func testOnePointRoundingDoesNotDropItemsOnEitherSide() {
    let marker = window(9, 101, pid: 77)
    let row = MenuBarRow(marker: marker, windows: [window(1, 68), marker, window(2, 134)])
    XCTAssertEqual(row.left.map(\.id), [1])
    XCTAssertEqual(row.right.map(\.id), [2])
  }

  func testLocalizedControlDescriptionsAndNonbreakingHyphen() {
    for name in ["Batterie", "バッテリー", "Batería", "電池"] {
      XCTAssertEqual(
        MenuBarChoice.systemItem(bundle: "com.apple.controlcenter", title: name)?.name, "电池")
    }
    XCTAssertEqual(
      MenuBarChoice.systemItem(bundle: "com.apple.controlcenter", title: "Wi‑Fi")?.name, "Wi-Fi")
  }

  func testExactStatusEdgeWinsAgainstOverlappingMirror() {
    let marker = window(20, -3635, pid: 77, width: 5016)
    let copy = StatusWindow(
      id: 30, pid: 55, frame: CGRect(x: 1380, y: 0, width: 33, height: 32),
      visible: false, name: "copy", title: "")
    let row = MenuBarRow(marker: marker, windows: [copy, window(1, 1381), window(2, 1413)])
    XCTAssertEqual(row.right.map(\.id), [1, 2])
  }

  func testParkedMirrorCannotReplaceVerifiedIconWhenTheDividerWidens() throws {
    let original = window(90, 1047, pid: 61, width: 38)
    let marker = window(1, -3636, pid: 77, width: 5016)
    let hidden = window(90, -3952, pid: 61, width: 38)
    let copy = window(42, -3952, pid: 61, width: 38)
    let bridge = window(3, -3914, pid: 88, width: 278)
    let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    for list in [[copy, hidden, marker, bridge], [hidden, copy, bridge, marker]] {
      let row = try XCTUnwrap(
        MenuBarRow.locate(
          in: list, id: 1, pid: 77, title: "divider",
          previous: [original]))
      XCTAssertEqual(row.left.map(\.id), [90, 3])
      XCTAssertTrue(
        row.canCover(windows: list, display: display, previous: [original], canOpen: { _ in true }))
      XCTAssertTrue(try XCTUnwrap(row.move(of: original, collect: false)).isCurrent(in: list))
    }
    let near = window(1, -3914, pid: 77, width: 5016)
    for extra in [
      copy, window(43, -3952, pid: 62, width: 38),
      window(44, -3952, pid: 61, width: 38, title: "Another"),
    ] {
      let list = [extra, hidden, near]
      let row = MenuBarRow(marker: near, windows: list, previous: [original])
      XCTAssertEqual(
        row.canCover(windows: list, display: display, previous: [original], canOpen: { _ in true }),
        extra == copy)
    }
  }

  func testCollectionRequiresOwnedMarkerAndCompleteLaunchableInventory() throws {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let marker = window(3, 1264, pid: 77, width: 17, title: "divider")
    let apps = [window(1, 1200, pid: 31), window(2, 1232, pid: 32)]
    let windows = apps + [marker]
    let row = try XCTUnwrap(MenuBarRow.locate(in: windows, id: 3, pid: 77, title: "divider"))
    XCTAssertTrue(
      row.canCover(windows: windows, display: display, previous: [], canOpen: { _ in true }))
    XCTAssertFalse(
      row.canCover(windows: windows, display: display, previous: [], canOpen: { $0.id != 1 }))
    let proxy = [window(1, 1200), window(2, 1232), window(3, 1264, title: "divider")]
    XCTAssertNil(MenuBarRow.locate(in: proxy, id: 3, pid: 77, title: "divider"))
    let broken = [window(1, 1190), apps[1], marker]
    let partial = MenuBarRow(marker: marker, windows: broken)
    XCTAssertFalse(
      partial.canCover(windows: broken, display: display, previous: [], canOpen: { _ in true }))
    let big = window(3, -3752, pid: 77, width: 5016, title: "divider")
    let lost = [window(1, -4100, pid: 31), big]
    let restored = MenuBarRow(marker: big, windows: lost)
    XCTAssertFalse(
      restored.canCover(windows: lost, display: display, previous: apps, canOpen: { _ in true }))
    XCTAssertTrue(
      restored.canCover(windows: [big], display: display, previous: apps, canOpen: { _ in true }))
  }

  func testControlRoutesAreExplicitAndMissingPanesFallBack() throws {
    let owner = "com.apple.controlcenter"
    XCTAssertEqual(MenuBarChoice.systemItem(bundle: owner, title: "StageManager")?.pane, .desktop)
    XCTAssertEqual(MenuBarChoice.systemItem(bundle: owner, title: "User")?.pane, .users)
    XCTAssertNil(MenuBarChoice.systemItem(bundle: owner, title: "NowPlaying"))
    XCTAssertNil(MenuBarChoice.systemItem(bundle: owner, title: "Item-0"))
    XCTAssertTrue(SystemSettingsPane.desktop.links(available: []).isEmpty)
    XCTAssertEqual(
      SystemSettingsPane.vpn.links(available: [SystemSettingsPane.network.rawValue]),
      SystemSettingsPane.network.links(available: nil))
    XCTAssertEqual(
      SystemSettingsPane.calendars.links(available: nil).first?.absoluteString,
      "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars")
    for pane in SystemSettingsPane.allCases {
      let first = try XCTUnwrap(pane.links(available: nil).first)
      XCTAssertEqual(first.scheme, "x-apple.systempreferences")
    }
  }

  private func choice(_ id: UInt32, name: String, system: Bool = false, collected: Bool = false)
    -> MenuBarChoice
  {
    let icon = MenuBarIcon(window: window(id, 128), label: name, fallback: nil)
    return .init(
      icon: icon,
      key: MenuBarChoice.identity(
        bundle: system ? "com.apple.controlcenter" : name, suffix: system ? name : ""),
      symbol: system ? "wifi" : nil, collected: collected)
  }

  func testMenuBarControlsAreIndependentAndFixedItemsExcluded() {
    let bundle = "com.apple.controlcenter"
    XCTAssertEqual(MenuBarChoice.systemItem(bundle: bundle, title: "WiFi")?.name, "Wi-Fi")
    XCTAssertEqual(
      MenuBarChoice.systemItem(bundle: bundle, title: "com.apple.menuextra.battery")?.name, "电池")
    XCTAssertEqual(
      MenuBarChoice.systemItem(bundle: "com.apple.TextInputMenuAgent", title: "Item-0")?.name, "输入法"
    )
    for title in ["", "Clock", "BentoBox", "AudioVideoModule"] {
      XCTAssertNil(MenuBarChoice.systemItem(bundle: bundle, title: title))
    }
    XCTAssertNil(MenuBarChoice.systemItem(bundle: "other", title: "WiFi"))
    let wifi = choice(1, name: "Wi-Fi", system: true)
    let battery = choice(2, name: "电池", system: true)
    XCTAssertNotEqual(wifi.key, battery.key)
    var rules = MenuBarRules()
    rules.learn([wifi, battery], preservingExisting: false)
    rules.request(wifi, collect: true)
    XCTAssertFalse(rules.confirmed(wifi, collect: true, after: [wifi, battery]))
    XCTAssertFalse(
      rules.confirmed(
        wifi, collect: true, after: [choice(77, name: "Wi-Fi", system: true, collected: true)]))
    XCTAssertTrue(
      rules.confirmed(
        wifi, collect: true, after: [choice(1, name: "Wi-Fi", system: true, collected: true)]))
    XCTAssertEqual(rules.choices[battery.key], false)
    XCTAssertEqual(rules.choices[wifi.key], true)
  }

  func testUntrustedNativeToggleSendsAChangeWhileOtherIconsRemainEditable() throws {
    let items = [choice(1, name: "Rex", collected: true), choice(2, name: "AD", collected: true)]
    var rules = MenuBarRules()
    rules.learn(items, preservingExisting: true)
    let view = MenuBarOptionsView(
      enabled: .constant(true), automatic: .constant(true),
      choices: items, mode: .hidden, accessibility: false, screenCapture: false,
      unidentifiedControls: false, rules: rules, pendingKey: nil, failedIDs: [],
      onChange: { item, value in rules.request(item, collect: value) },
      onAccessibility: { XCTFail("A switch edit must not open system settings") },
      onCapture: { XCTFail("A switch edit must not request screen recording") })
    let host = NSHostingView(rootView: view.frame(width: 480))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    func switches(_ view: NSView) -> [NSSwitch] {
      if let toggle = view as? NSSwitch { return [toggle] }
      return view.subviews.flatMap { switches($0) }
    }
    let controls = switches(host)
    XCTAssertEqual(controls.count, 4)
    XCTAssertTrue(controls.allSatisfy(\.isEnabled))
    let toggle = try XCTUnwrap(controls.last)
    toggle.state = .off
    XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
    XCTAssertEqual(items.filter { !rules.desired($0) }.count, 1)
    XCTAssertTrue(items.allSatisfy(\.collected))
  }

  func testUntrustedSwitchIsEditableDurableAndReversible() throws {
    let app = choice(1, name: "Magpie", collected: true)
    var rules = MenuBarRules()
    rules.learn([app], preservingExisting: true)
    rules.request(app, collect: false)
    let saved = try JSONDecoder().decode(MenuBarRules.self, from: JSONEncoder().encode(rules))
    XCTAssertFalse(saved.desired(app))
    XCTAssertTrue(app.collected)
    XCTAssertEqual(
      MenuBarChoiceStatus.resolve(
        app, desired: saved.desired(app), trusted: false, pending: nil, failed: []), .permission)
    XCTAssertEqual(saved.nextChange(in: [app], excluding: [])?.id, app.id)
    rules.request(app, collect: true)
    XCTAssertNil(rules.nextChange(in: [app], excluding: []))
    XCTAssertEqual(
      MenuBarChoiceStatus.resolve(
        app, desired: rules.desired(app), trusted: false, pending: nil, failed: []), .applied)
  }

  func testEditsDuringMoveAreQueuedAndLatestWins() {
    let app = choice(1, name: "AD", collected: true)
    let other = choice(2, name: "Rex", collected: true)
    let moved = choice(1, name: "AD", collected: false)
    var rules = MenuBarRules()
    rules.request(app, collect: false)
    rules.request(other, collect: false)
    XCTAssertEqual(
      MenuBarChoiceStatus.resolve(
        other, desired: false, trusted: true, pending: app.key, failed: []), .queued)
    rules.request(app, collect: true)
    XCTAssertFalse(rules.confirmed(app, collect: false, after: [moved]))
    XCTAssertTrue(rules.desired(app))
    XCTAssertEqual(rules.nextChange(in: [moved, other], excluding: [])?.id, app.id)
    XCTAssertEqual(rules.nextChange(in: [app, other], excluding: [])?.id, other.id)
  }

  func testFailedSwitchDoesNotBlockOtherChangesOrRepeatAutomatically() {
    let app = choice(1, name: "AD", collected: true)
    let other = choice(2, name: "Rex", collected: true)
    var rules = MenuBarRules()
    rules.request(app, collect: false)
    rules.request(other, collect: false)
    XCTAssertEqual(
      MenuBarChoiceStatus.resolve(
        app, desired: false, trusted: true, pending: nil, failed: [app.id]), .failed)
    XCTAssertEqual(rules.nextChange(in: [app, other], excluding: [app.id])?.id, other.id)
    XCTAssertEqual(rules.nextChange(in: [app, other], excluding: [])?.id, app.id)
    XCTAssertEqual(
      MenuBarChoiceStatus.resolve(app, desired: false, trusted: true, pending: app.key, failed: []),
      .moving)
  }

  func testMenuBarRulesMigrateRememberAndApplyOnlyToNewApps() throws {
    let app = choice(1, name: "Rex")
    let wifi = choice(2, name: "Wi-Fi", system: true, collected: true)
    var rules = MenuBarRules()
    XCTAssertTrue(rules.automatic)
    rules.learn([app, wifi], preservingExisting: true)
    XCTAssertEqual(rules.choices[app.key], false)
    XCTAssertEqual(rules.choices[wifi.key], true)
    let b = choice(3, name: "Magpie")
    let input = choice(4, name: "输入法", system: true)
    rules.learn([b, input], preservingExisting: true)
    XCTAssertEqual(rules.choices[b.key], true)
    XCTAssertEqual(rules.choices[input.key], false)
    rules.automatic = false
    let next = choice(5, name: "Notes")
    rules.learn([choice(22, name: "Rex", collected: true), b, next], preservingExisting: false)
    XCTAssertEqual(rules.choices[next.key], false)
    XCTAssertEqual(rules.choices[app.key], false)
    XCTAssertEqual(rules.choices[b.key], true)
    let saved = try JSONEncoder().encode(rules)
    XCTAssertEqual(try JSONDecoder().decode(MenuBarRules.self, from: saved), rules)
    XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("Rex"))
  }

  func testAutomaticSwitchSurvivesMasterOffAndRestart() throws {
    let name = "menuBar." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let preferences = IslandPreferences(defaults: defaults)
    preferences.options.collectMenuBar = true
    preferences.menuBar.setAutomatic(false)
    preferences.options.collectMenuBar = false
    preferences.menuBar.stop()
    let restored = IslandPreferences(defaults: defaults)
    XCTAssertFalse(restored.options.collectMenuBar)
    XCTAssertFalse(restored.menuBar.rules.automatic)
  }

  func testOffscreenMoveKeepsTheWholeDividerAndTargetsOnlyTheRequestedWindow() throws {
    let marker = window(10, -1750, pid: 77, width: 5016)
    let first = window(1, -1814, pid: 44)
    let hidden = window(2, -1782, pid: 42, title: "statusItem")
    let visible = window(3, 3266, pid: 43, title: "WiFi")
    let windows = [
      window(4, -1782, pid: 42, y: 1200), visible, hidden, marker, first, window(8, 4012),
    ]
    let row = MenuBarRow(marker: marker, windows: windows)
    XCTAssertEqual(row.left.map(\.id), [1, 2])
    XCTAssertEqual(row.right.map(\.id), [3])
    let out = try XCTUnwrap(row.move(of: hidden, collect: false))
    XCTAssertTrue(out.isCurrent(in: windows))
    XCTAssertEqual(out.target.x, 3266)
    XCTAssertEqual(out.divider.frame.width, 5016)
    let inward = try XCTUnwrap(row.move(of: visible, collect: true))
    XCTAssertEqual(inward.target.x, -1750)
    XCTAssertEqual(inward.divider.frame.width, 5016)
    XCTAssertNil(row.move(of: visible, collect: false))
    XCTAssertNil(row.move(of: window(2, -1782, pid: 984), collect: false))
    XCTAssertNil(row.move(of: window(3, 3266, pid: 43, title: "Battery"), collect: true))
    XCTAssertFalse(out.isCurrent(in: windows.filter { $0.id != hidden.id }))
    XCTAssertFalse(out.isCurrent(in: windows.filter { $0.id != marker.id }))
    // Construct but never send system events from the test host.
    for plan in [out, inward] {
      let down = try XCTUnwrap(plan.event(.leftMouseDown, at: CGPoint(x: 20000, y: 20000)))
      let up = try XCTUnwrap(plan.event(.leftMouseUp, at: plan.target))
      let abort = try XCTUnwrap(plan.event(.leftMouseUp, at: plan.source.center, cancel: true))
      XCTAssertEqual(NSEvent(cgEvent: down)?.windowNumber, Int(plan.source.id))
      XCTAssertEqual(NSEvent(cgEvent: up)?.windowNumber, Int(marker.id))
      XCTAssertEqual(NSEvent(cgEvent: abort)?.windowNumber, Int(plan.source.id))
      XCTAssertTrue(down.flags.contains(.maskCommand))
      XCTAssertFalse(up.flags.contains(.maskCommand))
      XCTAssertEqual(down.getIntegerValueField(.eventTargetUnixProcessID), Int64(plan.source.pid))
      XCTAssertEqual(up.getIntegerValueField(.eventTargetUnixProcessID), Int64(plan.source.pid))
      XCTAssertEqual(up.location, plan.target)
      XCTAssertNil(plan.event(.leftMouseDragged, at: plan.target))
    }
  }

  func testNoMoveThroughAnExposedDividerOrAmbiguousMirror() {
    let hidden = window(1, -32)
    let narrow = window(9, 0, pid: 77)
    let normal = MenuBarRow(marker: narrow, windows: [narrow, hidden])
    XCTAssertNil(normal.move(of: hidden, collect: false))
    let marker = window(10, -2000, pid: 77, width: 5016)
    let copy = window(12, -2032)
    let mirror = MenuBarRow(marker: marker, windows: [copy, marker])
    XCTAssertNil(mirror.move(of: hidden, collect: false))
    let clock = window(18, 3016, pid: 33, title: "Clock")
    XCTAssertNil(
      MenuBarRow(marker: marker, windows: [clock, marker]).move(of: clock, collect: true))
  }

  func testOrderBeforeAndAfterExcludingOneMiddleItemNeverExposesItsNeighbours() throws {
    let marker = window(10, -1750, pid: 77, width: 5016)
    var original: [StatusWindow] = []
    for index in 1...9 {
      let x = marker.frame.minX - CGFloat((10 - index) * 32)
      original.append(window(UInt32(index), x, pid: Int32(90 + index)))
    }
    let before = MenuBarRow(marker: marker, windows: [marker] + original)
    let plan = try XCTUnwrap(before.move(of: original[4], collect: false))
    let nextMarker = window(10, -1782, pid: 77, width: 5016)
    let remaining = original.filter { $0.id != plan.source.id }
    let next = remaining.enumerated().map { i, w in
      window(w.id, nextMarker.frame.minX - CGFloat(8 - i) * 32, pid: w.pid)
    }
    let after = MenuBarRow(
      marker: nextMarker, windows: next + [nextMarker, window(5, 3234, pid: 95)])
    XCTAssertEqual(before.left.count, 9)
    XCTAssertEqual(after.left.map(\.id), [1, 2, 3, 4, 6, 7, 8, 9])
    XCTAssertEqual(after.right.map(\.id), [5])
    XCTAssertTrue(after.left.allSatisfy { !$0.visible })
    XCTAssertEqual(after.side(of: plan.source), false)
    XCTAssertEqual(before.marker.frame.width, after.marker.frame.width)
  }

  func testFailedChoiceReflectsRealPositionAndHasNoRetryButton() throws {
    let item = choice(1, name: "测试应用", collected: true)
    var rules = MenuBarRules()
    rules.request(item, collect: false)
    let view = MenuBarOptionsView(
      enabled: .constant(true), automatic: .constant(true), choices: [item],
      mode: .hidden, accessibility: true, screenCapture: true, unidentifiedControls: false,
      rules: rules, pendingKey: nil,
      failedIDs: [item.id], onChange: { _, _ in }, onAccessibility: {}, onCapture: {})
    let host = NSHostingView(rootView: view.frame(width: 480))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    func flatten(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap { flatten($0) } }
    let controls = flatten(host)
    XCTAssertFalse(controls.compactMap { $0 as? NSButton }.contains { $0.title == "重试" })
    let switches = controls.compactMap { $0 as? NSSwitch }
    XCTAssertEqual(switches.count, 3)
    XCTAssertTrue(switches.allSatisfy { $0.isEnabled && $0.state == .on })
  }

  func testRealignOnlyTheDividerWhenPinnedItemsAreAlreadyAdjacent() {
    let marker = window(91, 1075, pid: 9292, width: 17)
    let collected = window(11, 996, width: 32)
    let pinned = window(12, 1028, width: 47)
    let system = window(13, 1092, width: 33)
    let row = MenuBarRow(marker: marker, windows: [collected, pinned, marker, system])
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    XCTAssertEqual(
      row.preferredDividerPosition(in: bounds, collecting: [11: true, 12: false]), 395)
    XCTAssertEqual(row.preferredDividerPosition(in: bounds, collecting: [11: true]), 395)
    XCTAssertNil(row.preferredDividerPosition(in: bounds, collecting: [11: true, 12: true]))
    XCTAssertNil(row.preferredDividerPosition(in: bounds, collecting: [11: false, 12: true]))
    XCTAssertNil(
      row.preferredDividerPosition(in: bounds, collecting: [11: true, 12: false, 13: true]))
    XCTAssertNil(
      row.preferredDividerPosition(in: bounds.offsetBy(dx: 1440, dy: 0), collecting: [11: true]))
    XCTAssertEqual(
      row.preferredDividerPosition(
        in: bounds, collecting: [11: true, 12: true, 13: true]), 315)
    let wide = window(92, -3924, pid: 9292, width: 5016)
    let parked = MenuBarRow(marker: wide, windows: [wide, system])
    XCTAssertNil(parked.preferredDividerPosition(in: bounds, collecting: [13: true]))
  }

  func testInitialDividerRetainsRightSideSystemItems() {
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let items = [
      window(1, 1016), window(2, 1048), window(3, 1080, pid: 99),
      window(4, 1112, pid: 99, width: 88), window(5, 2000),
    ]
    XCTAssertEqual(
      StatusWindow.initialPosition(in: items, display: bounds, system: { $0 == 99 }), 120)
    XCTAssertNil(StatusWindow.initialPosition(in: items, display: bounds, system: { _ in true }))
  }

  func testMenuRefreshAndStopDiscardOldItems() {
    let store = MenuBarStore()
    store.updateIcons([
      window(1, 70), window(2, 102, title: "Clock"), window(3, 134, title: "BentoBox"),
      window(4, 166, title: "AudioVideoModule"),
    ])
    XCTAssertEqual(store.icons.map(\.id), [1])
    store.updateIcons([window(12, 88)])
    XCTAssertEqual(store.icons.map(\.id), [12])
    store.stop()
    XCTAssertTrue(store.icons.isEmpty)
  }

  func testTwoRowsCoverEveryIconOnceAndClampAtEitherEdge() {
    for width in [300.0, 372, 420] {
      for count in 0...65 {
        let grid = ApplicationGridLayout(width: width, count: count)
        var pages = [Int]()
        for page in 0..<grid.pages {
          let rows = grid.rows(page: page)
          XCTAssertLessThanOrEqual(rows.count, 2)
          for row in rows {
            XCTAssertLessThanOrEqual(CGFloat(row.count) * grid.cellWidth, width - 42)
            pages.append(contentsOf: row)
          }
          if rows.count == 2 { XCTAssertLessThanOrEqual(abs(rows[0].count - rows[1].count), 1) }
        }
        XCTAssertEqual(pages, Array(0..<count))
        XCTAssertEqual(grid.clamped(-1), 0)
        XCTAssertEqual(grid.clamped(100), grid.pages - 1)
      }
    }
  }

  func testApplicationsOnlyJoinsExplicitExpansionAndReturnsToTheSource() {
    let available: Set<SurfaceComponentID> = [.media, .calendar, .priorities]
    let pages = ExpandedSurfaceChoice.choices(
      available: available, pairing: .off, calendarAuthorized: true, applicationsEnabled: true)
    XCTAssertEqual(pages, [.priorities, .player, .calendar, .applications])
    XCTAssertEqual(ExpandedSurfaceChoice.calendar.neighbour(.next, in: pages), .applications)
    XCTAssertEqual(ExpandedSurfaceChoice.applications.neighbour(.next, in: pages), .priorities)
    XCTAssertNil(ExpandedSurfaceChoice.applications.owner)
    for source in available {
      XCTAssertEqual(
        ExpandedSurfaceChoice.resolve(
          selected: source, override: .applications, available: pages,
          options: .init(), isPlaying: true, hasImminentEvent: false), .applications)
      let regular = ExpandedSurfaceChoice.choices(
        available: available, pairing: .off, calendarAuthorized: true)
      XCTAssertNotEqual(
        ExpandedSurfaceChoice.resolve(
          selected: source, override: .applications, available: regular,
          options: .init(), isPlaying: true, hasImminentEvent: false), .applications)
    }
    let onlyFocus = ExpandedSurfaceChoice.choices(
      available: [.priorities], pairing: .off,
      calendarAuthorized: false, applicationsEnabled: true)
    XCTAssertEqual(onlyFocus, [.priorities, .applications])
  }

  func testApplicationsKeepDetailsWidthWithoutChangingCompactLayout() throws {
    let focus = try FocusItem(title: "交付演示")
    let flat = DisplayDescriptor(
      frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
      visibleFrame: CGRect(x: 1440, y: 50, width: 1920, height: 1006), safeAreaInsets: .zero,
      auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
    for screen in [display, flat] {
      let attached = screen.safeAreaInsets.top > 0
      let metrics = SurfaceMetrics.focus(
        compactWidth: attached ? 380 : 280,
        contentClass: .supportingContent, attached: attached)
      for expanded in [false, true] {
        let activities: [TopSurfacePanelContent] = [
          .focus(
            TopSurfaceContent(
              item: focus, position: 1, itemCount: 1, isCurrentFocus: true, isExpanded: expanded)),
          .media(
            .init(
              sessionID: "m", contentRevision: 1, isExpanded: expanded, areControlsEnabled: true)),
          .calendar(.init(state: .disabled, level: expanded ? .expanded : .compact, revision: 1)),
        ]
        for activity in activities {
          let native = activity.layout(
            on: screen, focusMetrics: metrics, keyboardNavigationActive: false
          )
          .reservingMotionSpace(on: screen)
          let normal = MenuBarGeometry.aligned(
            native, level: activity.level, display: screen, focus: metrics)
          if !expanded { XCTAssertEqual(normal, native) }
          if !expanded, case .media = activity {
            XCTAssertEqual(normal.surfaceFrameInScreen.width, attached ? 268 : 310)
          }
          let apps = TopSurfacePanelContent.applications(returningTo: activity)
          let layout = MenuBarGeometry.aligned(
            apps.layout(on: screen, focusMetrics: metrics, keyboardNavigationActive: false)
              .reservingMotionSpace(on: screen), level: .expanded, display: screen, focus: metrics)
          XCTAssertEqual(layout.surfaceFrameInScreen.width, attached ? 380 : 310)
          if expanded {
            XCTAssertEqual(normal.surfaceFrameInScreen.width, layout.surfaceFrameInScreen.width)
          }
          XCTAssertEqual(layout.surfaceFrameInScreen.midX, screen.frame.midX)
          XCTAssertEqual(
            apps.atRest(calendar: .disabled, showsFocusTitle: true),
            activity.atRest(calendar: .disabled, showsFocusTitle: true))
        }
      }
    }
  }

  func testApplicationsHorizontalSwipeNeverSelectsATrackAndVerticalCycleStillWorks() {
    var recognizer = SurfaceGestureRecognizer()
    recognizer.updateContext(
      .init(
        component: .media, level: .expanded, generation: 1, mediaSessionID: "test",
        swipeUpCloses: true, applications: true))
    func swipe(_ x: CGFloat, _ y: CGFloat) -> SurfaceGestureIntent? {
      _ = recognizer.handle(
        .init(deltaX: x, deltaY: y, isPrecise: true, physicalPhase: .began, momentumPhase: .none))
      return recognizer.handle(
        .init(deltaX: 0, deltaY: 0, isPrecise: true, physicalPhase: .ended, momentumPhase: .none))
    }
    XCTAssertEqual(swipe(36, 0), .nextItem)
    XCTAssertEqual(swipe(-36, 0), .previousItem)
    XCTAssertEqual(swipe(0, 35), .nextComponent)
    XCTAssertEqual(swipe(0, -35), .retreatDepth)
    let store = MenuBarStore()
    store.updateIcons((1...24).map { window(UInt32($0), 20, pid: pid_t(500000 + $0)) })
    store.pageApplications(.next, width: 300)
    XCTAssertEqual(store.applicationPage, 1)
    store.pageApplications(.next, width: 300)
    store.pageApplications(.next, width: 300)
    XCTAssertEqual(store.applicationPage, 2)
    store.beginApplications()
    XCTAssertEqual(store.applicationPage, 0)
  }

  func testOptionClickIsScopedAndDoesNotStealStandardClicks() throws {
    let layout = DisplayGeometry(descriptor: display, metrics: .media).layout(level: .compact)
    let media = TopSurfacePanelContent.media(
      .init(sessionID: "track", contentRevision: 1, isExpanded: false, areControlsEnabled: true))
    var choices = [ExpandedSurfaceChoice]()
    var top = 0
    let panel = TopSurfacePanel(
      layout: layout, content: media,
      actions: .init(
        onTopEdge: { top += 1 }, onSelectExpanded: { choices.append($0) }), menuBar: MenuBarStore())
    defer { panel.retire() }
    let point = CGPoint(
      x: layout.surfaceFrameInScreen.midX, y: layout.surfaceFrameInScreen.maxY - 0.5)
    func click(_ modifiers: NSEvent.ModifierFlags) throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        XCTAssertTrue(panel.handlePointerEvent(event, inScreen: point))
      }
    }
    try click(.option)
    XCTAssertTrue(choices.isEmpty)
    var options = IslandRenderOptions()
    options.preferences.collectMenuBar = true
    panel.configure(options)
    try click([])
    try click(.option)
    XCTAssertEqual(choices, [.applications])
    XCTAssertEqual(top, 2)
  }

  func testStatusOwnerSurvivesReplacingAStaleBundleAndMovingTheRunningApp() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let url = root.appendingPathComponent("Player.app")
    let replacement = root.appendingPathComponent("Update.app")
    let moved = root.appendingPathComponent("新播放器.app")
    let id = "dev.keep3.fixture.\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(at: root) }
    func makeApp(at path: URL, name: String, version: String) throws -> URL {
      let bin = path.appendingPathComponent("Contents/MacOS")
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      let plist = [
        "CFBundleIdentifier": id, "CFBundleExecutable": name,
        "CFBundleVersion": version, "CFBundlePackageType": "APPL",
      ]
      try PropertyListEncoder().encode(plist).write(
        to: path.appendingPathComponent("Contents/Info.plist"))
      let executable = bin.appendingPathComponent(name)
      try Data().write(to: executable)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: executable.path)
      return executable
    }
    let first = try makeApp(at: url, name: "Original", version: "1")
    // Keep the original Bundle alive just as a long-running menu-bar process can.
    let cached = try XCTUnwrap(Bundle(url: url))
    XCTAssertEqual(cached.executableURL?.path, first.path)
    XCTAssertEqual(
      ApplicationDestination.launchableURL(bundleID: id, bundle: url, executable: first)?.path,
      url.path)
    _ = try makeApp(at: replacement, name: "Updated", version: "2")
    try FileManager.default.removeItem(at: url)
    try FileManager.default.moveItem(at: replacement, to: url)
    let updated = url.appendingPathComponent("Contents/MacOS/Updated")
    XCTAssertEqual(
      ApplicationDestination.launchableURL(bundleID: id, bundle: url, executable: updated)?.path,
      url.path)
    XCTAssertEqual(
      ApplicationDestination.launchableURL(bundleID: id, bundle: url, executable: nil)?.path,
      url.path)
    try FileManager.default.moveItem(at: url, to: moved)
    let live = moved.appendingPathComponent("Contents/MacOS/Updated")
    XCTAssertEqual(
      ApplicationDestination.launchableURL(bundleID: id, bundle: url, executable: live)?.path,
      moved.path)
    XCTAssertNil(
      ApplicationDestination.launchableURL(bundleID: id, bundle: url, executable: updated))
    XCTAssertNil(
      ApplicationDestination.launchableURL(bundleID: "other", bundle: moved, executable: live))
    try FileManager.default.removeItem(at: live)
    XCTAssertNil(
      ApplicationDestination.launchableURL(bundleID: id, bundle: moved, executable: live))
    withExtendedLifetime(cached) {}
  }

  func testEmbeddedStatusOwnerMustHaveAMatchingHelperAndLaunchableHost() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let host = root.appendingPathComponent("Host.app")
    let helper = host.appendingPathComponent("Contents/Library/LoginItems/Agent.app")
    func write(_ path: URL, id: String, name: String) throws {
      let bin = path.appendingPathComponent("Contents/MacOS")
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      let info = ["CFBundleIdentifier": id, "CFBundleExecutable": name]
      try PropertyListEncoder().encode(info).write(
        to: path.appendingPathComponent("Contents/Info.plist"))
    }
    try write(host, id: "dev.keep3.host", name: "Host")
    try write(helper, id: "dev.keep3.agent", name: "Agent")
    let bin = host.appendingPathComponent("Contents/MacOS/Host")
    let executable = helper.appendingPathComponent("Contents/MacOS/Agent")
    func resolve() -> URL? {
      ApplicationDestination.launchableURL(
        bundleID: "dev.keep3.agent", bundle: helper,
        executable: executable)
    }
    try Data().write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    XCTAssertNil(resolve())
    try Data().write(to: bin)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
    XCTAssertEqual(resolve()?.path, host.path)
    try write(helper, id: "dev.keep3.another", name: "Agent")
    XCTAssertNil(resolve())
    try write(helper, id: "dev.keep3.agent", name: "Agent")
    try write(host, id: "dev.keep3.host", name: "../MacOS/Host")
    XCTAssertNil(resolve())
  }

  func testShortcutValidationAndLaunchTargets() throws {
    XCTAssertNil(ApplicationShortcut(key: 0, characters: "a", flags: []))
    XCTAssertNil(ApplicationShortcut(key: 0, characters: "A", flags: .shift))
    let key = try XCTUnwrap(
      ApplicationShortcut(key: 0, characters: "a", flags: [.option, .command]))
    XCTAssertEqual(key.label, "⌥⌘A")
    XCTAssertNotEqual(key.carbonFlags, 0)
    XCTAssertEqual(
      try JSONDecoder().decode(ApplicationShortcut.self, from: JSONEncoder().encode(key)), key)
    let url = URL(
      fileURLWithPath: "/Applications/Example.app/Contents/Library/LoginItems/Helper.app")
    XCTAssertEqual(
      ApplicationDestination.applicationURL(for: url)?.path, "/Applications/Example.app")
    XCTAssertNil(ApplicationDestination.applicationURL(for: URL(fileURLWithPath: "/bin/tool")))
    XCTAssertEqual(
      MenuBarChoice.systemItem(bundle: "com.apple.controlcenter", title: "WiFi")?.pane.rawValue,
      "com.apple.wifi-settings-extension")
    XCTAssertEqual(
      MenuBarChoice.systemItem(bundle: "com.apple.TextInputMenuAgent", title: "")?.pane.rawValue,
      "com.apple.Keyboard-Settings.extension")
  }
}

@MainActor
private final class MenuBarTestClock: AppTimerScheduling {
  final class Token: AppTimerCancellation {
    var cancelled = false
    func cancel() { cancelled = true }
  }
  var now = ContinuousClock.now
  var next: (TimeInterval, Token, @MainActor () -> Void)?
  var delay: TimeInterval? { next.flatMap { $0.1.cancelled ? nil : $0.0 } }

  func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
    -> any AppTimerCancellation
  {
    let token = Token()
    next = (delay, token, action)
    return token
  }

  func advance() async throws {
    let (delay, token, run) = try XCTUnwrap(next)
    XCTAssertFalse(token.cancelled)
    now += .seconds(delay)
    next = nil
    run()
    let timeout = ContinuousClock.now + .seconds(2)
    while next == nil && ContinuousClock.now < timeout { await Task.yield() }
    XCTAssertNotNil(next)
  }
}

@MainActor
private final class TestDivider: MenuBarDivider {
  struct Snapshot {
    var wide = false
    var missing = false
    var gap = false
    var unknown = false
    var collapsed = false
    var full = 0
    var probes = 0
    var onMain = false
  }
  let state = OSAllocatedUnfairLock(initialState: Snapshot())
  var installed = false
  var installs = 0
  var id: CGWindowID? { installed ? 21 : nil }
  func install(using windows: [StatusWindow]) {
    installed = true
    installs += 1
  }
  func reposition(to distance: CGFloat) { XCTFail("Unexpected divider move") }
  func setWide(_ wide: Bool) { state.withLock { $0.wide = wide } }
  func remove() {
    setWide(false)
    installed = false
  }

  func store(_ clock: MenuBarTestClock) -> MenuBarStore {
    let reader = MenuBarWindowReader { [state] ids in
      state.withLock { sample in
        if ids == nil { sample.full += 1 } else { sample.probes += 1 }
        sample.onMain = sample.onMain || Thread.isMainThread
        if sample.missing { return [] }
        let width: CGFloat = sample.wide && !sample.collapsed ? 5000 : 17
        let marker = StatusWindow(
          id: 21, pid: getpid(), frame: CGRect(x: 1200 - width, y: 0, width: width, height: 32),
          visible: true, name: "", title: "")
        if !sample.gap && !sample.unknown { return [marker] }
        let orphan = StatusWindow(
          id: 22, pid: 1_234_567,
          frame: CGRect(x: 1200 - width - (sample.unknown ? 32 : 40), y: 0, width: 32, height: 32),
          visible: !sample.wide, name: "", title: "")
        return [marker, orphan]
      }
    }
    return MenuBarStore(
      defaults: UserDefaults(suiteName: "MenuBarMonitor.\\(UUID())")!,
      reader: reader, divider: self, timer: clock, now: { clock.now }, observeWorkspace: false)
  }
}

@MainActor
final class MenuBarMonitorTests: XCTestCase {
  private func start(_ store: MenuBarStore, _ clock: MenuBarTestClock) async throws {
    store.setActive(true)
    XCTAssertNil(clock.delay)
    store.setSurfaceAvailable(true)
    for _ in 0..<4 { try await clock.advance() }
    XCTAssertEqual(store.mode, .hidden)
  }

  func testHourAtRestUsesIncrementalChecksAndRejectsStaleCallbacks() async throws {
    let clock = MenuBarTestClock()
    let divider = TestDivider()
    let store = divider.store(clock)
    defer { store.stop() }
    try await start(store, clock)
    let initial = divider.state.withLock { $0.full }
    for _ in 0..<120 {
      XCTAssertEqual(clock.delay, 30)
      try await clock.advance()
    }
    let snapshot = divider.state.withLock { $0 }
    XCTAssertEqual(snapshot.full - initial, 24)
    XCTAssertEqual(snapshot.probes, 96)
    XCTAssertFalse(snapshot.onMain)
    let stale = try XCTUnwrap(clock.next?.2)
    for _ in 0..<100 { store.applicationsChanged() }
    stale()
    try await clock.advance()
    XCTAssertEqual(divider.state.withLock { $0.full }, snapshot.full + 1)
    let pending = try XCTUnwrap(clock.next?.2)
    store.setActive(false)
    pending()
    await Task.yield()
    XCTAssertEqual(store.mode, .inactive)
    XCTAssertNil(clock.delay)
    XCTAssertFalse(divider.installed)
    XCTAssertEqual(divider.state.withLock { $0.full }, snapshot.full + 1)
  }

  func testPersistentFailureRecoversWithoutRestartOrUserIntervention() async throws {
    for missing in [false, true] {
      let clock = MenuBarTestClock()
      let divider = TestDivider()
      let store = divider.store(clock)
      defer { store.stop() }
      var changes = [MenuBarStore.Mode]()
      store.onAvailabilityChange = { changes.append(store.mode) }
      try await start(store, clock)
      divider.state.withLock {
        $0.missing = missing
        $0.gap = !missing
      }
      for _ in 0..<6 { try await clock.advance() }
      XCTAssertEqual(store.mode, .unavailable)
      XCTAssertEqual(store.problem, missing ? .missingDivider : .incompleteRow)
      XCTAssertFalse(divider.state.withLock { $0.wide })
      for delay in [3.0, 10, 30, 120, 120] {
        XCTAssertEqual(clock.delay, delay)
        try await clock.advance()
      }
      divider.state.withLock {
        $0.missing = false
        $0.gap = false
      }
      if missing { try await clock.advance() }
      try await clock.advance()
      XCTAssertFalse(divider.state.withLock { $0.wide })
      try await clock.advance()
      XCTAssertTrue(divider.state.withLock { $0.wide })
      try await clock.advance()
      XCTAssertEqual(store.mode, .hidden)
      XCTAssertNil(store.problem)
      XCTAssertEqual(changes, [.unavailable, .hidden])
      XCTAssertEqual(divider.installs, missing ? 2 : 1)
      store.onAvailabilityChange = nil
    }
  }

  func testSleepAndScreenChangesDoNotAccumulateScansOrFailures() async throws {
    let clock = MenuBarTestClock()
    let divider = TestDivider()
    let store = divider.store(clock)
    defer { store.stop() }
    try await start(store, clock)
    for _ in 0..<100 {
      divider.state.withLock { $0.missing = true }
      store.layoutChanged()
      try await clock.advance()
      let stale = try XCTUnwrap(clock.next?.2)
      store.setSurfaceAvailable(false)
      let previous = divider.state.withLock { $0.full + $0.probes }
      stale()
      store.applicationsChanged()
      store.refreshSettings()
      store.layoutChanged()
      clock.now += .seconds(1800)
      await Task.yield()
      XCTAssertNil(clock.delay)
      XCTAssertEqual(previous, divider.state.withLock { $0.full + $0.probes })
      store.setSurfaceAvailable(true)
      divider.state.withLock { $0.missing = false }
      try await clock.advance()
      XCTAssertEqual(store.mode, .hidden)
      XCTAssertEqual(clock.delay, 30)
    }
    XCTAssertEqual(divider.installs, 1)
  }

  func testOneHundredDisplayReconfigurationsCancelOldGeometry() async throws {
    let clock = MenuBarTestClock()
    let divider = TestDivider()
    let store = divider.store(clock)
    defer { store.stop() }
    try await start(store, clock)
    for _ in 0..<100 {
      divider.state.withLock { $0.collapsed = true }
      store.layoutChanged()
      try await clock.advance()
      let stale = try XCTUnwrap(clock.next?.2)
      clock.now += .seconds(4)
      store.layoutChanged()
      stale()
      divider.state.withLock { $0.collapsed = false }
      try await clock.advance()
      XCTAssertEqual(store.mode, .hidden)
      XCTAssertEqual(clock.delay, 30)
    }
    XCTAssertEqual(divider.installs, 1)
  }

  func testUnknownItemIsNeverCoveredAndManualRefreshVerifiesBothLayouts() async throws {
    let clock = MenuBarTestClock()
    let divider = TestDivider()
    let store = divider.store(clock)
    defer { store.stop() }
    divider.state.withLock { $0.unknown = true }
    store.setActive(true)
    store.setSurfaceAvailable(true)
    for _ in 0..<7 {
      try await clock.advance()
      XCTAssertFalse(divider.state.withLock { $0.wide })
    }
    XCTAssertEqual(store.mode, .unavailable)
    XCTAssertEqual(store.problem, .unknownOwner)
    divider.state.withLock { $0.unknown = false }
    store.reorganize()
    try await clock.advance()
    XCTAssertFalse(divider.state.withLock { $0.wide })
    try await clock.advance()
    XCTAssertTrue(divider.state.withLock { $0.wide })
    divider.state.withLock { $0.collapsed = true }
    try await clock.advance()
    XCTAssertEqual(store.mode, .unavailable)
    XCTAssertEqual(store.problem, .collapsedDivider)
    XCTAssertFalse(divider.installed)
    divider.state.withLock { $0.collapsed = false }
    store.reorganize()
    for _ in 0..<4 { try await clock.advance() }
    XCTAssertEqual(store.mode, .hidden)
    XCTAssertNil(store.problem)
  }

  func testManualRecoveryPreemptsLongBackoffAndDisableStopsRecovery() async throws {
    let clock = MenuBarTestClock()
    let divider = TestDivider()
    let store = divider.store(clock)
    defer { store.stop() }
    try await start(store, clock)
    divider.state.withLock { $0.missing = true }
    for _ in 0..<9 { try await clock.advance() }
    XCTAssertEqual(clock.delay, 120)
    store.reorganize()
    XCTAssertLessThan(try XCTUnwrap(clock.delay), 1)
    store.setActive(false)
    store.layoutChanged()
    store.refreshSettings()
    XCTAssertNil(clock.delay)
    XCTAssertEqual(store.mode, .inactive)
  }
}
