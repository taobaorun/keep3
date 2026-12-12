import AppKit
import SwiftUI

struct SidebarRowPressButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(
        !isEnabled
          ? 0.5 : configuration.isPressed ? 0.78 : 1
      )
      .animation(
        InteractionMotion.strongEaseOut(
          duration: InteractionMotion.pressInDuration
        ),
        value: configuration.isPressed
      )
  }
}

// Keep artwork attached to an item through reorders without changing the saved document.
struct CardScenes {
  private var assignments: [UUID: CardScene] = [:]

  mutating func update(_ ids: [UUID]) {
    assignments = assignments.filter { ids.contains($0.key) }
    for id in ids where assignments[id] == nil {
      assignments[id] = available.first
    }
  }

  var available: [CardScene] {
    CardScene.allCases.filter { !assignments.values.contains($0) }
  }

  subscript(_ id: UUID) -> CardScene {
    assignments[id] ?? available.first ?? .coast
  }
}

struct EditorView: View {
  @ObservedObject var model: AppModel
  @State private var newItemTitle = ""
  @State private var scenes = CardScenes()
  @State private var lastRestored: UUID?
  @State private var deleting: FocusItem?
  @FocusState private var adding: Bool
  @Environment(\.reduceCardMotion) private var reduceMotion
  @State private var drag: Drag?

  private struct Drag {
    let id: UUID
    let offset: CGFloat
  }

  private var ids: [UUID] { model.state.items.map(\.id) }
  private var expanded: UUID? { model.selectedItemID }
  private var motion: Animation? {
    reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.08)
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        Text("最重要的三件事")
          .font(.system(size: 22, weight: .semibold))
        Spacer()
        if ids.count > 1 {
          Label("拖动序号调整优先级", systemImage: "arrow.up.arrow.down")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 5)

      GeometryReader { proxy in
        let layout = CardLayout(
          height: proxy.size.height,
          expanded: ids.isEmpty ? 0 : expanded.flatMap { ids.firstIndex(of: $0) })
        VStack(spacing: CardLayout.spacing) {
          ForEach(Array(model.state.items.enumerated()), id: \.element.id) { index, item in
            ItemEditorView(
              item: item,
              position: index + 1,
              scene: scenes[item.id],
              model: model,
              expanded: expanded == item.id,
              current: model.state.currentFocusID == item.id,
              count: ids.count,
              onDelete: { deleting = item },
              dragHandle: CardDragHandle { change in
                handleDrag(change, id: item.id, layout: layout)
              }
            )
            .frame(height: layout.height(at: index))
            .scaleEffect(drag?.id == item.id && !reduceMotion ? 1.012 : 1)
            .offset(y: drag?.id == item.id ? drag?.offset ?? 0 : 0)
            .zIndex(drag?.id == item.id ? 4 : expanded == item.id ? 2 : 1)
            .transition(cardTransition(for: item.id))
          }
          if ids.count < Keep3State.maximumItemCount {
            newItemCard
              .frame(height: layout.height(at: ids.count))
              .transition(.opacity)
            ForEach(Array((ids.count + 1)..<Keep3State.maximumItemCount), id: \.self) { index in
              placeholder(at: index)
                .frame(height: layout.height(at: index))
            }
          }
        }
        .animation(motion, value: expanded)
        .animation(motion, value: ids)
        .animation(motion, value: model.state.currentFocusID)
      }
      .onChange(of: ids, initial: true) { _, ids in
        scenes.update(ids)
      }

      if let message = model.persistenceMessage {
        Label(message, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange).font(.caption)
          .lineLimit(2)
          .help(message)
      }

