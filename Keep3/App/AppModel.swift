import Combine
import Foundation

// A draft may contain values that the persisted document must reject.
struct CardDraft: Equatable {
  var title: String
  var details: String
  var subitems: [String]

  func message(for error: FocusItem.ValidationError) -> String {
    switch error {
    case .emptyTitle:
      return "标题不能为空，尚未保存。"
    case .titleTooLong:
      let count = title.trimmingCharacters(in: .whitespacesAndNewlines).count
      return "标题超出 \(count - FocusItem.maximumTitleLength) 字，尚未保存。"
    case .detailsTooLong:
      return "说明超出 \(details.count - FocusItem.maximumDetailsLength) 字，尚未保存。"
    case .tooManySubitems:
      return "补充说明最多 \(FocusItem.maximumSubitemCount) 条，尚未保存。"
    case .subitemTooLong(let index):
      let excess = subitems[index].count - FocusItem.maximumSubitemLength
      return "第 \(index + 1) 条补充说明超出 \(excess) 字，尚未保存。"
    }
  }
}

struct CardEdit: Equatable {
  let draft: CardDraft
  let message: String?
}

struct PendingArchiveUndo: Equatable, Sendable {
  let operationID: UUID
  let archiveID: UUID
  let itemTitle: String
  let originalIndex: Int
  let wasExpanded: Bool
}

@MainActor
final class AppModel: ObservableObject {
  private static let archiveUndoDuration: TimeInterval = 8

  @Published private(set) var state: Keep3State
  @Published private(set) var selectedItemID: UUID?
  @Published private(set) var calendarMeetings: [CalendarLinkedMeeting] = []
  var onSelectPriority: () -> Void = {}
  var onUnlinkMeeting: (Data) -> Void = { _ in }
  var onCalendarPrioritiesChange: (([CalendarPriorityChoice], Set<UUID>?) -> Void)? {
    didSet { publishCalendarPriorities() }
  }

  // Visibility follows the current cards. Only a successfully loaded or saved
  // document can make an association eligible for permanent removal.
  private func publishCalendarPriorities() {
    guard let onCalendarPrioritiesChange else { return }
    let visible = state.items.map { CalendarPriorityChoice(id: $0.id, title: $0.title) }
    guard stateStore != nil, !hasUnsavedState, persistenceMessage == nil else {
      onCalendarPrioritiesChange(visible, nil)
      return
    }
    var retained = Set(visible.map(\.id))
    if let pendingArchiveUndo { retained.insert(pendingArchiveUndo.archiveID) }
    onCalendarPrioritiesChange(visible, retained)
  }

  func showCalendarMeetings(_ meetings: [CalendarLinkedMeeting]) {
    if calendarMeetings != meetings { calendarMeetings = meetings }
  }

