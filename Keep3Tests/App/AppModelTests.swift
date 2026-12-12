import XCTest

@testable import Keep3

@MainActor
final class AppModelTests: XCTestCase {
  func testDraftTracksUpdatesAcrossStaleViewSnapshotsWithoutTrimmingWordSeparators() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "A"))
    let initial = try XCTUnwrap(model.state.currentFocus)
    model.updateItem(id: id, title: "A ", details: "", subitems: [])
    XCTAssertEqual(model.draft(for: initial).title, "A ")
    XCTAssertEqual(model.state.currentFocus?.title, "A")
    XCTAssertFalse(model.hasPendingInput)
    model.updateItem(id: id, title: "A B", details: "最新", subitems: ["正文"])
    XCTAssertEqual(model.draft(for: initial).title, "A B")
    XCTAssertEqual(model.draft(for: initial).details, "最新")
    XCTAssertEqual(model.draft(for: initial).subitems, ["正文"])
    model.updateItem(id: id, title: "", details: "草稿", subitems: [])
    XCTAssertEqual(model.draft(for: initial).details, "草稿")
    XCTAssertEqual(model.state.currentFocus?.details, "最新")
  }

  func testTypingInTheLastAvailableSlotCannotOrphanTheDraftOnUndo() throws {
    let model = AppModel()
    model.addItem(title: "A")
    model.addItem(title: "B")
    let third = try XCTUnwrap(model.addItem(title: "C"))
    model.archiveItem(id: third)
    let undo = try XCTUnwrap(model.pendingArchiveUndo)
    model.newItemTitle = "D"
    XCTAssertNil(model.pendingArchiveUndo)
    model.undoArchive(operationID: undo.operationID)
    XCTAssertEqual(model.newItemTitle, "D")
    XCTAssertEqual(model.state.items.count, 2)
    XCTAssertTrue(model.hasPendingInput)
  }

  func testOverLimitDraftSurvivesSelectionAndOnlyCorrectedValuesReachDiskAndSurface() throws {
    let store = RecordingStateStore(stateToLoad: Keep3State())
    let model = AppModel(stateStore: store)
    let first = try XCTUnwrap(model.addItem(title: "一", details: "旧内容"))
    let second = try XCTUnwrap(model.addItem(title: "二"))
    let saved = store.savedStates
    var updates: [Keep3State] = []
    model.onStateChange = { updates.append($0) }
    var draft = CardDraft(
      title: "新标题", details: String(repeating: "新", count: 507), subitems: ["附注"])
    model.selectItem(id: first)
    model.updateDraft(draft, for: first)
    XCTAssertTrue(model.hasPendingInput)
    model.collapseEditor()
    model.selectItem(id: second)
    XCTAssertNil(model.editorMessage)
    model.selectItem(id: first)
    XCTAssertEqual(model.editorMessage, "说明超出 7 字，尚未保存。")
    XCTAssertEqual(model.unsavedCards[first]?.draft, draft)
    XCTAssertEqual(model.state.currentFocus?.title, "一")
    XCTAssertEqual(store.savedStates, saved)
    XCTAssertTrue(updates.isEmpty)
    draft.details = String(draft.details.prefix(FocusItem.maximumDetailsLength))
    model.updateDraft(draft, for: first)
    XCTAssertFalse(model.hasPendingInput)
    XCTAssertNil(model.editorMessage)
    XCTAssertEqual(updates, [model.state])
    XCTAssertEqual(store.savedStates.last?.currentFocus?.details, draft.details)
    XCTAssertEqual(store.savedStates.last?.currentFocus?.title, draft.title)
  }

  func testInvalidTitlesAndSubitemsStayWithTheirCardDuringReorder() throws {
    let model = AppModel()
    let first = try XCTUnwrap(model.addItem(title: "A"))
    let second = try XCTUnwrap(model.addItem(title: "B"))
    model.updateItem(id: first, title: "  ", details: "", subitems: [])
    let emoji = String(repeating: "👨‍👩‍👧‍👦", count: 121)
    model.updateItem(id: second, title: "B", details: "", subitems: ["", emoji])
    model.moveItem(id: second, to: 0)
    XCTAssertEqual(model.state.currentFocusID, first)
    XCTAssertEqual(model.scenes[second], .summit)
    XCTAssertEqual(model.editorMessage, "第 2 条补充说明超出 1 字，尚未保存。")
    model.selectItem(id: first)
    XCTAssertEqual(model.editorMessage, "标题不能为空，尚未保存。")
    model.updateItem(id: first, title: " " + String(emoji.prefix(61)), details: "", subitems: [])
    XCTAssertEqual(model.editorMessage, "标题超出 1 字，尚未保存。")
    model.updateItem(id: second, title: "B", details: "", subitems: ["已修正"])
    XCTAssertNil(model.unsavedCards[second])
    model.updateItem(id: first, title: "A", details: "", subitems: [])
    XCTAssertFalse(model.hasPendingInput)
    model.newItemTitle = "未提交的重点"
    XCTAssertTrue(model.hasPendingInput)
  }

  func testFailedSaveCanBeRetriedWithoutAnotherEdit() {
    let store = RecordingStateStore(stateToLoad: Keep3State())
    let model = AppModel(stateStore: store)
    store.shouldFailSave = true
    model.addItem(title: "重点")
    XCTAssertTrue(model.hasUnsavedState)
    XCTAssertTrue(model.canRetrySave)
    store.shouldFailSave = false
    model.retrySave()
    model.retrySave()
    XCTAssertEqual(store.savedStates, [model.state])
    XCTAssertFalse(model.hasUnsavedState)
    XCTAssertNil(model.persistenceMessage)
  }

  func testArchiveCannotSilentlyReplaceAnOversizedDraftWithAnOlderSnapshot() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "提案", details: "上一版"))
    let next = try XCTUnwrap(model.addItem(title: "样册"))
    let before = model.state
    model.selectItem(id: id)
    model.updateItem(id: id, title: "提案", details: String(repeating: "字", count: 507), subitems: [])
    model.selectItem(id: next)
    model.selectItem(id: id)
    model.archiveItem(id: id)
    XCTAssertEqual(model.state, before)
    XCTAssertNil(model.pendingArchiveUndo)
  }

  func testAddingThreeItemsSelectsNewestForEditingAndKeepsFirstCurrent() throws {
    let model = AppModel()

    let firstID = try XCTUnwrap(model.addItem(title: "一"))
    _ = try XCTUnwrap(model.addItem(title: "二"))
    let thirdID = try XCTUnwrap(model.addItem(title: "三"))

    XCTAssertEqual(model.state.items.map(\.title), ["一", "二", "三"])
    XCTAssertEqual(model.state.currentFocusID, firstID)
    XCTAssertEqual(model.selectedItemID, thirdID)
    XCTAssertNil(model.editorMessage)
  }

  func testFourthItemIsRejectedWithoutChangingState() throws {
    let model = AppModel()
    _ = model.addItem(title: "一")
    _ = model.addItem(title: "二")
    _ = model.addItem(title: "三")
    let originalState = model.state

    let fourthID = model.addItem(title: "四")

    XCTAssertNil(fourthID)
    XCTAssertEqual(model.state, originalState)
    XCTAssertNotNil(model.editorMessage)
  }

  func testEditingItemUpdatesAllPlainTextContentAndPreservesIdentity() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "原来的重点"))

    model.updateItem(
      id: id,
      title: "新的重点",
      details: "为什么重要",
      subitems: ["说明一", "说明二"]
    )

    let item = try XCTUnwrap(model.state.items.first)
    XCTAssertEqual(item.id, id)
    XCTAssertEqual(item.title, "新的重点")
    XCTAssertEqual(item.details, "为什么重要")
    XCTAssertEqual(item.subitems, ["说明一", "说明二"])
    XCTAssertNil(model.editorMessage)
  }

  func testInvalidEditKeepsLastValidState() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "有效重点"))
    let originalState = model.state

    model.updateItem(
      id: id,
      title: String(repeating: "项", count: 61),
      details: "",
      subitems: []
    )

    XCTAssertEqual(model.state, originalState)
    XCTAssertNotNil(model.editorMessage)
  }

  func testDraggingToFirstPublishesTopSurfaceState() throws {
    let model = AppModel()
    _ = model.addItem(title: "一")
    let secondID = try XCTUnwrap(model.addItem(title: "二"))
    var observedTitles: [String?] = []
    model.onStateChange = { observedTitles.append($0.currentFocus?.title) }

    model.moveItem(id: secondID, to: 0)

    XCTAssertEqual(model.state.currentFocusID, secondID)
    XCTAssertEqual(model.state.items.map(\.title), ["二", "一"])
    XCTAssertEqual(observedTitles, ["二"])
  }

  func testMovingFirstDownCannotPromoteAnInvalidDraft() throws {
    let model = AppModel()
    let first = try XCTUnwrap(model.addItem(title: "A"))
    let second = try XCTUnwrap(model.addItem(title: "B"))
    let third = try XCTUnwrap(model.addItem(title: "C"))
    let initial = model.state
    model.updateItem(id: second, title: "", details: "未完成", subitems: [])
    model.selectItem(id: third)
    XCTAssertEqual(model.draftBlockingMove(id: first, to: 2), second)
    XCTAssertEqual(model.draftBlockingMove(id: second, to: 0), second)
    XCTAssertNil(model.draftBlockingMove(id: third, to: 1))
    model.moveItem(id: first, to: 2)
    XCTAssertEqual(model.state, initial)
    XCTAssertEqual(model.selectedItemID, second)
    XCTAssertEqual(model.unsavedCards[second]?.draft.details, "未完成")
    model.updateItem(id: second, title: "B", details: "完成", subitems: [])
    model.moveItem(id: first, to: 2)
    XCTAssertEqual(model.state.currentFocusID, second)
    XCTAssertEqual(model.state.items.map(\.id), [second, third, first])
  }

  func testPullingAFoldedCardPreservesEditingAndUndoRestoresItsPlace() throws {
    let model = AppModel()
    let first = try XCTUnwrap(model.addItem(title: "春"))
    let second = try XCTUnwrap(model.addItem(title: "夏"))
    let third = try XCTUnwrap(model.addItem(title: "秋"))
    model.archiveItem(id: first)
    XCTAssertEqual(model.state.currentFocusID, second)
    XCTAssertEqual(model.selectedItemID, third)
    let undo = try XCTUnwrap(model.pendingArchiveUndo)
    model.undoArchive(operationID: undo.operationID)
    XCTAssertEqual(model.state.items.map(\.id), [first, second, third])
    XCTAssertEqual(model.selectedItemID, third)
    XCTAssertEqual(model.state.currentFocusID, first)
    model.collapseEditor()
    model.archiveItem(id: second)
    XCTAssertNil(model.selectedItemID)
    model.undoArchive(operationID: try XCTUnwrap(model.pendingArchiveUndo?.operationID))
    XCTAssertNil(model.selectedItemID)
  }

  func testDeletingHistoryCannotRemoveAnActiveCardAndInvalidatesMatchingUndo() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "保留"))
    model.removeArchivedItem(id: id)
    XCTAssertEqual(model.state.currentFocusID, id)
    model.archiveItem(id: id)
    let undo = try XCTUnwrap(model.pendingArchiveUndo)
    model.removeArchivedItem(id: id)
    XCTAssertNil(model.pendingArchiveUndo)
    model.undoArchive(operationID: undo.operationID)
    XCTAssertTrue(model.state.items.isEmpty)
    XCTAssertTrue(model.state.archivedItems.isEmpty)
  }

  func testArchivingExpandedFirstCardSelectsFirstRemainingForEditing() throws {
    let model = AppModel()
    let firstID = try XCTUnwrap(model.addItem(title: "一"))
    let secondID = try XCTUnwrap(model.addItem(title: "二"))
    model.moveItem(id: secondID, to: 0)

    model.archiveItem(id: secondID)

    XCTAssertEqual(model.state.items.map(\.id), [firstID])
    XCTAssertEqual(model.state.currentFocusID, firstID)
    XCTAssertEqual(model.selectedItemID, firstID)
  }

  func testArchivingPublishesSnapshotAndOffersOneUndo() throws {
    let archivedAt = Date(timeIntervalSince1970: 1_725_408_000)
    let model = AppModel(now: { archivedAt })
    let firstID = try XCTUnwrap(model.addItem(title: "一"))
    let secondID = try XCTUnwrap(model.addItem(title: "二"))
    model.moveItem(id: secondID, to: 0)

    model.archiveItem(id: secondID)

    XCTAssertEqual(model.state.items.map(\.id), [firstID])
    XCTAssertEqual(model.state.currentFocusID, firstID)
    XCTAssertEqual(model.state.archivedItems.first?.id, secondID)
    XCTAssertEqual(model.state.archivedItems.first?.archivedAt, archivedAt)
    XCTAssertEqual(model.pendingArchiveUndo?.itemTitle, "二")
  }

  func testUndoArchiveRestoresSameItemAtOriginalPositionAndFocusOnce() throws {
    let model = AppModel()
    let firstID = try XCTUnwrap(model.addItem(title: "一"))
    let secondID = try XCTUnwrap(model.addItem(title: "二"))
    _ = try XCTUnwrap(model.addItem(title: "三"))
    model.selectItem(id: secondID)
    model.moveItem(id: secondID, to: 0)
    model.archiveItem(id: secondID)
    let operationID = try XCTUnwrap(model.pendingArchiveUndo?.operationID)

    model.undoArchive(operationID: operationID)

    XCTAssertEqual(model.state.items.map(\.title), ["二", "一", "三"])
    XCTAssertEqual(model.state.items[0].id, secondID)
    XCTAssertEqual(model.state.currentFocusID, secondID)
    XCTAssertEqual(model.selectedItemID, secondID)
    XCTAssertTrue(model.state.archivedItems.isEmpty)
    XCTAssertNil(model.pendingArchiveUndo)

    let restoredState = model.state
    model.undoArchive(operationID: operationID)
    XCTAssertEqual(model.state, restoredState)
    XCTAssertEqual(model.editorMessage, "这次归档已无法撤销。")
    XCTAssertEqual(model.state.items[1].id, firstID)
  }

  func testAnotherContentMutationInvalidatesArchiveUndo() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "一"))
    model.archiveItem(id: id)
    let operationID = try XCTUnwrap(model.pendingArchiveUndo?.operationID)
    XCTAssertNotNil(model.pendingArchiveUndo)

    _ = model.addItem(title: "新的重点")

    XCTAssertNil(model.pendingArchiveUndo)
    let stateAfterMutation = model.state
    model.undoArchive(operationID: operationID)
    XCTAssertEqual(model.state, stateAfterMutation)
  }

  func testDismissingUndoDoesNotMutatePersistedArchive() throws {
    let model = AppModel()
    let id = try XCTUnwrap(model.addItem(title: "历史"))
    model.archiveItem(id: id)
    let archivedState = model.state

    let operationID = try XCTUnwrap(model.pendingArchiveUndo?.operationID)
    model.dismissArchiveUndo(operationID: operationID)

    XCTAssertNil(model.pendingArchiveUndo)
    XCTAssertEqual(model.state, archivedState)
  }

  func testArchiveUndoExpiresFromModelTimerWithoutViewLifetime() throws {
    let scheduler = ManualAppTimerScheduler()
    let model = AppModel(archiveUndoScheduler: scheduler)
    let id = try XCTUnwrap(model.addItem(title: "历史"))

    model.archiveItem(id: id)

    XCTAssertEqual(scheduler.activeDelays, [8])
    XCTAssertNotNil(model.pendingArchiveUndo)
    scheduler.fireNext()
    XCTAssertNil(model.pendingArchiveUndo)
    XCTAssertEqual(model.state.archivedItems.map(\.id), [id])
  }

  func testStaleUndoExpiryCannotDismissANewerArchive() throws {
    let scheduler = ManualAppTimerScheduler()
    let model = AppModel(archiveUndoScheduler: scheduler)
    let firstID = try XCTUnwrap(model.addItem(title: "一"))
    let secondID = try XCTUnwrap(model.addItem(title: "二"))
    model.archiveItem(id: firstID)
    model.archiveItem(id: secondID)

    scheduler.fire(at: 0, includingCancelled: true)
    XCTAssertEqual(model.pendingArchiveUndo?.archiveID, secondID)

    scheduler.fire(at: 1, includingCancelled: true)
    XCTAssertNil(model.pendingArchiveUndo)
  }

  func testStaleExpiryCannotDismissSameItemAfterUndoAndRearchive() throws {
    let scheduler = ManualAppTimerScheduler()
    let model = AppModel(archiveUndoScheduler: scheduler)
    let itemID = try XCTUnwrap(model.addItem(title: "同一件事"))
    model.archiveItem(id: itemID)
    let firstOperationID = try XCTUnwrap(
      model.pendingArchiveUndo?.operationID
    )
    model.undoArchive(operationID: firstOperationID)
    model.archiveItem(id: itemID)
    let secondOperationID = try XCTUnwrap(
      model.pendingArchiveUndo?.operationID
    )
    XCTAssertNotEqual(firstOperationID, secondOperationID)

    let stateBeforeStaleUndo = model.state
    model.undoArchive(operationID: firstOperationID)
    XCTAssertEqual(model.state, stateBeforeStaleUndo)
    XCTAssertEqual(
      model.pendingArchiveUndo?.operationID,
      secondOperationID
    )

    scheduler.fire(at: 0, includingCancelled: true)
    XCTAssertEqual(
      model.pendingArchiveUndo?.operationID,
      secondOperationID
    )

    scheduler.fire(at: 1, includingCancelled: true)
    XCTAssertNil(model.pendingArchiveUndo)
  }

  func testArchiveAndUndoEachAutosaveTheCompleteState() throws {
    let first = try FocusItem(title: "一")
    let second = try FocusItem(title: "二")
    let initial = try Keep3State(
      items: [first, second],
      currentFocusID: second.id
    )
    let store = RecordingStateStore(stateToLoad: initial)
    let model = AppModel(
      stateStore: store,
      now: { Date(timeIntervalSince1970: 1_725_408_000) }
    )

    model.archiveItem(id: second.id)
    let operationID = try XCTUnwrap(model.pendingArchiveUndo?.operationID)
    model.undoArchive(operationID: operationID)

    XCTAssertEqual(store.savedStates.count, 2)
    XCTAssertEqual(store.savedStates[0].archivedItems.map(\.id), [second.id])
    XCTAssertEqual(store.savedStates[1], initial)
  }

  func testDeletingArchivedItemPreservesActiveFocus() throws {
    let active = try FocusItem(title: "当前")
    let archived = ArchivedFocusItem(
      item: try FocusItem(title: "历史"),
      archivedAt: Date()
    )
    let state = try Keep3State(
      items: [active],
      currentFocusID: active.id,
      archivedItems: [archived]
    )
    let model = AppModel(state: state)

    model.removeArchivedItem(id: archived.id)

    XCTAssertTrue(model.state.archivedItems.isEmpty)
    XCTAssertEqual(model.state.currentFocusID, active.id)
  }

  func testReorderCommitsOneSnapshotAndOnlyReturnsToFocusWhenFirstChanges() throws {
    let store = RecordingStateStore(stateToLoad: Keep3State())
    let model = AppModel(stateStore: store)
    let first = try XCTUnwrap(model.addItem(title: "一"))
    let second = try XCTUnwrap(model.addItem(title: "二"))
    let third = try XCTUnwrap(model.addItem(title: "三"))
    model.selectItem(id: second)
    var returns = 0
    var snapshots: [Keep3State] = []
    model.surfaceSelected(.media)
    model.onShowPriorities = { returns += 1 }
    model.onStateChange = { snapshots.append($0) }
    model.moveItem(id: third, to: 1)
    XCTAssertEqual(model.state.currentFocusID, first)
    XCTAssertEqual(returns, 0)
    model.moveItem(id: third, to: 0)
    XCTAssertEqual(model.state.items.map(\.id), [third, first, second])
    XCTAssertEqual(model.state.currentFocusID, third)
    XCTAssertEqual(model.selectedItemID, second)
    XCTAssertEqual(returns, 1)
    XCTAssertEqual(snapshots.count, 2)
    XCTAssertEqual(Array(store.savedStates.suffix(2)), snapshots)
    model.moveItem(id: third, to: 0)
    XCTAssertEqual(returns, 1)
    XCTAssertEqual(snapshots.count, 2)
    XCTAssertEqual(store.savedStates.count, 5)
  }

  func testRejectedAndUnchangedEditsPreserveUndoAndSkipAutosave() throws {
    let store = RecordingStateStore(stateToLoad: Keep3State())
    let model = AppModel(stateStore: store)
    let first = try XCTUnwrap(model.addItem(title: "一"))
    let second = try XCTUnwrap(model.addItem(title: "二"))
    model.archiveItem(id: second)
    let undo = try XCTUnwrap(model.pendingArchiveUndo)
    let saved = store.savedStates
    var changes: [Keep3State] = []
    model.onStateChange = { changes.append($0) }

    model.collapseEditor()
    model.moveItem(id: second, to: 0)
    XCTAssertNil(model.selectedItemID)
    XCTAssertNotNil(model.editorMessage)
    model.selectItem(id: first)
    XCTAssertEqual(model.selectedItemID, first)
    XCTAssertNil(model.editorMessage)
    model.updateItem(id: first, title: " ", details: "", subitems: [])
    XCTAssertNotNil(model.editorMessage)
    model.updateItem(id: first, title: " 一 ", details: "", subitems: [])
    model.moveItem(id: first, to: 0)

    XCTAssertNil(model.editorMessage)
    XCTAssertEqual(model.pendingArchiveUndo, undo)
    XCTAssertTrue(changes.isEmpty)
    XCTAssertEqual(store.savedStates, saved)
  }

  func testFailedSaveRetainsEditsAndNextChangeSavesTheCompleteState() throws {
    let store = RecordingStateStore(stateToLoad: Keep3State())
    store.shouldFailSave = true
    let model = AppModel(stateStore: store)
    var changes: [Keep3State] = []
    model.onStateChange = { changes.append($0) }
    let id = try XCTUnwrap(model.addItem(title: "一"))
    XCTAssertNotNil(model.persistenceMessage)
    XCTAssertEqual(changes, [model.state])
    XCTAssertEqual(model.selectedItemID, id)

    store.shouldFailSave = false
    _ = try XCTUnwrap(model.addItem(title: "二"))
    XCTAssertNil(model.persistenceMessage)
    XCTAssertEqual(changes.count, 2)
    XCTAssertEqual(changes.last, model.state)
    XCTAssertEqual(store.savedStates, [model.state])
    XCTAssertEqual(store.savedStates.first?.items.map(\.title), ["一", "二"])
  }

  func testStoreLoadsAtInitializationAndAutosavesValidChanges() throws {
    let storedItem = try FocusItem(title: "已保存")
    var storedState = Keep3State()
    try storedState.add(storedItem)
    let store = RecordingStateStore(stateToLoad: storedState)

    let model = AppModel(stateStore: store)
    _ = model.addItem(title: "新增")

    XCTAssertEqual(model.state.items.map(\.title), ["已保存", "新增"])
    XCTAssertEqual(store.savedStates, [model.state])
    XCTAssertNil(model.persistenceMessage)
  }
}