      footer
        .frame(minHeight: 26)
        .padding(.horizontal, 5)
        .animation(
          reduceMotion ? nil : .easeOut(duration: 0.18),
          value: model.pendingArchiveUndo?.operationID)
    }
    .padding(.horizontal, 22)
    .padding(.bottom, 14)
    .accessibilityIdentifier("editor.root")
    .confirmationDialog(
      "永久删除“\(deleting?.title ?? "")”？",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      presenting: deleting
    ) { item in
      Button("永久删除", role: .destructive) {
        model.removeItem(id: item.id)
      }
      .accessibilityIdentifier("editor.confirmDelete")
      Button("取消", role: .cancel) {}
        .accessibilityIdentifier("editor.cancelDelete")
    } message: { _ in
      Text("这件事不会保存在历史记录中，且无法恢复。")
    }
  }

  private func handleDrag(_ change: CardDragHandle.Change, id: UUID, layout: CardLayout) {
    switch change {
    case .click:
      model.selectItem(id: id)
    case .move(let offset):
      guard ids.count > 1 else { return }
      drag = Drag(id: id, offset: offset)
    case .release(let offset):
      withAnimation(motion) { drag = nil }
      guard let source = ids.firstIndex(of: id) else { return }
      let y = layout.handleCenter(at: source) + offset
      let target = layout.destination(y: y, count: ids.count)
      if source != target { model.moveItem(id: id, to: target) }
    case .cancel:
      withAnimation(motion) { drag = nil }
    }
  }

  private func cardTransition(for id: UUID) -> AnyTransition {
    guard !reduceMotion else { return .opacity }
    let archive = AnyTransition.scale(scale: 0.48, anchor: .topTrailing)
      .combined(with: .offset(y: -38)).combined(with: .opacity)
    let delete = AnyTransition.scale(scale: 0.86, anchor: .bottom)
      .combined(with: .offset(y: 32)).combined(with: .opacity)
    return .asymmetric(
      insertion: id == lastRestored ? archive : .opacity.combined(with: .scale(scale: 0.94)),
      removal: deleting?.id == id ? delete : archive)
  }

  private var newItemCard: some View {
    let first = ids.isEmpty
    let canAdd = !newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let scene = scenes.available.first ?? .coast
    return HStack(spacing: 12) {
      CardNumber(position: ids.count + 1, scene: scene)
      VStack(alignment: .leading, spacing: 12) {
        if first {
          Text("还没有重点").font(.title2.bold())
        }
        HStack(spacing: 8) {
          TextField(first ? "写下第一件重要的事" : "添加一件事", text: $newItemTitle)
            .font(.system(size: first ? 17 : 15, weight: .medium))
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .focused($adding)
            .onSubmit(addItem)
            .accessibilityLabel("新事项标题")
            .accessibilityIdentifier("editor.newItemTitle")
          Button(action: addItem) { Image(systemName: "plus") }
            .buttonStyle(EditorButtonStyle(accent: true, iconOnly: true))
            .disabled(!canAdd)
            .accessibilityLabel("添加事项")
            .accessibilityIdentifier("editor.addItem")
        }
        .frame(maxWidth: 340)
        .overlay(alignment: .bottom) {
          if adding { Capsule().fill(.primary.opacity(0.18)).frame(height: 1) }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background { CardArtwork(scene: scene, expanded: first) }
    .contentShape(Rectangle())
    .onTapGesture { adding = true }
  }

  private func placeholder(at index: Int) -> some View {
    let scene = scenes.available.dropFirst(index - ids.count).first ?? .forest
    return HStack(spacing: 14) {
      CardNumber(position: index + 1, scene: scene)
      Text(index == 1 ? "第二件事" : "第三件事")
        .font(.body.weight(.medium))
      Spacer()
    }
    .padding(.horizontal, 20)
    .frame(maxHeight: .infinity)
    .background { CardArtwork(scene: scene, expanded: false) }
    .opacity(0.54)
    .accessibilityHidden(true)
  }

  @ViewBuilder private var footer: some View {
    if let message = model.editorMessage {
      Text(message).foregroundStyle(.red).font(.caption)
    }
    if let undo = model.pendingArchiveUndo {
      HStack(spacing: 12) {
        Label("已归档“\(undo.itemTitle)”", systemImage: "archivebox")
          .lineLimit(1)
        Button("撤销") {
          lastRestored = undo.archiveID
          model.undoArchive(operationID: undo.operationID)
        }
        .accessibilityIdentifier("editor.undoArchive")
        Button {
          model.dismissArchiveUndo(operationID: undo.operationID)
        } label: {
          Image(systemName: "xmark")
        }
        .accessibilityLabel("关闭撤销提示")
        .accessibilityIdentifier("editor.dismissArchiveUndo")
      }
      .buttonStyle(.borderless)
      .id(undo.operationID)
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 7)))
    } else if model.editorMessage == nil && model.persistenceMessage == nil {
      HStack {
        Label("把重要的事留在视线里", systemImage: "scope")
        Spacer()
        if ids.count == Keep3State.maximumItemCount {
          Text("三件事已全部写下")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func addItem() {
    guard model.addItem(title: newItemTitle) != nil else { return }
    newItemTitle = ""
    adding = false
  }
}

struct CardLayout {
  static let spacing: CGFloat = 11
  let height: CGFloat
  let expanded: Int?

  func height(at index: Int) -> CGFloat {
    let total = max(0, height - Self.spacing * 2)
    let compact = min(78, total * 0.18)
    guard let expanded else { return total / 3 }
    return expanded == index ? total - compact * 2 : compact
  }

  func handleCenter(at index: Int) -> CGFloat {
    let top = (0..<index).reduce(CGFloat.zero) { $0 + height(at: $1) + Self.spacing }
    return top + (index == expanded ? 33 : height(at: index) / 2)
  }

  func destination(y: CGFloat, count: Int) -> Int {
    var bottom: CGFloat = 0
    for index in 0..<count {
      bottom += height(at: index)
      if y <= bottom + Self.spacing / 2 { return index }
      bottom += Self.spacing
    }
    return max(0, count - 1)
  }
}
