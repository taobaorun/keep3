import XCTest

@MainActor
final class Keep3UITests: XCTestCase {
  private var app: XCUIApplication!
  private var testDirectoryURL: URL!
  private var defaultsSuiteName: String!

  func testFirstLaunchAcceptsReturnWithoutAClickAndClosingLeavesTitleVisible() throws {
    try launchIsolatedApp(normalLaunch: true)
    defer { cleanUpIsolatedApp() }
    XCTAssertTrue(app.textFields["editor.newItemTitle"].waitForExistence(timeout: 2))
    app.typeText("First glance")
    app.typeKey(.return, modifierFlags: [])
    let title = app.buttons["overlay.compact"]
    XCTAssertTrue(title.waitForExistence(timeout: 3))
    XCTAssertTrue(title.label.contains("First glance"))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(app.windows["Keep3"].waitForNonExistence(timeout: 2))
    XCTAssertTrue(title.exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(title.waitForExistence(timeout: 3))
    XCTAssertFalse(app.windows["Keep3"].exists)
  }

  func testInvalidDraftSurvivesCardChangesWithoutReplacingTheLastValidSnapshot() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }
    addItem("One")
    addItem("Two")
    let title = app.textFields["editor.title"]
    title.click()
    title.typeKey("a", modifierFlags: .command)
    let oversized = String(repeating: "A", count: 61)
    title.typeText(oversized)
    let error = app.descendants(matching: .any)["editor.draftError"]
    XCTAssertTrue(error.waitForExistence(timeout: 2))
    let lastValid = try Data(contentsOf: stateFileURL())
    app.buttons["editor.item.1"].click()
    XCTAssertTrue(error.waitForNonExistence(timeout: 2))
    app.buttons["editor.item.2"].click()
    XCTAssertTrue(error.waitForExistence(timeout: 2))
    XCTAssertEqual(title.value as? String, oversized)
    XCTAssertEqual(try Data(contentsOf: stateFileURL()), lastValid)
    title.click()
    title.typeKey("a", modifierFlags: .command)
    title.typeText("Corrected")
    XCTAssertTrue(error.waitForNonExistence(timeout: 2))
    XCTAssertNotEqual(try Data(contentsOf: stateFileURL()), lastValid)
  }

  func testEmptyHistoryOffersActiveExportAndOneWayBack() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }
    addItem("Active")
    app.buttons["editor.history"].click()
    let back = app.buttons["history.backToEditor"]
    XCTAssertTrue(back.waitForExistence(timeout: 2))
    XCTAssertFalse(app.staticTexts["选择一条历史记录"].exists)
    XCTAssertTrue(app.buttons["history.exportAll"].isEnabled)
    back.click()
    XCTAssertTrue(app.windows["Keep3"].buttons["editor.history"].isHittable)
  }

  func testCardEditorShowsLogoAndBrandNameAtMinimumWindowSize()
    throws
  {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    let brandLogo = app.images["editor.brandLogo"]
    XCTAssertTrue(
      brandLogo.waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertEqual(
      app.images.matching(identifier: "editor.brandLogo").count,
      1
    )
    XCTAssertEqual(brandLogo.label, "Keep3")
    let brandName = app.staticTexts["editor.brandName"]
    XCTAssertTrue(brandName.exists)
    XCTAssertEqual(valueDescription(of: brandName), "Keep3")
    XCTAssertTrue(app.staticTexts["现在，先做哪件事？"].exists)
    XCTAssertTrue(app.buttons["editor.history"].exists)
    XCTAssertTrue(app.buttons["editor.settings"].exists)
    XCTAssertFalse(app.radioButtons["设置"].exists)
    XCTAssertEqual(brandLogo.frame.width, brandLogo.frame.height, accuracy: 1)
    XCTAssertGreaterThan(brandName.frame.minX, brandLogo.frame.maxX)
    XCTAssertEqual(brandName.frame.midY, brandLogo.frame.midY, accuracy: 1)
    let editorWindow = app.windows["Keep3"]
    XCTAssertEqual(editorWindow.frame.width, 720, accuracy: 1)
    XCTAssertTrue(editorWindow.frame.contains(brandLogo.frame))
  }

  func testSettingsCommandShowsAnIndependentConfigurationWindow() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    app.typeKey(",", modifierFlags: .command)

    XCTAssertTrue(
      app.descendants(matching: .any)["settings.category.general"]
        .waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertEqual(app.windows.matching(identifier: "Keep3").count, 1)
    let settings = app.windows["Keep3 设置"]
    XCTAssertTrue(settings.exists)
    XCTAssertFalse(settings.textFields["editor.newItemTitle"].exists)
    XCTAssertTrue(app.windows["Keep3"].buttons["editor.settings"].exists)
  }

  func testSettingsAndHistoryLeaveTheExpandedCardIntact() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }
    addItem("Alpha")
    addItem("Beta")
    openSettings()
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(app.buttons["editor.history"].waitForExistence(timeout: 2))
    app.buttons["editor.history"].click()
    XCTAssertTrue(app.windows["Keep3 历史记录"].waitForExistence(timeout: 2))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "Beta")
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("当前重点"))
  }

  func testFoldingAndReopeningDoesNotRedesignateFocus() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }
    addItem("Alpha")
    addItem("Beta")
    XCTAssertFalse(app.descendants(matching: .any)["editor.currentFocus"].exists)
    XCTAssertFalse(app.buttons["editor.toggle.2"].exists)
    app.buttons["editor.item.2"].click()
    XCTAssertTrue(app.textFields["editor.title"].waitForNonExistence(timeout: 2))
    app.buttons["editor.item.2"].coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
      .click()
    XCTAssertTrue(app.textFields["editor.title"].waitForExistence(timeout: 2))
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "Beta")
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("当前重点"))
  }

  func testSingleCardCanFoldFromArtworkAndReopenFromTitle() throws {
    try launchIsolatedApp(existingTitles: ["First"])
    defer { cleanUpIsolatedApp() }
    let editor = app.windows["Keep3"]
    let title = editor.textFields["editor.title"]
    XCTAssertTrue(title.waitForExistence(timeout: 2))
    title.click()
    XCTAssertTrue(title.exists)
    editor.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.45)).click()
    XCTAssertTrue(title.waitForNonExistence(timeout: 2))
    editor.buttons["editor.item.1"].click()
    XCTAssertTrue(title.waitForExistence(timeout: 2))
    XCTAssertEqual(title.value as? String, "First")
    XCTAssertTrue(editor.buttons["editor.item.1"].label.contains("当前重点"))
    XCTAssertFalse(editor.staticTexts["当前重点"].exists)
  }

  func testKeyboardNavigationHasNoVisualStatusAndClearsOnEscape() throws {
    try launchIsolatedApp(surfaceLevel: "compact")
    defer { cleanUpIsolatedApp() }

    addItem("Keyboard Guidance")
    let compact = app.buttons["overlay.compact"]
    XCTAssertTrue(compact.waitForExistence(timeout: 3), app.debugDescription)
    compact.click()

    XCTAssertTrue(
      app.buttons["overlay.openItem"].waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertFalse(
      app.descendants(matching: .any)["overlay.keyboardNavigationStatus"]
        .exists
    )

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(
      app.buttons["overlay.compact"].waitForExistence(timeout: 2),
      app.debugDescription
    )
  }

  func testSettingsPreviewsExposeNoInertControls() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    openSettings()
    openSettingsCategory("media")
    let mediaPreview =
      app.descendants(matching: .any)["settings.media.preview.surface"]
    XCTAssertTrue(
      mediaPreview.waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertEqual(mediaPreview.descendants(matching: .button).count, 0)

    openSettingsCategory("calendar")
    let calendarPreview =
      app.descendants(matching: .any)["settings.calendar.preview"]
    XCTAssertTrue(
      calendarPreview.waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertEqual(calendarPreview.descendants(matching: .button).count, 0)
  }

  func testEditorKeepsEditsWhenSwitchingPriorities() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    let newItem = app.textFields["editor.newItemTitle"]
    XCTAssertTrue(newItem.waitForExistence(timeout: 2))
    XCTAssertFalse(app.buttons["editor.addItem"].isEnabled)
    newItem.click()
    newItem.typeText("First")
    newItem.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(app.buttons["editor.item.1"].waitForExistence(timeout: 2))
    addItem("Second")

    let title = app.textFields["editor.title"]
    title.click()
    title.typeKey("a", modifierFlags: .command)
    title.typeText("Edited")
    let details = app.textViews["editor.details"]
    details.click()
    details.typeText("Notes")
    app.buttons["editor.addSubitem"].click()
    let subitem = app.textFields["editor.subitem.1"]
    subitem.click()
    subitem.typeText("Follow up")

    app.buttons["editor.item.1"].click()
    XCTAssertTrue(
      app.textFields.matching(NSPredicate(format: "value == %@", "First"))["editor.title"]
        .waitForExistence(timeout: 2), app.debugDescription
    )
    XCTAssertFalse(subitem.exists)
    app.buttons["editor.item.2"].click()
    XCTAssertTrue(
      app.textFields.matching(NSPredicate(format: "value == %@", "Edited"))["editor.title"]
        .waitForExistence(timeout: 2), app.debugDescription
    )
    XCTAssertEqual(details.value as? String, "Notes")
    XCTAssertEqual(subitem.value as? String, "Follow up")
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("当前重点"))
    app.buttons["editor.removeSubitem.1"].click()
    XCTAssertFalse(subitem.exists)
  }

  func testThreeItemLimitCurrentFocusAndReordering() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Alpha")
    addItem("Beta")
    addItem("Gamma")

    XCTAssertTrue(app.staticTexts["editor.count"].exists)
    XCTAssertFalse(app.textFields["editor.newItemTitle"].exists)

    XCTAssertFalse(app.descendants(matching: .any)["editor.moreActions"].exists)
    let third = app.buttons["editor.item.3"]
    let grip = third.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    grip.click(forDuration: 0.15, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: -180)))

    let firstItem = app.buttons["editor.item.1"]
    XCTAssertTrue(firstItem.waitForExistence(timeout: 2))
    XCTAssertTrue(firstItem.label.contains("Gamma"))
    XCTAssertTrue(firstItem.label.contains("当前重点"))
    XCTAssertTrue(app.buttons["editor.item.2"].label.contains("Alpha"))
    XCTAssertTrue(app.buttons["editor.item.3"].label.contains("Beta"))
    let firstGrip = firstItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    firstGrip.click(forDuration: 0.15, thenDragTo: firstGrip.withOffset(CGVector(dx: 0, dy: 80)))
    XCTAssertTrue(firstItem.label.contains("Alpha"))
    XCTAssertTrue(firstItem.label.contains("当前重点"))
  }

  func testDraggingCollapsedTitleToFirstPromotesItWithoutChangingTheOpenEditor() throws {
    try launchIsolatedApp(existingTitles: ["First", "Second", "Third"])
    defer { cleanUpIsolatedApp() }
    let first = app.buttons["editor.item.1"]
    let third = app.buttons["editor.item.3"]
    XCTAssertTrue(third.waitForExistence(timeout: 3))
    let start = third.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
    let end = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.click(forDuration: 0.18, thenDragTo: end)
    let promoted = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Third", "当前重点")
    )["editor.item.1"]
    XCTAssertTrue(promoted.waitForExistence(timeout: 2), app.debugDescription)
    XCTAssertTrue(app.buttons["overlay.compact"].label.contains("Third"))
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "First")
    app.terminate()
    app.launch()
    XCTAssertTrue(promoted.waitForExistence(timeout: 3))
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "Third")
  }

  func testArchiveUndoAndReadOnlyHistorySurviveRelaunch() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Archive Me")
    pullFirstCard()

    let undo = app.buttons["editor.undoArchive"]
    XCTAssertTrue(undo.waitForExistence(timeout: 2), app.debugDescription)
    undo.click()
    XCTAssertTrue(
      app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Archive Me")
      ).firstMatch.waitForExistence(timeout: 2)
    )

    pullFirstCard()
    XCTAssertTrue(app.buttons["editor.undoArchive"].waitForExistence(timeout: 2))
    app.terminate()
    app.launch()

    let historyButton = app.buttons["editor.history"]
    XCTAssertTrue(historyButton.waitForExistence(timeout: 5))
    historyButton.click()

    XCTAssertTrue(
      app.buttons["history.exportAll"].waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertTrue(app.staticTexts["Archive Me"].exists)
    XCTAssertTrue(app.buttons["history.exportSelected"].exists)
    XCTAssertTrue(app.buttons["history.delete"].exists)
    XCTAssertFalse(app.textFields["editor.title"].exists)
    XCTAssertFalse(app.buttons["editor.undoArchive"].exists)

    let stateBeforeExport = try Data(contentsOf: stateFileURL())
    app.buttons["history.exportAll"].click()
    let savePanel = app.sheets["save-panel"]
    XCTAssertTrue(savePanel.waitForExistence(timeout: 3), app.debugDescription)
    app.typeKey(.escape, modifierFlags: [])
    let dismissed = expectation(
      for: NSPredicate(format: "exists == false"),
      evaluatedWith: savePanel
    )
    wait(for: [dismissed], timeout: 3)
    XCTAssertFalse(app.staticTexts["history.exportError"].exists)
    XCTAssertEqual(try Data(contentsOf: stateFileURL()), stateBeforeExport)
  }

  func testHistoryExportFailureIsVisibleAndNonMutating() throws {
    try launchIsolatedApp(exportFailureFixture: true)
    defer { cleanUpIsolatedApp() }

    addItem("Export Failure")
    pullFirstCard()
    let stateBeforeExport = try Data(contentsOf: stateFileURL())
    app.buttons["editor.history"].click()

    let exportAll = app.buttons["history.exportAll"]
    XCTAssertTrue(exportAll.waitForExistence(timeout: 2))
    exportAll.click()

    let error = app.descendants(matching: .any)["history.exportError"]
    XCTAssertTrue(error.waitForExistence(timeout: 2), app.debugDescription)
    XCTAssertTrue(valueDescription(of: error).contains("Markdown 文件未能保存"))
    XCTAssertEqual(try Data(contentsOf: stateFileURL()), stateBeforeExport)
  }

  func testArchiveUndoReplacesCountWithoutAddingAFooterOrMovingCards() throws {
    try launchIsolatedApp(existingTitles: ["Dismiss Undo", "Remaining"])
    defer { cleanUpIsolatedApp() }

    let editor = app.windows["Keep3"]
    let count = editor.staticTexts["editor.count"]
    XCTAssertTrue(count.waitForExistence(timeout: 2))
    let headerY = count.frame.midY
    editor.buttons["editor.item.2"].hover()
    XCTAssertFalse(editor.buttons["editor.toggleTitle"].exists)
    XCTAssertFalse(editor.buttons["editor.returnToFocus"].exists)
    XCTAssertFalse(editor.staticTexts["左右抽出归档"].exists)
    XCTAssertFalse(editor.staticTexts["关掉窗口，也能在屏幕顶部看到重点。"].exists)

    pullFirstCard()
    let dismiss = editor.buttons["editor.dismissArchiveUndo"]
    XCTAssertTrue(dismiss.waitForExistence(timeout: 2))
    XCTAssertTrue(count.waitForNonExistence(timeout: 2))
    let undo = editor.buttons["editor.undoArchive"]
    XCTAssertEqual(undo.frame.midY, headerY, accuracy: 2)
    let card = editor.buttons["editor.item.1"]
    XCTAssertTrue(card.label.contains("Remaining"))
    let cardY = card.frame.minY

    dismiss.click()

    XCTAssertTrue(count.waitForExistence(timeout: 2))
    XCTAssertTrue(undo.waitForNonExistence(timeout: 2))
    XCTAssertEqual(card.frame.minY, cardY, accuracy: 1)
    app.buttons["editor.history"].click()
    XCTAssertTrue(app.staticTexts["Dismiss Undo"].waitForExistence(timeout: 2))
  }

  func testShortPullSnapsBackAndShortcutArchivesExpandedCard() throws {
    try launchIsolatedApp(existingTitles: ["One", "Two"])
    defer { cleanUpIsolatedApp() }
    let initial = try Data(contentsOf: stateFileURL())
    pullFirstCard(distance: 65)
    XCTAssertFalse(app.buttons["editor.undoArchive"].exists)
    XCTAssertEqual(try Data(contentsOf: stateFileURL()), initial)
    app.typeKey("a", modifierFlags: [.shift, .command])
    XCTAssertTrue(app.buttons["editor.undoArchive"].waitForExistence(timeout: 2))
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("Two"))
    app.buttons["editor.undoArchive"].click()
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("One"))
  }

  func testPullToLeftOnFoldedCardPreservesTheExpandedEditor() throws {
    try launchIsolatedApp(existingTitles: ["One", "Two", "Three"])
    defer { cleanUpIsolatedApp() }
    let third = app.buttons["editor.item.3"]
    let start = third.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5))
    start.click(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: -250, dy: 8)))
    XCTAssertTrue(app.buttons["editor.undoArchive"].waitForExistence(timeout: 2))
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "One")
    XCTAssertFalse(app.buttons["editor.item.3"].exists)
    app.buttons["editor.undoArchive"].click()
    XCTAssertTrue(third.waitForExistence(timeout: 2))
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "One")
  }

  func testPermanentDeleteIsOnlyAvailableInHistoryAndRequiresConfirmation() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }
    addItem("Delete History")
    XCTAssertFalse(app.descendants(matching: .any)["editor.moreActions"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["editor.permanentDelete"].exists)
    pullFirstCard()
    XCTAssertTrue(app.buttons["editor.undoArchive"].waitForExistence(timeout: 2))
    app.buttons["editor.history"].click()
    XCTAssertTrue(app.buttons["history.delete"].waitForExistence(timeout: 2))
    app.buttons["history.delete"].click()
    let cancelHistory = app.descendants(matching: .any)["history.cancelDelete"]
    XCTAssertTrue(cancelHistory.waitForExistence(timeout: 2))
    XCTAssertTrue(app.staticTexts["永久删除“Delete History”？"].exists)
    XCTAssertFalse(app.staticTexts["这条记录会从本机永久删除，无法恢复。"].exists)
    cancelHistory.click()
    XCTAssertTrue(app.staticTexts["Delete History"].exists)

    app.buttons["history.delete"].click()
    let confirmHistory = app.descendants(matching: .any)["history.confirmDelete"]
    XCTAssertTrue(confirmHistory.waitForExistence(timeout: 2))
    confirmHistory.click()
    XCTAssertTrue(
      app.staticTexts["还没有归档的重点"].waitForExistence(timeout: 2)
    )
  }

  func testContentAndBehaviorSettingsSurviveRelaunch() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Persistent Focus")
    openSettings()
    openSettingsCategory("focusSurface")

    let automaticRotation = automaticRotationCheckbox()
    XCTAssertTrue(automaticRotation.waitForExistence(timeout: 2))
    automaticRotation.click()

    app.terminate()
    app.launch()

    XCTAssertTrue(app.windows["Keep3"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("Persistent Focus"))

    openSettings()
    openSettingsCategory("focusSurface")
    XCTAssertEqual(valueDescription(of: automaticRotationCheckbox()), "0")
  }

  func testUpdateSettingsAndApplicationCommandUseOfflineFixture() throws {
    try launchIsolatedApp(updateFixture: true)
    defer { cleanUpIsolatedApp() }

    openSettings()

    let manualCheck = app.buttons["settings.updates.checkNow"]
    let automaticChecks =
      app.checkBoxes["settings.updates.automaticChecks"]
    let automaticDownloads =
      app.checkBoxes["settings.updates.automaticDownloads"]
    XCTAssertTrue(manualCheck.waitForExistence(timeout: 2))
    XCTAssertEqual(valueDescription(of: automaticChecks), "0")
    XCTAssertEqual(valueDescription(of: automaticDownloads), "0")
    XCTAssertFalse(automaticDownloads.isEnabled)

    automaticChecks.click()
    XCTAssertTrue(automaticDownloads.isEnabled)
    automaticDownloads.click()
    XCTAssertEqual(valueDescription(of: automaticChecks), "1")
    XCTAssertEqual(valueDescription(of: automaticDownloads), "1")

    automaticChecks.click()
    XCTAssertEqual(valueDescription(of: automaticChecks), "0")
    XCTAssertEqual(valueDescription(of: automaticDownloads), "0")
    XCTAssertFalse(automaticDownloads.isEnabled)

    app.menuBars.menuBarItems["Keep3"].click()
    let updateCommand = app.menuItems["检查更新…"]
    XCTAssertTrue(updateCommand.waitForExistence(timeout: 2))
    XCTAssertTrue(updateCommand.isEnabled)
    app.typeKey(.escape, modifierFlags: [])

    automaticChecks.click()
    automaticDownloads.click()
    app.terminate()
    app.launch()

    XCTAssertTrue(app.windows["Keep3"].waitForExistence(timeout: 5))
    openSettings()
    XCTAssertEqual(
      valueDescription(
        of: app.checkBoxes["settings.updates.automaticChecks"]
      ),
      "1"
    )
    XCTAssertEqual(
      valueDescription(
        of: app.checkBoxes["settings.updates.automaticDownloads"]
      ),
      "1"
    )
  }

  func testOverlayBrowsingOpensTheMatchingEditorItem() throws {
    try launchIsolatedApp(expandedSurface: true)
    defer { cleanUpIsolatedApp() }

    addItem("Alpha")
    addItem("Beta")
    addItem("Gamma")
    let nextButton = app.buttons["overlay.next"]
    XCTAssertTrue(
      nextButton.waitForExistence(timeout: 3),
      app.debugDescription
    )
    nextButton.click()

    let openItem = app.buttons["overlay.openItem"]
    XCTAssertTrue(openItem.waitForExistence(timeout: 2))
    XCTAssertTrue(openItem.label.contains("Beta"))
    openItem.click()

    let titleField = app.textFields["editor.title"]
    XCTAssertTrue(titleField.waitForExistence(timeout: 3))
    XCTAssertEqual(titleField.value as? String, "Beta")
  }

  func testExpandedPrioritiesKeep3ActionReturnsToEditor() throws {
    try launchIsolatedApp(expandedSurface: true)
    defer { cleanUpIsolatedApp() }

    addItem("Alpha")
    addItem("Beta")

    let nextButton = app.buttons["overlay.next"]
    XCTAssertTrue(nextButton.waitForExistence(timeout: 3))
    nextButton.click()

    openSettings()

    let keep3Button = app.buttons["overlay.keep3"]
    XCTAssertTrue(
      keep3Button.waitForExistence(timeout: 2),
      app.debugDescription
    )
    XCTAssertEqual(keep3Button.label, "Keep3")
    XCTAssertGreaterThan(keep3Button.frame.width, keep3Button.frame.height)
    keep3Button.click()

    XCTAssertTrue(app.windows["Keep3"].buttons["editor.history"].isHittable)
    let titleField = app.textFields["editor.title"]
    XCTAssertTrue(titleField.waitForExistence(timeout: 3))
    XCTAssertEqual(titleField.value as? String, "Beta")
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("当前重点"))
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("Alpha"))
  }

  func testExpandedPrioritiesKeep3ActionRemainsCenteredForItemCounts()
    throws
  {
    try launchIsolatedApp(expandedSurface: true)
    defer { cleanUpIsolatedApp() }

    addItem("Alpha")

    let keep3Button = app.buttons["overlay.keep3"]
    XCTAssertTrue(keep3Button.waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["overlay.previous"].exists)
    XCTAssertFalse(app.buttons["overlay.next"].exists)
    let oneItemKeep3MidX = keep3Button.frame.midX

    addItem("Beta")

    let previousButton = app.buttons["overlay.previous"]
    let nextButton = app.buttons["overlay.next"]
    XCTAssertTrue(previousButton.waitForExistence(timeout: 3))
    XCTAssertTrue(nextButton.waitForExistence(timeout: 3))
    XCTAssertEqual(keep3Button.frame.midX, oneItemKeep3MidX, accuracy: 1)
    XCTAssertEqual(
      keep3Button.frame.midX - previousButton.frame.midX,
      nextButton.frame.midX - keep3Button.frame.midX,
      accuracy: 1
    )
  }

  func testCompactPrioritiesDoesNotExposeKeep3Action() throws {
    try launchIsolatedApp(surfaceLevel: "compact")
    defer { cleanUpIsolatedApp() }

    addItem("Compact Focus")

    XCTAssertTrue(
      app.buttons["overlay.compact"].waitForExistence(timeout: 3)
    )
    XCTAssertFalse(app.buttons["overlay.keep3"].exists)
  }

  func testPlayingMediaOwnsSurfaceAndDisablingMediaRestoresFocus()
    throws
  {
    try launchIsolatedApp(
      mediaFixture: true,
      expandedSurface: true,
      existingTitles: ["Focus Returns"]
    )
    defer { cleanUpIsolatedApp() }

    let next =
      app.descendants(matching: .any)["media.action.next"]
    XCTAssertTrue(
      next.waitForExistence(timeout: 4),
      app.debugDescription
    )
    XCTAssertFalse(app.descendants(matching: .any)["media.returnToFocus"].exists)
    XCTAssertFalse(app.buttons["回到重点"].exists)
    let previous = app.descendants(matching: .any)["media.action.previous"]
    let play = app.descendants(matching: .any)["media.action.playPause"]
    XCTAssertTrue(previous.exists && play.exists)
    XCTAssertEqual(
      play.frame.midX - previous.frame.midX, next.frame.midX - play.frame.midX, accuracy: 1)
    XCTAssertFalse(app.buttons["overlay.keep3"].exists)
    next.click()
    XCTAssertTrue(
      app.staticTexts["Keep3 Fixture 2"].waitForExistence(timeout: 2)
    )

    openSettings()
    let mediaCategory =
      app.descendants(matching: .any)["settings.category.media"]
    XCTAssertTrue(mediaCategory.waitForExistence(timeout: 2))
    mediaCategory.click()

    let mediaEnabled = app.checkBoxes["settings.media.enabled"]
    XCTAssertTrue(mediaEnabled.waitForExistence(timeout: 2))
    mediaEnabled.click()

    let compactFocus = app.buttons["overlay.compact"]
    XCTAssertTrue(compactFocus.waitForExistence(timeout: 4))
    XCTAssertTrue(compactFocus.label.contains("Focus Returns"))
  }

  func testCalendarFixtureOwnsSurfaceAndDisablingRestoresFocus() throws {
    try launchIsolatedApp(
      expandedSurface: true,
      calendarFixture: true
    )
    defer { cleanUpIsolatedApp() }

    openSettings()
    openSettingsCategory("calendar")
    var calendarEnabled =
      app.checkBoxes["settings.calendar.enabled"]
    XCTAssertTrue(calendarEnabled.waitForExistence(timeout: 2))
    calendarEnabled.click()

    let expandedCalendarEvent =
      app.descendants(matching: .any)
      .matching(
        NSPredicate(
          format: "identifier == %@ AND label CONTAINS %@",
          "calendar.expanded",
          "UI Fixture Event"
        )
      )
      .firstMatch
    XCTAssertTrue(
      expandedCalendarEvent.waitForExistence(timeout: 4),
      app.debugDescription
    )
    XCTAssertFalse(app.buttons["overlay.keep3"].exists)

    app.typeKey("w", modifierFlags: .command)
    addItem("Calendar Fallback")
    openSettings()
    openSettingsCategory("calendar")
    calendarEnabled = app.checkBoxes["settings.calendar.enabled"]
    XCTAssertTrue(calendarEnabled.waitForExistence(timeout: 2))
    calendarEnabled.click()

    XCTAssertTrue(app.buttons["overlay.compact"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["overlay.compact"].label.contains("Calendar Fallback"))
  }

  func testPausedPlayerCanCycleBackToPrioritiesAndResumeRotation() throws {
    try launchIsolatedApp(
      mediaFixture: true,
      surfaceLevel: "compact",
      existingTitles: ["Rotation Current", "Rotation Secondary"]
    )
    defer { cleanUpIsolatedApp() }

    let compactMedia = app.buttons["media.compact"]
    XCTAssertTrue(compactMedia.waitForExistence(timeout: 4))
    compactMedia.click()

    let pause =
      app.descendants(matching: .any)["media.action.playPause"]
    XCTAssertTrue(pause.waitForExistence(timeout: 4))
    pause.click()
    let paused = expectation(for: NSPredicate(format: "label == %@", "播放"), evaluatedWith: pause)
    wait(for: [paused], timeout: 4)
    XCTAssertFalse(app.descendants(matching: .any)["media.returnToFocus"].exists)
    pause.rightClick()
    let cycle = app.menuItems["切换内容"]
    XCTAssertTrue(cycle.waitForExistence(timeout: 3))
    cycle.click()
    XCTAssertTrue(app.buttons["overlay.openItem"].waitForExistence(timeout: 3))
    app.textFields["editor.title"].hover()

    let compactFocus = app.buttons["overlay.compact"]
    XCTAssertTrue(compactFocus.waitForExistence(timeout: 4))
    XCTAssertTrue(compactFocus.label.contains("Rotation Current"))

    let rotated = expectation(
      for: NSPredicate(
        format: "label CONTAINS %@",
        "Rotation Secondary"
      ),
      evaluatedWith: compactFocus
    )
    wait(for: [rotated], timeout: 32)
  }

  func testMouseExitClosesPointerExpansionWhileKeep3IsActive() throws {
    try launchIsolatedApp(
      surfaceLevel: "compact", existingTitles: ["Hover and click"])
    defer { cleanUpIsolatedApp() }
    let compact = app.buttons["overlay.compact"]
    let title = app.textFields["editor.title"]
    XCTAssertTrue(title.waitForExistence(timeout: 4))
    XCTAssertTrue(compact.waitForExistence(timeout: 4))
    compact.hover()
    compact.click()
    XCTAssertTrue(app.buttons["overlay.openItem"].waitForExistence(timeout: 3))
    title.hover()
    XCTAssertTrue(compact.waitForExistence(timeout: 3))
  }

  func testSlowPlayerSeekStaysOnTargetInSingleAndDualPanels() throws {
    for duo in [false, true] {
      try launchIsolatedApp(
        mediaFixture: true, expandedSurface: true, calendarFixture: duo,
        calendarEnabled: duo, existingTitles: ["Synthetic seek"])
      defer { cleanUpIsolatedApp() }
      let slider = app.sliders["media.progress"]
      XCTAssertTrue(slider.waitForExistence(timeout: 5), app.debugDescription)
      let toggle = app.descendants(matching: .any)["media.action.playPause"]
      toggle.click()
      let paused = expectation(for: NSPredicate(format: "label == %@", "播放"), evaluatedWith: toggle)
      wait(for: [paused], timeout: 4)
      XCTAssertGreaterThanOrEqual(slider.frame.height, 20)
      let before = valueDescription(of: slider)
      let start = slider.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.5))
      let end = slider.coordinate(withNormalizedOffset: .init(dx: 0.72, dy: 0.55))
      start.click(forDuration: 0.14, thenDragTo: end)
      let released = valueDescription(of: slider)
      XCTAssertNotEqual(before, released)
      // The synthetic player delays its acknowledgement and emits a stale sample.
      // A prediction without a real command would also fail after its deadline.
      let invalid = expectation(
        for: NSPredicate(format: "value == %@", before), evaluatedWith: slider)
      invalid.isInverted = true
      wait(for: [invalid], timeout: 3)
      XCTAssertNotEqual(valueDescription(of: slider), before)
      slider.coordinate(withNormalizedOffset: .init(dx: 0.27, dy: 0.44)).click()
      XCTAssertNotEqual(valueDescription(of: slider), released)
    }
  }

  func testIslandDuoMaintainsTransportAndSwitchesToCalendar() throws {
    try launchIsolatedApp(
      mediaFixture: true, expandedSurface: true, calendarFixture: true,
      calendarEnabled: true, existingTitles: ["Focus remains available"])
    defer { cleanUpIsolatedApp() }
    let both = app.descendants(matching: .any)["island.pair"]
    XCTAssertTrue(both.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.buttons["island.pair.event"].label.contains("UI Fixture Event"))
    let toggle = app.descendants(matching: .any)["media.action.playPause"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 3))
    toggle.click()
    let paused = expectation(for: NSPredicate(format: "label == %@", "播放"), evaluatedWith: toggle)
    wait(for: [paused], timeout: 4)
    XCTAssertTrue(both.exists)
    XCTAssertTrue(app.buttons["island.pair.event"].label.contains("UI Fixture Event"))
    toggle.click()
    let playing = expectation(for: NSPredicate(format: "label == %@", "暂停"), evaluatedWith: toggle)
    wait(for: [playing], timeout: 4)
    XCTAssertTrue(both.exists)
    let next = app.descendants(matching: .any)["media.action.next"]
    XCTAssertTrue(next.waitForExistence(timeout: 2), app.debugDescription)
    next.click()
    XCTAssertTrue(app.staticTexts["Keep3 Fixture 2"].waitForExistence(timeout: 3))
    app.buttons["单独查看日历"].click()
    XCTAssertTrue(app.descendants(matching: .any)["calendar.expanded"].waitForExistence(timeout: 2))
    XCTAssertFalse(both.exists)
    XCTAssertTrue(app.buttons["calendar.join"].waitForExistence(timeout: 2), app.debugDescription)
  }

  func testIslandNoticePreviewExpiresWithoutLosingPriority() throws {
    try launchIsolatedApp(surfaceLevel: "compact", existingTitles: ["Keep this priority"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    openSettingsCategory("systemAlerts")
    let preview = app.buttons["island.preview.battery.100percent.bolt"]
    XCTAssertTrue(preview.waitForExistence(timeout: 3), app.debugDescription)
    preview.click()
    let notice = app.descendants(matching: .any)["island.notice"]
    XCTAssertTrue(notice.waitForExistence(timeout: 2), app.debugDescription)
    XCTAssertTrue(notice.waitForNonExistence(timeout: 7))
    let priority = app.buttons["overlay.compact"]
    XCTAssertTrue(priority.waitForExistence(timeout: 2))
    XCTAssertTrue(priority.label.contains("Keep this priority"))
  }

  func testIslandSettingsAndPrivacyStartOptInAndRememberHover() throws {
    try launchIsolatedApp(existingTitles: ["Offline"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    openSettingsCategory("interaction")
    let hover = app.checkBoxes["island.hover"]
    XCTAssertTrue(hover.waitForExistence(timeout: 2))
    XCTAssertEqual(valueDescription(of: hover), "0")
    hover.click()
    openSettingsCategory("systemAlerts")
    XCTAssertEqual(valueDescription(of: app.checkBoxes["island.volume"]), "0")
    openSettingsCategory("lockScreen")
    XCTAssertEqual(valueDescription(of: app.checkBoxes["island.lock"]), "0")
    XCTAssertEqual(valueDescription(of: app.checkBoxes["island.weather"]), "0")
    app.buttons["island.previewLock"].click()
    let sample = app.descendants(matching: .any)["island.lockSummary"]
    XCTAssertTrue(sample.waitForExistence(timeout: 2))
    XCTAssertTrue(sample.waitForNonExistence(timeout: 6))
    XCTAssertEqual(valueDescription(of: app.checkBoxes["island.lock"]), "0")
    XCTAssertFalse(app.staticTexts["island.lockStatus"].exists)
    app.terminate()
    app.launch()
    openSettings()
    openSettingsCategory("interaction")
    XCTAssertTrue(hover.waitForExistence(timeout: 2))
    XCTAssertEqual(valueDescription(of: hover), "1")
  }

  func testLockStylePlayerAndIndependentCuesCanBeConfigured() throws {
    try launchIsolatedApp(existingTitles: ["Private card stays on the desktop"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    openSettingsCategory("lockScreen")
    let enabled = app.checkBoxes["island.lock"]
    XCTAssertTrue(enabled.waitForExistence(timeout: 3))
    XCTAssertEqual(valueDescription(of: enabled), "0")
    enabled.click()
    let details = app.checkBoxes["island.lock.artwork"]
    let lock = app.checkBoxes["island.lock.sound.lock"]
    let unlock = app.checkBoxes["island.lock.sound.unlock"]
    XCTAssertTrue(details.waitForExistence(timeout: 2))
    XCTAssertFalse(details.isEnabled)
    let frost = app.radioButtons["磨砂"]
    XCTAssertTrue(frost.waitForExistence(timeout: 3))
    frost.click()
    app.checkBoxes["island.lock.player"].click()
    XCTAssertTrue(details.isEnabled)
    details.click()
    XCTAssertEqual(valueDescription(of: lock), "0")
    XCTAssertEqual(valueDescription(of: unlock), "0")
    lock.click()
    XCTAssertEqual(valueDescription(of: lock), "1")
    XCTAssertEqual(valueDescription(of: unlock), "0")
    XCTAssertTrue(app.buttons["island.lock.listen.lock"].exists)
    XCTAssertTrue(app.buttons["island.lock.listen.unlock"].exists)
    app.terminate()
    app.launch()
    openSettings()
    openSettingsCategory("lockScreen")
    XCTAssertTrue(enabled.waitForExistence(timeout: 3))
    XCTAssertEqual(valueDescription(of: lock), "1")
    XCTAssertEqual(valueDescription(of: unlock), "0")
    XCTAssertEqual(valueDescription(of: details), "1")
    XCTAssertEqual(valueDescription(of: frost), "1")
    app.buttons["island.previewLock"].click()
    let status = app.descendants(matching: .any)["island.lockSummary"]
    let music = app.descendants(matching: .any)["island.lock.music"]
    XCTAssertTrue(status.waitForExistence(timeout: 2))
    XCTAssertTrue(music.waitForExistence(timeout: 1))
    XCTAssertLessThan(status.frame.maxY, music.frame.minY)
    XCTAssertTrue(music.waitForNonExistence(timeout: 6))
    XCTAssertTrue(app.buttons["overlay.compact"].waitForExistence(timeout: 3))
  }

  func testHandsOnGuideAndPermissionPageDoNotEnableFeatures() throws {
    try launchIsolatedApp(existingTitles: ["One priority"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    app.buttons["settings.practice"].click()
    for index in [0, 1, 2, 3, 3] {
      let button = app.buttons["guide.step.\(index)"]
      XCTAssertTrue(button.waitForExistence(timeout: 3))
      button.click()
    }
    XCTAssertTrue(app.staticTexts["练习完成"].waitForExistence(timeout: 2))
    app.buttons["guide.permissions"].click()
    XCTAssertTrue(app.buttons["permissions.refresh"].waitForExistence(timeout: 3))
    openSettingsCategory("devices")
    XCTAssertEqual(valueDescription(of: app.checkBoxes["devices.routes"]), "0")
    XCTAssertEqual(valueDescription(of: app.checkBoxes["devices.alerts"]), "0")
    app.buttons["devices.preview"].click()
    let sample = app.descendants(matching: .any)["island.notice"]
    XCTAssertTrue(sample.waitForExistence(timeout: 3))
    XCTAssertEqual(valueDescription(of: app.checkBoxes["devices.alerts"]), "0")
  }

  func testSoundSelectionAndBrightnessSettingsSurviveRelaunch() throws {
    try launchIsolatedApp(existingTitles: ["One priority"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    openSettingsCategory("sound")
    let enabled = app.checkBoxes["sound.enabled"]
    let battery = app.checkBoxes["sound.battery"]
    let calendar = app.checkBoxes["sound.calendar"]
    XCTAssertTrue(enabled.waitForExistence(timeout: 3))
    XCTAssertFalse(battery.isEnabled)
    enabled.click()
    battery.click()
    XCTAssertEqual(valueDescription(of: battery), "0")
    XCTAssertEqual(valueDescription(of: calendar), "1")
    openSettingsCategory("systemAlerts")
    let link = app.checkBoxes["island.linkAdjustments"]
    XCTAssertEqual(valueDescription(of: link), "1")
    link.click()
    XCTAssertTrue(
      app.descendants(matching: .any)["island.gaugeSelection"].waitForExistence(timeout: 2))
    app.terminate()
    app.launch()
    openSettings()
    openSettingsCategory("sound")
    XCTAssertEqual(valueDescription(of: enabled), "1")
    XCTAssertEqual(valueDescription(of: battery), "0")
    openSettingsCategory("systemAlerts")
    XCTAssertEqual(valueDescription(of: link), "0")
  }

  func testLockControlsRequireConsentAndRemainIndependentOfVolume() throws {
    try launchIsolatedApp(existingTitles: ["One priority"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    openSettingsCategory("lockScreen")
    app.checkBoxes["island.lock"].click()
    app.checkBoxes["island.lock.player"].click()
    let playback = app.checkBoxes["island.lock.controls"]
    let output = app.checkBoxes["island.lock.volume"]
    XCTAssertTrue(playback.waitForExistence(timeout: 3))
    XCTAssertEqual(valueDescription(of: playback), "0")
    playback.click()
    let cancel = app.windows["Keep3 设置"].sheets.firstMatch.buttons["取消"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 3))
    cancel.click()
    XCTAssertEqual(valueDescription(of: playback), "0")
    playback.click()
    let allow = app.windows["Keep3 设置"].sheets.firstMatch.buttons["允许"]
    XCTAssertTrue(allow.waitForExistence(timeout: 3))
    allow.click()
    XCTAssertTrue(output.waitForExistence(timeout: 3))
    XCTAssertEqual(valueDescription(of: playback), "1")
    XCTAssertEqual(valueDescription(of: output), "0")
    playback.click()
    XCTAssertFalse(output.exists)
  }

  func testCalendarMonthNavigationAndMeetingLinkAreInteractive() throws {
    try launchIsolatedApp(
      mediaFixture: true, expandedSurface: true, calendarFixture: true,
      calendarEnabled: true, existingTitles: ["Prepare the launch"])
    defer { cleanUpIsolatedApp() }
    let calendar = app.buttons["单独查看日历"]
    XCTAssertTrue(calendar.waitForExistence(timeout: 6))
    calendar.click()
    let more = app.buttons["calendar.more"]
    XCTAssertTrue(more.waitForExistence(timeout: 3))
    more.click()
    let link = app.buttons["calendar.link"]
    XCTAssertTrue(link.waitForExistence(timeout: 3), app.debugDescription)
    link.click()
    let priority = app.buttons["calendar.priority"]
    XCTAssertTrue(priority.waitForExistence(timeout: 3))
    XCTAssertTrue(priority.label.contains("Prepare the launch"))
    priority.click()
    XCTAssertTrue(
      app.buttons["calendar.openEvent"].label.contains("Prepare the launch"), app.debugDescription)
    let toggle = app.buttons["calendar.toggleMonth"]
    toggle.click()
    let month = app.descendants(matching: .any)["calendar.month"]
    XCTAssertTrue(month.waitForExistence(timeout: 3))
    app.buttons["calendar.nextMonth"].click()
    let day = app.buttons["calendar.day.8"]
    XCTAssertTrue(day.waitForExistence(timeout: 3))
    day.click()
    XCTAssertTrue(day.isSelected || day.value as? String == "1", app.debugDescription)
    app.buttons["calendar.today"].click()
    toggle.click()
    XCTAssertTrue(more.waitForExistence(timeout: 3))
    more.click()
    app.buttons["calendar.hide"].click()
    XCTAssertTrue(app.buttons["calendar.undoHide"].waitForExistence(timeout: 3))
    app.buttons["calendar.undoHide"].click()
    XCTAssertTrue(more.waitForExistence(timeout: 3))
  }

  func testRestoringArchivedPriorityRestoresItsLinkedMeeting() throws {
    try launchIsolatedApp(
      mediaFixture: true, expandedSurface: true, calendarFixture: true,
      calendarEnabled: true, existingTitles: ["Review launch"])
    defer { cleanUpIsolatedApp() }
    let calendar = app.buttons["单独查看日历"]
    XCTAssertTrue(calendar.waitForExistence(timeout: 6))
    calendar.click()
    let more = app.buttons["calendar.more"]
    XCTAssertTrue(more.waitForExistence(timeout: 3))
    more.click()
    app.buttons["calendar.link"].click()
    app.buttons["calendar.priority"].click()
    let card = app.buttons["editor.item.1"]
    let linked = app.buttons["editor.unlinkMeeting"]
    let title = app.textFields["editor.title"]
    if !title.exists { card.click() }
    XCTAssertTrue(linked.waitForExistence(timeout: 3), app.debugDescription)
    XCTAssertTrue(linked.label.contains("UI Fixture Event"))
    XCTAssertFalse(
      String(decoding: try Data(contentsOf: stateFileURL()), as: UTF8.self).contains(
        "UI Fixture Event"))
    pullFirstCard()
    let undo = app.buttons["editor.undoArchive"]
    XCTAssertTrue(undo.waitForExistence(timeout: 3))
    XCTAssertFalse(linked.exists)
    undo.click()
    if !title.waitForExistence(timeout: 1) { card.click() }
    XCTAssertTrue(linked.waitForExistence(timeout: 3), app.debugDescription)
    XCTAssertTrue(linked.label.contains("UI Fixture Event"))
    linked.click()
    XCTAssertTrue(linked.waitForNonExistence(timeout: 3))
  }

  func testWelcomeTourCanBeOpenedAndDismissedWithoutStartingMedia() throws {
    try launchIsolatedApp(normalLaunch: true)
    defer { cleanUpIsolatedApp() }
    let entry = app.buttons["editor.tryGestures"]
    XCTAssertTrue(entry.waitForExistence(timeout: 3))
    entry.click()
    let sheet = app.windows["Keep3"].sheets.firstMatch
    let start = sheet.buttons["开始写重点"]
    XCTAssertTrue(start.waitForExistence(timeout: 3))
    let first = sheet.buttons["guide.step.0"]
    XCTAssertTrue(first.waitForExistence(timeout: 3), app.debugDescription)
    first.click()
    start.click()
    XCTAssertTrue(start.waitForNonExistence(timeout: 3))
    XCTAssertTrue(app.textFields["editor.newItemTitle"].exists)
    XCTAssertFalse(app.buttons["media.compact"].exists)
    XCTAssertFalse(entry.exists)
  }

  func testLockPlayerSamplerWorksWhileRealControlsStayOff() throws {
    try launchIsolatedApp(existingTitles: ["Local only"])
    defer { cleanUpIsolatedApp() }
    openSettings()
    openSettingsCategory("lockScreen")
    let sample = app.buttons["island.lock.sample"]
    XCTAssertTrue(sample.waitForExistence(timeout: 2))
    sample.click()
    let play = app.descendants(matching: .any)["island.lock.control.toggle"]
    XCTAssertTrue(play.waitForExistence(timeout: 3), app.debugDescription)
    let original = play.label
    play.click()
    XCTAssertNotEqual(play.label, original)
    app.descendants(matching: .any)["island.lock.control.next"].click()
    XCTAssertTrue(app.staticTexts["来信"].waitForExistence(timeout: 2))
    let volume = app.descendants(matching: .any)["island.lock.control.volume"]
    let seek = app.descendants(matching: .any)["island.lock.control.seek"]
    for slider in [volume, seek] {
      XCTAssertTrue(slider.waitForExistence(timeout: 3))
      let before = valueDescription(of: slider)
      slider.coordinate(withNormalizedOffset: .init(dx: 0.84, dy: 0.5)).click()
      XCTAssertNotEqual(
        valueDescription(of: slider), before,
        "Expected a changed slider value for \(slider.debugDescription)")
    }
    sample.click()
    XCTAssertEqual(valueDescription(of: app.checkBoxes["island.lock"]), "0")
    XCTAssertFalse(app.checkBoxes["island.lock.controls"].exists)
  }

  private func launchIsolatedApp(
    mediaFixture: Bool = false,
    expandedSurface: Bool = false,
    calendarFixture: Bool = false,
    calendarEnabled: Bool = false,
    updateFixture: Bool = false,
    surfaceLevel: String? = nil,
    exportFailureFixture: Bool = false,
    normalLaunch: Bool = false,
    existingTitles: [String] = []
  ) throws {
    continueAfterFailure = false

    let identifier = UUID().uuidString
    testDirectoryURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("Keep3UITests-\(identifier)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: testDirectoryURL,
      withIntermediateDirectories: true
    )
    let stateFileURL =
      testDirectoryURL.appendingPathComponent("state.json")
    defaultsSuiteName = "Keep3UITests.\(identifier)"

    if !existingTitles.isEmpty {
      let items: [[String: Any]] = existingTitles.map {
        ["id": UUID().uuidString, "title": $0, "details": "", "subitems": [String]()]
      }
      let document: [String: Any] = [
        "schemaVersion": 2, "items": items, "currentFocusID": try XCTUnwrap(items[0]["id"]),
        "archivedItems": [Any](),
      ]
      try JSONSerialization.data(withJSONObject: document).write(to: stateFileURL)
    }
    app = XCUIApplication()
    app.launchEnvironment["KEEP3_UI_TEST_NORMAL_LAUNCH"] = normalLaunch.description
    if Bundle.main.bundleIdentifier?.contains("IslandValidation") == true {
      app.launchEnvironment["KEEP3_UI_TEST_SEPARATE_SURFACE"] = "true"
    }
    app.launchEnvironment["KEEP3_UI_TEST_STATE_PATH"] =
      stateFileURL.path
    app.launchEnvironment["KEEP3_UI_TEST_DEFAULTS_SUITE"] = defaultsSuiteName
    app.launchEnvironment["KEEP3_UI_TEST_MEDIA_ENABLED"] =
      mediaFixture.description
    if mediaFixture {
      app.launchEnvironment["KEEP3_UI_TEST_MEDIA_FIXTURE"] = "playing"
    }
    app.launchEnvironment["KEEP3_UI_TEST_CALENDAR_ENABLED"] =
      (calendarEnabled && calendarFixture).description
    app.launchEnvironment["KEEP3_UI_TEST_UPDATE_FIXTURE"] =
      updateFixture.description
    app.launchEnvironment["KEEP3_UI_TEST_EXPORT_FAILURE"] =
      exportFailureFixture.description
    if calendarFixture {
      app.launchEnvironment["KEEP3_UI_TEST_CALENDAR_FIXTURE"] = "authorized"
    }
    if let surfaceLevel {
      app.launchEnvironment["KEEP3_UI_TEST_SURFACE_LEVEL"] = surfaceLevel
    } else if expandedSurface {
      app.launchEnvironment["KEEP3_UI_TEST_SURFACE_LEVEL"] = "expanded"
    }
    app.launch()

    XCTAssertTrue(app.windows["Keep3"].waitForExistence(timeout: 5))
  }

  private func cleanUpIsolatedApp() {
    app?.terminate()
    if let defaultsSuiteName,
      let defaults = UserDefaults(suiteName: defaultsSuiteName)
    {
      defaults.removePersistentDomain(forName: defaultsSuiteName)
    }
    if let testDirectoryURL,
      FileManager.default.fileExists(atPath: testDirectoryURL.path)
    {
      try? FileManager.default.removeItem(at: testDirectoryURL)
    }
    app = nil
    testDirectoryURL = nil
    defaultsSuiteName = nil
  }

  private func addItem(_ title: String) {
    let titleField = app.textFields["editor.newItemTitle"]
    XCTAssertTrue(titleField.waitForExistence(timeout: 2))
    titleField.click()
    titleField.typeText(title)
    app.buttons["editor.addItem"].click()
    XCTAssertTrue(
      app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", title)
      ).firstMatch.waitForExistence(timeout: 2)
    )
  }

  private func stateFileURL() -> URL {
    testDirectoryURL.appendingPathComponent("state.json")
  }

  private func pullFirstCard(distance: CGFloat = 250) {
    let first = app.buttons["editor.item.1"]
    XCTAssertTrue(first.waitForExistence(timeout: 2))
    let grip = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
    grip.click(forDuration: 0.15, thenDragTo: grip.withOffset(CGVector(dx: distance, dy: 0)))
  }

  private func openSettings() {
    let settingsButton = app.buttons["editor.settings"]
    XCTAssertTrue(settingsButton.waitForExistence(timeout: 2))
    settingsButton.click()
    XCTAssertTrue(
      app.descendants(matching: .any)["settings.category.general"]
        .waitForExistence(timeout: 2)
    )
  }

  private func openSettingsCategory(_ identifier: String) {
    let category =
      app.descendants(matching: .any)["settings.category.\(identifier)"]
    XCTAssertTrue(category.waitForExistence(timeout: 2))
    category.click()
  }

  private func automaticRotationCheckbox() -> XCUIElement {
    app.checkBoxes["settings.autoRotation"]
  }

  private func valueDescription(of element: XCUIElement) -> String {
    String(describing: element.value ?? "")
  }
}
