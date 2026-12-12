import XCTest

@MainActor
final class Keep3UITests: XCTestCase {
  private var app: XCUIApplication!
  private var testDirectoryURL: URL!
  private var defaultsSuiteName: String!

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
    XCTAssertTrue(app.staticTexts["把重要的事留在视线里"].exists)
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
    app.buttons["editor.toggle.2"].click()
    XCTAssertTrue(app.textFields["editor.title"].waitForNonExistence(timeout: 2))
    app.buttons["editor.toggle.2"].click()
    XCTAssertTrue(app.textFields["editor.title"].waitForExistence(timeout: 2))
    XCTAssertEqual(app.textFields["editor.title"].value as? String, "Beta")
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("当前重点"))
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

    XCTAssertTrue(app.staticTexts["三件事已全部写下"].exists)
    XCTAssertFalse(app.textFields["editor.newItemTitle"].exists)

    app.buttons["editor.item.3"].click()
    let makeCurrent = app.buttons["editor.makeCurrent"]
    XCTAssertTrue(makeCurrent.waitForExistence(timeout: 2))
    makeCurrent.click()
    XCTAssertTrue(
      app.descendants(matching: .any)["editor.currentFocus"]
        .waitForExistence(timeout: 2)
    )

    let moveUp = app.buttons["editor.moveUp"]
    moveUp.click()
    XCTAssertTrue(moveUp.waitForExistence(timeout: 2))
    moveUp.click()

    let firstItem = app.buttons["editor.item.1"]
    XCTAssertTrue(firstItem.waitForExistence(timeout: 2))
    XCTAssertTrue(firstItem.label.contains("Gamma"))
    XCTAssertTrue(firstItem.label.contains("当前重点"))
  }

  func testArchiveUndoAndReadOnlyHistorySurviveRelaunch() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Archive Me")
    let archive = app.buttons["editor.archive"]
    XCTAssertTrue(archive.waitForExistence(timeout: 2))
    archive.click()

    let undo = app.buttons["editor.undoArchive"]
    XCTAssertTrue(undo.waitForExistence(timeout: 2), app.debugDescription)
    undo.click()
    XCTAssertTrue(
      app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Archive Me")
      ).firstMatch.waitForExistence(timeout: 2)
    )

    app.buttons["editor.archive"].click()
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
    app.buttons["editor.archive"].click()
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

  func testArchiveUndoCanBeExplicitlyDismissed() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Dismiss Undo")
    app.buttons["editor.archive"].click()
    let dismiss = app.buttons["editor.dismissArchiveUndo"]
    XCTAssertTrue(dismiss.waitForExistence(timeout: 2))

    dismiss.click()

    XCTAssertFalse(app.buttons["editor.undoArchive"].exists)
    app.buttons["editor.history"].click()
    XCTAssertTrue(app.staticTexts["Dismiss Undo"].waitForExistence(timeout: 2))
  }

  func testPermanentDeletePathsRequireConfirmation() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Delete Active")
    openActivePermanentDeleteConfirmation()
    let cancelActive = app.descendants(matching: .any)["editor.cancelDelete"]
    XCTAssertTrue(cancelActive.waitForExistence(timeout: 2), app.debugDescription)
    cancelActive.click()
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("Delete Active"))

    openActivePermanentDeleteConfirmation()
    let confirmActive = app.descendants(matching: .any)["editor.confirmDelete"]
    XCTAssertTrue(confirmActive.waitForExistence(timeout: 2))
    confirmActive.click()
    XCTAssertTrue(app.staticTexts["还没有重点"].waitForExistence(timeout: 2))

    addItem("Delete History")
    app.buttons["editor.archive"].click()
    app.buttons["editor.history"].click()
    XCTAssertTrue(app.buttons["history.delete"].waitForExistence(timeout: 2))
    app.buttons["history.delete"].click()
    let cancelHistory = app.descendants(matching: .any)["history.cancelDelete"]
    XCTAssertTrue(cancelHistory.waitForExistence(timeout: 2))
    cancelHistory.click()
    XCTAssertTrue(app.staticTexts["Delete History"].exists)

    app.buttons["history.delete"].click()
    let confirmHistory = app.descendants(matching: .any)["history.confirmDelete"]
    XCTAssertTrue(confirmHistory.waitForExistence(timeout: 2))
    confirmHistory.click()
    XCTAssertTrue(
      app.staticTexts["还没有历史记录"].waitForExistence(timeout: 2)
    )
  }

  func testContentAndBehaviorSettingsSurviveRelaunch() throws {
    try launchIsolatedApp()
    defer { cleanUpIsolatedApp() }

    addItem("Persistent Focus")
    openSettings()
    openSettingsCategory("rotation")

    let automaticRotation = automaticRotationCheckbox()
    XCTAssertTrue(automaticRotation.waitForExistence(timeout: 2))
    automaticRotation.click()

    app.terminate()
    app.launch()

    XCTAssertTrue(app.windows["Keep3"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["editor.item.1"].label.contains("Persistent Focus"))

    openSettings()
    openSettingsCategory("rotation")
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
      expandedSurface: true
    )
    defer { cleanUpIsolatedApp() }

    let next =
      app.descendants(matching: .any)["media.action.next"]
    XCTAssertTrue(
      next.waitForExistence(timeout: 4),
      app.debugDescription
    )
    XCTAssertFalse(app.buttons["overlay.keep3"].exists)
    next.click()
    XCTAssertTrue(
      app.staticTexts["Keep3 Fixture 2"].waitForExistence(timeout: 2)
    )

    addItem("Focus Returns")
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

    XCTAssertTrue(
      app.buttons["overlay.openItem"].waitForExistence(timeout: 4)
    )
    XCTAssertTrue(
      app.buttons["overlay.openItem"].label.contains("Calendar Fallback")
    )
  }

  func testRotationResumesAfterPausingMedia() throws {
    try launchIsolatedApp(
      mediaFixture: true,
      surfaceLevel: "compact"
    )
    defer { cleanUpIsolatedApp() }

    addItem("Rotation Current")
    addItem("Rotation Secondary")
    let compactMedia = app.buttons["media.compact"]
    XCTAssertTrue(compactMedia.waitForExistence(timeout: 4))
    compactMedia.click()

    let pause =
      app.descendants(matching: .any)["media.action.playPause"]
    XCTAssertTrue(pause.waitForExistence(timeout: 4))
    pause.click()
    app.windows["Keep3"]
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
      .hover()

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

  private func launchIsolatedApp(
    mediaFixture: Bool = false,
    expandedSurface: Bool = false,
    calendarFixture: Bool = false,
    updateFixture: Bool = false,
    surfaceLevel: String? = nil,
    exportFailureFixture: Bool = false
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

    app = XCUIApplication()
    app.launchEnvironment["KEEP3_UI_TEST_STATE_PATH"] =
      stateFileURL.path
    app.launchEnvironment["KEEP3_UI_TEST_DEFAULTS_SUITE"] = defaultsSuiteName
    app.launchEnvironment["KEEP3_UI_TEST_MEDIA_ENABLED"] =
      mediaFixture.description
    if mediaFixture {
      app.launchEnvironment["KEEP3_UI_TEST_MEDIA_FIXTURE"] = "playing"
    }
    app.launchEnvironment["KEEP3_UI_TEST_CALENDAR_ENABLED"] =
      false.description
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

  private func openActivePermanentDeleteConfirmation() {
    app.popUpButtons["editor.moreActions"].click()
    let delete = app.descendants(matching: .any)["editor.permanentDelete"]
    XCTAssertTrue(delete.waitForExistence(timeout: 2), app.debugDescription)
    delete.click()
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