private final class RecordingStateStore: StateStore {
  let stateToLoad: Keep3State
  var shouldFailSave = false
  private(set) var savedStates: [Keep3State] = []

  init(stateToLoad: Keep3State) {
    self.stateToLoad = stateToLoad
  }

  func load() throws -> StateLoadResult {
    StateLoadResult(state: stateToLoad)
  }

  func save(_ state: Keep3State) throws {
    if shouldFailSave { throw CocoaError(.fileWriteUnknown) }
    savedStates.append(state)
  }
}

@MainActor
private final class ManualAppTimerScheduler: AppTimerScheduling {
  private final class Timer: AppTimerCancellation {
    let delay: TimeInterval
    let action: @MainActor () -> Void
    var isCancelled = false

    init(delay: TimeInterval, action: @escaping @MainActor () -> Void) {
      self.delay = delay
      self.action = action
    }

    func cancel() {
      isCancelled = true
    }
  }

  private var timers: [Timer] = []

  var activeDelays: [TimeInterval] {
    timers.filter { !$0.isCancelled }.map(\.delay)
  }

  func schedule(
    after delay: TimeInterval,
    action: @escaping @MainActor () -> Void
  ) -> any AppTimerCancellation {
    let timer = Timer(delay: delay, action: action)
    timers.append(timer)
    return timer
  }

  func fireNext() {
    guard let index = timers.firstIndex(where: { !$0.isCancelled }) else {
      return
    }
    fire(at: index, includingCancelled: false)
  }

  func fire(at index: Int, includingCancelled: Bool) {
    let timer = timers[index]
    guard includingCancelled || !timer.isCancelled else {
      return
    }
    timer.isCancelled = true
    timer.action()
  }
}
