import AppKit
import SwiftUI
import XCTest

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
