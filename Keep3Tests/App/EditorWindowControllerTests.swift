import AppKit
import SwiftUI
import XCTest

@testable import Keep3

@MainActor
final class EditorWindowControllerTests: XCTestCase {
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

  func testCardLayoutAccountsForExpandedHeightWhenReordering() {
    for expanded in [0, 1, 2, nil] {
      let layout = CardLayout(height: 390, expanded: expanded)
      var top: CGFloat = 0
      for index in 0..<3 {
        let height = layout.height(at: index)
        XCTAssertEqual(layout.destination(y: top + height / 2, count: 3), index)
        XCTAssertEqual(layout.destination(y: layout.handleCenter(at: index), count: 3), index)
        top += height + CardLayout.spacing
      }
      XCTAssertEqual(top - CardLayout.spacing, 390, accuracy: 0.01)
      XCTAssertEqual(layout.destination(y: -40, count: 3), 0)
      XCTAssertEqual(layout.destination(y: 440, count: 2), 1)
    }
  }

  func testRankHandleTracksWindowCoordinatesAndCancelsWithoutMoving() throws {
    let handle = CardDragHandle.HandleView()
    let layout = CardLayout(height: 390, expanded: 1)
    var targets: [Int] = []
    var clicks = 0
    handle.onChange = { event in
      switch event {
      case .release(let offset):
        targets.append(layout.destination(y: layout.handleCenter(at: 1) + offset, count: 3))
      case .click: clicks += 1
      case .move, .cancel: break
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
    XCTAssertEqual(model.state.currentFocusID, first)
    model.collapseEditor()
    XCTAssertNil(model.selectedItemID)
    XCTAssertEqual(model.state.currentFocusID, first)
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
