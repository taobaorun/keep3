import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class EditorWindowControllerTests: XCTestCase {
  private final class ShortcutWindow: NSWindow {
    var routesKeys = false
    override var isKeyWindow: Bool { routesKeys }
  }

  func testArchiveKeyEquivalentIsLocalAndUndoRestoresTheSelectedCard() throws {
    let (preferences, defaults, suiteName) = makePreferences()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let model = AppModel()
    let first = try XCTUnwrap(model.addItem(title: "One"))
    let second = try XCTUnwrap(model.addItem(title: "Two"))
    model.selectItem(id: first)
    let controller = EditorWindowController(model: model, preferences: preferences)
    let host = try XCTUnwrap(controller.window?.contentView)
    let window = ShortcutWindow(
      contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    controller.window?.contentView = nil
    window.contentView = host
    // Model the key and non-key states without taking focus from another app.
    // Never send this system-wide, where a screenshot utility can claim it.
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: "A", charactersIgnoringModifiers: "A", isARepeat: false, keyCode: 0))
    XCTAssertFalse(host.performKeyEquivalent(with: event))
    XCTAssertEqual(model.state.items.map(\.id), [first, second])
    window.routesKeys = true
    XCTAssertTrue(host.performKeyEquivalent(with: event))
    XCTAssertEqual(model.state.items.map(\.id), [second])
    let undo = try XCTUnwrap(model.pendingArchiveUndo)
    model.undoArchive(operationID: undo.operationID)
    XCTAssertEqual(model.state.items.map(\.id), [first, second])
    XCTAssertEqual(model.selectedItemID, first)
  }

  func testFirstCardAndTheTwoSlotEditorUseAllAvailableHeight() {
    let first = CardLayout(height: 375, expanded: 0, slots: 1)
    XCTAssertEqual(first.height(at: 0), 375)
    let singleItem = CardLayout(height: 375, expanded: 0, slots: 2)
    XCTAssertEqual(singleItem.height(at: 0) + CardLayout.spacing + singleItem.height(at: 1), 375)
    XCTAssertGreaterThan(singleItem.height(at: 0), singleItem.height(at: 1))
  }

  func testEditorUsesTheCardRootAndKeepsTheSameWindow() throws {
    let (preferences, defaults, suiteName) = makePreferences()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let model = AppModel()
    let controller = EditorWindowController(model: model, preferences: preferences)
    let original = try XCTUnwrap(controller.window)
    defer { original.orderOut(nil) }
    let content = try XCTUnwrap(original.contentView as? NSHostingView<RootView>)
    XCTAssertTrue(content.rootView.model === model)
    controller.showEditor(activate: false)
    XCTAssertTrue(original.isVisible)
    original.close()
    controller.showEditor(activate: false)
    XCTAssertTrue(controller.window === original)
    XCTAssertTrue(original.isVisible)
  }

  func testSettingsHasItsOwnReusableWindowWithoutShowingEditor() throws {
    let (preferences, defaults, suiteName) = makePreferences()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let controller = EditorWindowController(model: AppModel(), preferences: preferences)
    let editor = try XCTUnwrap(controller.window)
    controller.showSettings(activate: false)
    let settings = controller.settingsWindow
    defer { settings.orderOut(nil) }
    XCTAssertFalse(editor.isVisible)
    XCTAssertTrue(settings.isVisible)
    XCTAssertFalse(settings === editor)
    XCTAssertEqual(settings.title, "Keep3 设置")
    settings.close()
    XCTAssertFalse(settings.isVisible)
    controller.showSettings(activate: false)
    XCTAssertTrue(controller.settingsWindow === settings)
    XCTAssertTrue(settings.isVisible)
  }

  func testOpeningAuxiliaryWindowsPreservesExpandedCardAndFocus() throws {
    let (preferences, defaults, suiteName) = makePreferences()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let model = AppModel()
    let focus = try XCTUnwrap(model.addItem(title: "一"))
    let editing = try XCTUnwrap(model.addItem(title: "二"))
    let controller = EditorWindowController(model: model, preferences: preferences)
    let editor = try XCTUnwrap(controller.window)
    controller.showEditor(activate: false)
    let root = try XCTUnwrap(editor.contentView as? NSHostingView<RootView>).rootView
    defer {
      editor.orderOut(nil)
      controller.settingsWindow.orderOut(nil)
      controller.historyWindow.orderOut(nil)
    }
    controller.showHistory(activate: false)
    controller.showSettings(activate: false)
    XCTAssertTrue(controller.settingsWindow.isVisible)
    XCTAssertTrue(controller.historyWindow.isVisible)
    XCTAssertFalse(controller.settingsWindow === controller.historyWindow)
    XCTAssertTrue(editor.isVisible)
    XCTAssertTrue(root.model === model)
    XCTAssertEqual(model.selectedItemID, editing)
    XCTAssertEqual(model.state.currentFocusID, focus)
    controller.settingsWindow.close()
    XCTAssertTrue(editor.isVisible)
    XCTAssertTrue(controller.historyWindow.isVisible)
  }

  func testCardStaysAboveItsNeighbourUntilTheShadowSettles() throws {
    // Overlap a folded blue card and an expanded red one. Sample their centre
    // and the white space just outside the cards, independently of blur radius.
    func render(lift: Double) throws -> (blueInFront: Bool, shadow: CGFloat) {
      let scene = ZStack {
        Color.white
        CardArtwork.shape.fill(.red)
          .frame(width: 180, height: 64)
          .modifier(CardLift(progress: 0, expanded: true))
        CardArtwork.shape.fill(.blue)
          .frame(width: 180, height: 64)
          .modifier(CardLift(progress: lift, expanded: false))
      }
      .frame(width: 240, height: 120)
      .environment(\.colorScheme, .light)
      let renderer = ImageRenderer(content: scene)
      let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      func sample(_ y: Int) throws -> NSColor {
        try XCTUnwrap(bitmap.colorAt(x: 120, y: y)?.usingColorSpace(.sRGB))
      }
      let centre = try sample(60)
      let shadow = try 1 - min(sample(22).redComponent, sample(98).redComponent)
      return (centre.blueComponent > centre.redComponent, shadow)
    }

    let lifted = try render(lift: 1)
    let landing = try render(lift: 0.5)
    let resting = try render(lift: 0)
    XCTAssertTrue(lifted.blueInFront)
    XCTAssertTrue(landing.blueInFront)
    XCTAssertFalse(resting.blueInFront)
    XCTAssertGreaterThan(lifted.shadow, landing.shadow)
    XCTAssertGreaterThan(landing.shadow, resting.shadow)
    XCTAssertEqual(resting.shadow, 0, accuracy: 0.01)
  }

  func testReorderPreviewsEveryDestinationWithoutMovingTheNewItemRow() {
    for count in [2, 3] {
      for expanded in [0, 1, 2, nil] where expanded == nil || (expanded ?? 0) < count {
        let layout = CardLayout(height: 390, expanded: expanded)
        for source in 0..<count {
          for target in 0..<count {
            var drag = CardReorder(id: UUID(), source: source, count: count, layout: layout)
            let delta = layout.landingOffset(from: source, to: target)
            drag.track(delta)
            XCTAssertEqual(drag.destination, target)
            var indices = Array(0..<count)
            indices.insert(indices.remove(at: source), at: target)
            var y: CGFloat = 0
            for index in indices {
              let actual = layout.top(at: index) + drag.displacement(at: index)
              XCTAssertEqual(actual, y, accuracy: 0.01)
              y += layout.height(at: index) + CardLayout.spacing
            }
            XCTAssertEqual(drag.displacement(at: count), 0)
          }
        }
      }
    }
  }

  func testReorderFollowsThePointerAndDoesNotChatterAroundTheBoundary() {
    let layout = CardLayout(height: 390, expanded: 0)
    var drag = CardReorder(id: UUID(), source: 0, count: 3, layout: layout)
    let half = (layout.height(at: 1) + CardLayout.spacing) / 2
    XCTAssertFalse(drag.track(half - 1))
    XCTAssertEqual(drag.offset, half - 1)
    XCTAssertTrue(drag.track(half + 8))
    XCTAssertEqual(drag.destination, 1)
    XCTAssertFalse(drag.track(half - 1))
    XCTAssertEqual(drag.destination, 1)
    XCTAssertTrue(drag.track(half - 8))
    XCTAssertEqual(drag.destination, 0)
    XCTAssertTrue(drag.track(1000))
    XCTAssertEqual(drag.destination, 2)
    XCTAssertLessThan(drag.offset - layout.landingOffset(from: 0, to: 2), 12)
    XCTAssertTrue(drag.track(-1000))
    XCTAssertGreaterThan(drag.offset, -12)
  }

  func testPullThresholdIsBoundedReversibleAndSymmetric() {
    for width: CGFloat in [480, 676, 1600] {
      for direction: CGFloat in [-1, 1] {
        var pull = CardPull(id: UUID(), source: 0, width: width)
        XCTAssertEqual(pull.threshold, max(132, min(width / 4, 220)))
        let atLimit = direction * pull.threshold
        XCTAssertFalse(pull.track(atLimit * 0.8))
        XCTAssertFalse(pull.shouldArchive(onRelease: atLimit * 1.1))
        XCTAssertTrue(pull.track(atLimit))
        XCTAssertTrue(pull.ready)
        XCTAssertTrue(pull.shouldArchive(onRelease: atLimit))
        XCTAssertEqual(pull.direction, direction)
        XCTAssertFalse(pull.shouldArchive(onRelease: -atLimit))
        XCTAssertFalse(pull.track(atLimit * 1.1))
        XCTAssertFalse(pull.shouldArchive(onRelease: atLimit * 0.8))
        XCTAssertFalse(pull.track(0))
        XCTAssertFalse(pull.ready)
        XCTAssertFalse(pull.shouldArchive(onRelease: 0))
        XCTAssertFalse(pull.track(atLimit))
        XCTAssertTrue(pull.shouldArchive(onRelease: atLimit))
      }
    }
  }

  func testWholeGestureLocksAxisAndEscapeCancelsAnArmedPull() throws {
    XCTAssertNil(CardDragAxis.lock(for: CGSize(width: 4, height: 3)))
    XCTAssertNil(CardDragAxis.lock(for: CGSize(width: 8, height: 8)))
    XCTAssertEqual(CardDragAxis.lock(for: CGSize(width: -22, height: 19)), .vertical)
    XCTAssertEqual(CardDragAxis.lock(for: CGSize(width: 12, height: -5)), .horizontal)
    let handle = CardDragHandle.HandleView()
    var axes: [CardDragAxis] = []
    var releases: [CGFloat] = []
    var cancelled = 0
    handle.onChange = { change in
      switch change {
      case .move(let axis, _): axes.append(axis)
      case .release(_, let offset): releases.append(offset)
      case .cancel: cancelled += 1
      case .click: XCTFail("A drag must not toggle the editor")
      }
    }
    func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
          timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    handle.mouseDown(with: try event(.leftMouseDown, 300, 250))
    handle.mouseDragged(with: try event(.leftMouseDragged, 290, 249))
    handle.mouseDragged(with: try event(.leftMouseDragged, 100, 10))
    handle.mouseUp(with: try event(.leftMouseUp, 100, 10))
    handle.mouseDown(with: try event(.leftMouseDown, 30, 250))
    handle.mouseDragged(with: try event(.leftMouseDragged, 31, 230))
    handle.mouseDragged(with: try event(.leftMouseDragged, 450, 168))
    handle.mouseUp(with: try event(.leftMouseUp, 450, 168))
    handle.mouseDown(with: try event(.leftMouseDown, 40, 140))
    handle.mouseDragged(with: try event(.leftMouseDragged, 370, 120))
    handle.cancelOperation(nil)
    handle.mouseUp(with: try event(.leftMouseUp, 370, 120))
    XCTAssertEqual(axes, [.horizontal, .horizontal, .vertical, .vertical, .horizontal])
    XCTAssertEqual(releases, [-200, 82])
    XCTAssertEqual(cancelled, 1)
  }

  func testRankHandleTracksWindowCoordinatesAndCancelsWithoutMoving() throws {
    let handle = CardDragHandle.HandleView()
    let layout = CardLayout(height: 390, expanded: 1)
    var targets: [Int] = []
    var clicks = 0
    handle.onChange = { event in
      switch event {
      case .release(.vertical, let offset):
        var drag = CardReorder(id: UUID(), source: 1, count: 3, layout: layout)
        drag.track(offset)
        targets.append(drag.destination)
      case .click: clicks += 1
      case .move, .release(.horizontal, _), .cancel: break
      }
    }
    func mouse(_ type: NSEvent.EventType, _ y: CGFloat) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: CGPoint(x: 12, y: y),
          modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 1))
    }
    handle.mouseDown(with: try mouse(.leftMouseDown, 200))
    handle.mouseDragged(with: try mouse(.leftMouseDragged, 202))
    handle.mouseUp(with: try mouse(.leftMouseUp, 202))
    XCTAssertEqual(clicks, 1)
    handle.mouseDown(with: try mouse(.leftMouseDown, 200))
    handle.mouseDragged(with: try mouse(.leftMouseDragged, 275))
    handle.mouseUp(with: try mouse(.leftMouseUp, 275))
    handle.mouseDown(with: try mouse(.leftMouseDown, 200))
    handle.mouseDragged(with: try mouse(.leftMouseDragged, 40))
    handle.cancelOperation(nil)
    handle.mouseUp(with: try mouse(.leftMouseUp, 40))
    XCTAssertEqual(targets, [0])
  }

  func testArtworkFollowsPrioritiesAcrossReorderingArchivingAndUndo() throws {
    let model = AppModel()
    let first = try XCTUnwrap(model.addItem(title: "一"))
    let second = try XCTUnwrap(model.addItem(title: "二"))
    let third = try XCTUnwrap(model.addItem(title: "三"))
    var scenes = CardScenes()
    scenes.update(model.state.items.map(\.id))
    model.moveItem(id: third, to: 0)
    scenes.update(model.state.items.map(\.id))
    XCTAssertEqual(scenes[third], .forest)
    XCTAssertEqual(model.state.currentFocusID, third)
    model.collapseEditor()
    XCTAssertNil(model.selectedItemID)
    XCTAssertEqual(model.state.currentFocusID, third)
    model.selectItem(id: second)
    model.archiveItem(id: second)
    scenes.update(model.state.items.map(\.id))
    XCTAssertEqual(scenes.available, [.summit])
    let operation = try XCTUnwrap(model.pendingArchiveUndo?.operationID)
    model.undoArchive(operationID: operation)
    scenes.update(model.state.items.map(\.id))
    XCTAssertEqual(scenes[second], .summit)
    XCTAssertEqual(scenes[first], .coast)
    XCTAssertEqual(scenes[third], .forest)
    XCTAssertEqual(model.selectedItemID, second)
    XCTAssertEqual(model.state.items.map(\.id), [third, first, second])
  }

  func testEditorWindowProvidesStandardMacWindowBehavior() throws {
    let (preferences, defaults, suiteName) = makePreferences()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let controller = EditorWindowController(
      model: AppModel(),
      preferences: preferences
    )
    let window = try XCTUnwrap(controller.window)
    defer { window.orderOut(nil) }

    XCTAssertEqual(window.title, "Keep3")
    XCTAssertTrue(window.styleMask.contains(.titled))
    XCTAssertTrue(window.styleMask.contains(.closable))
    XCTAssertTrue(window.styleMask.contains(.resizable))
    XCTAssertFalse(window.isReleasedWhenClosed)
  }

  private func makePreferences()
    -> (AppPreferences, UserDefaults, String)
  {
    let suiteName = "Keep3Tests.EditorWindow.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (AppPreferences(defaults: defaults), defaults, suiteName)
  }
}