  @Published private var actionMessage: String?
  @Published private var edits: [UUID: CardEdit] = [:]
  @Published var newItemTitle = "" {
    didSet {
      // Undoing into the last slot must not hide a new, unsubmitted title.
      if let pendingArchiveUndo, state.items.count == Keep3State.maximumItemCount - 1,
        !newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        dismissArchiveUndo(operationID: pendingArchiveUndo.operationID)
      }
    }
  }
  @Published private(set) var displayedComponent: SurfaceComponentID = .priorities
  @Published private(set) var persistenceMessage: String?
  @Published private(set) var pendingArchiveUndo: PendingArchiveUndo?
  private(set) var isNewDocument = false
  private(set) var scenes = CardScenes()
  private(set) var hasUnsavedState = false

  var unsavedCards: [UUID: CardEdit] { edits.filter { $0.value.message != nil } }

  var editorMessage: String? {
    selectedItemID.flatMap { edits[$0]?.message } ?? actionMessage
  }

  var hasPendingInput: Bool {
    edits.values.contains { $0.message != nil }
      || !newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var canRetrySave: Bool { hasUnsavedState && stateStore != nil }

  var onStateChange: ((Keep3State) -> Void)?
  var onShowPriorities: () -> Void = {}

  private let stateStore: (any StateStore)?
  private let now: () -> Date
  private let archiveUndoScheduler: any AppTimerScheduling
  private var archiveUndoTimer: (any AppTimerCancellation)?

  init(
    state: Keep3State = Keep3State(),
    now: @escaping () -> Date = Date.init,
    archiveUndoScheduler: any AppTimerScheduling = TaskAppTimerScheduler()
  ) {
    self.state = state
    self.now = now
    self.archiveUndoScheduler = archiveUndoScheduler
    selectedItemID = state.currentFocusID
    stateStore = nil
    scenes.update(state.items.map(\.id))
  }

  init(
    stateStore: any StateStore,
    now: @escaping () -> Date = Date.init,
    archiveUndoScheduler: any AppTimerScheduling = TaskAppTimerScheduler()
  ) {
    self.now = now
    self.archiveUndoScheduler = archiveUndoScheduler

    do {
      let result = try stateStore.load()
      self.stateStore = stateStore
      state = result.state
      isNewDocument = result.isNewDocument
      selectedItemID = result.state.currentFocusID
      persistenceMessage = result.message
      scenes.update(state.items.map(\.id))
    } catch {
      // A failed recovery leaves the original in place. Never autosave over it.
      self.stateStore = nil
      state = Keep3State()
      selectedItemID = nil
      persistenceMessage = "无法打开本地数据，已保留原文件。本次编辑不会保存。"
    }
  }

  static func live() -> AppModel {
    do {
      return AppModel(
        stateStore: try JSONStateStore.applicationSupport()
      )
    } catch {
      let model = AppModel()
      model.persistenceMessage = "无法访问本地数据目录，本次更改不会保存。"
      return model
    }
  }

  func surfaceSelected(_ component: SurfaceComponentID) {
    if displayedComponent != component { displayedComponent = component }
  }

  @discardableResult
  func addItem(
    title: String,
    details: String = "",
    subitems: [String] = []
  ) -> UUID? {
    mutate { next in
      let item = try FocusItem(title: title, details: details, subitems: subitems)
      try next.add(item)
      selectedItemID = item.id
      onSelectPriority()
      return item.id
    }
  }

  func updateItem(id: UUID, title: String, details: String, subitems: [String]) {
    updateDraft(CardDraft(title: title, details: details, subitems: subitems), for: id)
  }

  func draft(for item: FocusItem) -> CardDraft {
    if let edit = edits[item.id] { return edit.draft }
    // Keep outgoing views readable throughout their removal transition.
    let current = state.items.first(where: { $0.id == item.id }) ?? item
    return CardDraft(title: current.title, details: current.details, subitems: current.subitems)
  }

  func updateDraft(_ draft: CardDraft, for id: UUID) {
    mutate { next in
      do {
        try next.updateItem(
          id: id, title: draft.title, details: draft.details, subitems: draft.subitems)
        // Preserve a typed space between words while the stored title stays trimmed.
        if draft.title != draft.title.trimmingCharacters(in: .whitespacesAndNewlines) {
          edits[id] = CardEdit(draft: draft, message: nil)
        } else if edits[id] != nil {
          edits[id] = nil
        }
      } catch let error as FocusItem.ValidationError {
        edits[id] = CardEdit(draft: draft, message: draft.message(for: error))
      }
    }
  }

  func archiveItem(id: UUID) {
    guard edits[id]?.message == nil else {
      selectItem(id: id)
      return
    }
    mutate(invalidatingArchiveUndo: false, afterSaveAttempt: beginArchiveUndo) { next in
      guard let originalIndex = next.items.firstIndex(where: { $0.id == id }) else {
        throw Keep3State.MutationError.itemNotFound
      }
      let archived = try next.archive(id: id, at: now())
      edits[id] = nil
      let wasExpanded = selectedItemID == id
      if wasExpanded { selectedItemID = next.currentFocusID }
      return PendingArchiveUndo(
        operationID: UUID(),
        archiveID: archived.id,
        itemTitle: archived.item.title,
        originalIndex: originalIndex,
        wasExpanded: wasExpanded
      )
    }
  }

  func undoArchive(operationID: UUID) {
    guard let pendingArchiveUndo else {
      actionMessage = "这次归档已无法撤销。"
      return
    }
    guard pendingArchiveUndo.operationID == operationID else {
      return
    }

    mutate(invalidatingArchiveUndo: false) { next in
      defer { clearArchiveUndo() }
      try next.undoArchive(
        id: pendingArchiveUndo.archiveID,
        to: pendingArchiveUndo.originalIndex
      )
      if pendingArchiveUndo.wasExpanded { selectedItemID = pendingArchiveUndo.archiveID }
    }
  }

  func dismissArchiveUndo(operationID: UUID) {
    guard pendingArchiveUndo?.operationID == operationID else {
      return
    }
    clearArchiveUndo()
    publishCalendarPriorities()
  }

  func removeArchivedItem(id: UUID) {
    mutate { try $0.removeArchived(id: id) }
  }

  // Preview and commit share the same rule: don't expose an invalid draft's
  // previous title by moving it (or moving its predecessor) into first place.
  func draftBlockingMove(id: UUID, to index: Int) -> UUID? {
    guard !edits.isEmpty else { return nil }
    var preview = state
    guard (try? preview.moveItem(id: id, to: index)) != nil,
      let promoted = preview.currentFocusID, promoted != state.currentFocusID,
      edits[promoted]?.message != nil
    else { return nil }
    return promoted
  }

  func moveItem(id: UUID, to destinationIndex: Int) {
    if let blocked = draftBlockingMove(id: id, to: destinationIndex) {
      selectItem(id: blocked)
      return
    }
    let previousFocus = state.currentFocusID
    mutate { next in
      try next.moveItem(id: id, to: destinationIndex)
    }
    if state.currentFocusID != previousFocus, displayedComponent != .priorities {
      onShowPriorities()
    }
  }

  func collapseEditor() {
    selectedItemID = nil
    actionMessage = nil
  }

  func selectItem(id: UUID) {
    guard state.items.contains(where: { $0.id == id }) else {
      actionMessage = "找不到这件事。"
      return
    }
    selectedItemID = id
    onSelectPriority()
    actionMessage = nil
  }

  @discardableResult
  private func mutate<Result>(
    invalidatingArchiveUndo: Bool = true,
    afterSaveAttempt: ((Result) -> Void)? = nil,
    _ change: (inout Keep3State) throws -> Result
  ) -> Result? {
    var next = state
    let result: Result
    do {
      result = try change(&next)
    } catch {
      actionMessage = message(for: error)
      return nil
    }

    if actionMessage != nil { actionMessage = nil }
    guard next != state else { return result }
    if invalidatingArchiveUndo { clearArchiveUndo() }
    if next.items.map(\.id) != state.items.map(\.id) { scenes.update(next.items.map(\.id)) }
    state = next
    onStateChange?(next)
    save(next)
    // Start the full undo interval after the write, including a failed attempt.
    afterSaveAttempt?(result)
    publishCalendarPriorities()
    return result
  }

  func retrySave() {
    guard canRetrySave else { return }
    save(state)
    publishCalendarPriorities()
  }

  private func save(_ updatedState: Keep3State) {
    guard let stateStore else {
      hasUnsavedState = persistenceMessage != nil
      return
    }
    do {
      try stateStore.save(updatedState)
      hasUnsavedState = false
      persistenceMessage = nil
    } catch {
      hasUnsavedState = true
      persistenceMessage = "本地保存失败，更改暂时只保留在本次运行中。"
    }
  }

  private func beginArchiveUndo(_ pendingUndo: PendingArchiveUndo) {
    clearArchiveUndo()
    pendingArchiveUndo = pendingUndo
    archiveUndoTimer = archiveUndoScheduler.schedule(
      after: Self.archiveUndoDuration
    ) { [weak self] in
      self?.dismissArchiveUndo(operationID: pendingUndo.operationID)
    }
  }

  private func clearArchiveUndo() {
    guard pendingArchiveUndo != nil else { return }
    archiveUndoTimer?.cancel()
    archiveUndoTimer = nil
    pendingArchiveUndo = nil
  }

  private func message(for error: Error) -> String {
    switch error {
    case FocusItem.ValidationError.emptyTitle:
      return "标题不能为空。"
    case FocusItem.ValidationError.titleTooLong:
      return "标题最多 \(FocusItem.maximumTitleLength) 个字符。"
    case FocusItem.ValidationError.detailsTooLong:
      return "说明最多 \(FocusItem.maximumDetailsLength) 个字符。"
    case FocusItem.ValidationError.tooManySubitems:
      return "每件事最多包含 \(FocusItem.maximumSubitemCount) 条补充说明。"
    case FocusItem.ValidationError.subitemTooLong:
      return "每条补充说明最多 \(FocusItem.maximumSubitemLength) 个字符。"
    case Keep3State.MutationError.itemLimitReached:
      return "最多只能保留三件事。"
    case Keep3State.MutationError.invalidDestinationIndex:
      return "无法移动到这个位置。"
    case Keep3State.MutationError.duplicateItemID,
      Keep3State.MutationError.itemNotFound:
      return "找不到这件事。"
    default:
      return "无法更新内容。"
    }
  }
}
