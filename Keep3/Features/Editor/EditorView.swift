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

struct EditorView: View {
  @ObservedObject var model: AppModel
  @ObservedObject var preferences: AppPreferences
  @Environment(\.colorScheme) private var scheme
  @State private var lastRestored: UUID?
  @State private var lastPull: CardPull?
  @FocusState private var adding: Bool
  @Environment(\.reduceCardMotion) private var reduceMotion
  @State private var interaction: CardDrag?
  private var drag: CardReorder? { interaction?.reorder }
  private var pull: CardPull? { interaction?.pull }

  private var ids: [UUID] { model.state.items.map(\.id) }
  private var title: String { model.newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var extraCharacters: Int { title.count - FocusItem.maximumTitleLength }
  private var canAdd: Bool { !title.isEmpty && extraCharacters <= 0 }
  private var expanded: UUID? { model.selectedItemID }
  private var motion: Animation? {
    reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text(ids.isEmpty ? "现在，先做哪件事？" : "我的重点")
          .font(.system(size: 22, weight: .semibold))
        Spacer()
        headerStatus
          .animation(
            reduceMotion ? nil : .easeOut(duration: 0.16),
            value: model.pendingArchiveUndo?.operationID)
      }
      .frame(minHeight: 28)
      .padding(.horizontal, 4)
      .padding(.vertical, 4)

      GeometryReader { proxy in
        let layout = CardLayout(
          height: proxy.size.height,
          expanded: ids.isEmpty ? 0 : expanded.flatMap { ids.firstIndex(of: $0) },
          slots: min(ids.count + 1, Keep3State.maximumItemCount))
        ZStack(alignment: .top) {
          if let pull, model.unsavedCards[pull.id] == nil {
            ArchivePocket(pull: pull, scene: model.scenes[pull.id])
              .frame(height: layout.height(at: pull.source))
              .offset(y: layout.top(at: pull.source))
              .transition(.opacity)
          }
          ForEach(Array(model.state.items.enumerated()), id: \.element.id) { index, item in
            let extraction = pull?.id == item.id ? pull : nil
            let lifted = drag?.id == item.id || extraction != nil
            ItemEditorView(
              item: item,
              position: index + 1,
              scene: model.scenes[item.id],
              unsaved: model.unsavedCards[item.id],
              model: model,
              expanded: expanded == item.id,
              count: ids.count,
              dragHandle: CardDragHandle { change in
                handleDrag(change, id: item.id, layout: layout, width: proxy.size.width)
              }
            )
            .frame(height: layout.height(at: index))
            .modifier(CardLift(progress: lifted ? 1 : 0, expanded: expanded == item.id))
            .animation(
              lifted && !reduceMotion ? .easeOut(duration: 0.13) : motion, value: lifted
            )
            .rotationEffect(.degrees(reduceMotion ? 0 : extraction?.angle ?? 0))
            .offset(
              x: extraction?.offset ?? 0,
              y: layout.top(at: index) + (drag?.displacement(at: index) ?? 0)
            )
            .animation(lifted ? nil : motion, value: drag?.destination)
            .transition(cardTransition(for: item.id))
          }
          if ids.count < Keep3State.maximumItemCount {
            newItemCard
              .frame(height: layout.height(at: ids.count))
              .offset(y: layout.top(at: ids.count))
              .transition(.opacity)
          }
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        .onChange(of: layout) { interaction = nil }
        .onChange(of: ids) { interaction = nil }
        .animation(motion, value: expanded)
        .animation(motion, value: ids)
      }
      .task {
        // The host attaches before the AppKit window can accept first responder.
        await Task.yield()
        if !Task.isCancelled && ids.isEmpty { adding = true }
      }

      if let message = model.persistenceMessage {
        HStack {
          Label(message, systemImage: "exclamationmark.triangle")
            .lineLimit(2)
            .help(message)
          if model.canRetrySave {
            Button("重试保存", action: model.retrySave)
              .accessibilityIdentifier("editor.retrySave")
          }
        }
        .font(.callout)
        .accessibilityIdentifier("editor.persistence")
      }
    }
    .padding(.horizontal, 22)
    .padding(.bottom, 22)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor.root")
  }

  @ViewBuilder private var headerStatus: some View {
    if let drag, drag.destination != drag.source {
      let blocked = model.draftBlockingMove(id: drag.id, to: drag.destination) != nil
      Text(
        blocked ? "请先修正草稿" : (drag.destination == 0 ? "松开置顶" : "松开移到第 \(drag.destination + 1) 位")
      )
      .font(.callout.weight(.medium))
      .foregroundStyle(model.scenes[drag.id].color(dark: scheme == .dark, accent: true))
      .accessibilityIdentifier("editor.dropHint")
    } else if let pull, model.unsavedCards[pull.id] != nil {
      Text("请先修正草稿").font(.callout).foregroundStyle(.secondary)
    } else if let undo = model.pendingArchiveUndo {
      HStack(spacing: 8) {
        Button("撤销归档", systemImage: "arrow.uturn.backward") {
          lastRestored = undo.archiveID
          model.undoArchive(operationID: undo.operationID)
        }
        .accessibilityLabel("撤销归档“\(undo.itemTitle)”")
        .accessibilityIdentifier("editor.undoArchive")
        Button {
          model.dismissArchiveUndo(operationID: undo.operationID)
        } label: {
          Image(systemName: "xmark").font(.caption).frame(width: 22, height: 22)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("关闭撤销提示")
        .accessibilityIdentifier("editor.dismissArchiveUndo")
      }
      .buttonStyle(.borderless)
      .id(undo.operationID)
      .transition(.opacity)
    } else if let message = model.editorMessage, expanded.flatMap({ model.unsavedCards[$0] }) == nil
    {
      Text(message).foregroundStyle(.red).font(.callout)
    } else if !ids.isEmpty {
      Text("\(ids.count) / \(Keep3State.maximumItemCount)")
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityLabel("已写下 \(ids.count) 件，最多三件")
        .accessibilityIdentifier("editor.count")
    }
  }

  private func handleDrag(
    _ change: CardDragHandle.Change, id: UUID, layout: CardLayout, width: CGFloat
  ) {
    switch change {
    case .click:
      if expanded == id { model.collapseEditor() } else { model.selectItem(id: id) }
    case .move(.vertical, let offset):
      guard ids.count > 1, let source = ids.firstIndex(of: id) else { return }
      var next = drag ?? CardReorder(id: id, source: source, count: ids.count, layout: layout)
      guard next.id == id else { return }
      if next.track(offset), model.draftBlockingMove(id: id, to: next.destination) == nil {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
      }
      interaction = .reorder(next)
    case .move(.horizontal, let offset):
      guard let source = ids.firstIndex(of: id) else { return }
      var next = pull ?? CardPull(id: id, source: source, width: width)
      guard next.id == id else { return }
      if model.unsavedCards[id] != nil {
        next.track(offset / (4 + abs(offset) / 38))
      } else if next.track(offset) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
      }
      interaction = .pull(next)
    case .release(.vertical, let offset):
      guard var finished = drag, finished.id == id else { return }
      finished.track(offset)
      withAnimation(motion) {
        interaction = nil
        if finished.source != finished.destination {
          model.moveItem(id: id, to: finished.destination)
        }
      }
    case .release(.horizontal, let offset):
      guard let finished = pull, finished.id == id else { return }
      withAnimation(motion) {
        interaction = nil
        if model.unsavedCards[id] != nil {
          model.selectItem(id: id)
        } else if finished.shouldArchive(onRelease: offset) {
          lastPull = finished
          model.archiveItem(id: id)
        }
      }
    case .cancel:
      withAnimation(motion) { interaction = nil }
    }
  }

  private func cardTransition(for id: UUID) -> AnyTransition {
    guard !reduceMotion else { return .opacity }
    let leaving = pull.flatMap { $0.id == id ? $0.exitEdge : nil } ?? .trailing
    let returning = lastPull.flatMap { $0.id == id ? $0.exitEdge : nil } ?? .trailing
    return .asymmetric(
      insertion: id == lastRestored
        ? .move(edge: returning) : .opacity.combined(with: .scale(scale: 0.94)),
      removal: .move(edge: leaving).animation(.easeIn(duration: 0.21)))
  }

  private var newItemCard: some View {
    let first = ids.isEmpty
    let scene = model.scenes.available.first ?? .coast
    let accent = scene.color(dark: scheme == .dark, accent: true)
    let prompt = first ? "写下第一件重要的事" : (ids.count == 1 ? "添加第二件事" : "添加第三件事")
    return HStack(alignment: first ? .firstTextBaseline : .center, spacing: 12) {
      CardNumber(position: ids.count + 1, scene: scene)
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          TextField(
            "新事项标题", text: $model.newItemTitle,
            prompt: Text(prompt).foregroundColor(.primary.opacity(0.58))
          )
          .font(.system(size: first ? 21 : 15, weight: first ? .semibold : .medium))
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          .focused($adding)
          .onSubmit(addItem)
          .accessibilityLabel("新事项标题")
          .accessibilityIdentifier("editor.newItemTitle")
          .padding(.vertical, 5)
          .overlay(alignment: .bottom) {
            if first || adding {
              Rectangle().fill(accent.opacity(adding ? 0.85 : 0.44)).frame(height: 1)
            }
          }
          if !first {
            Button("添加", systemImage: "plus", action: addItem)
              .labelStyle(.iconOnly)
              .buttonStyle(EditorIconStyle(onArtwork: canAdd))
              .disabled(!canAdd)
              .accessibilityIdentifier("editor.addItem")
          }
        }
        if extraCharacters > 0 {
          Text("标题超出 \(extraCharacters) 字")
            .font(.callout.weight(.medium))
            .foregroundStyle(accent)
            .accessibilityIdentifier("editor.newItemError")
        }
        if first {
          Button(action: addItem) {
            HStack(spacing: 6) {
              Text(preferences.showsFocusTitle ? "显示在顶部" : "添加重点")
              Image(systemName: "return").accessibilityHidden(true)
            }
          }
          .buttonStyle(CardPrimaryButtonStyle(accent: accent))
          .disabled(!canAdd)
          .accessibilityIdentifier("editor.addItem")
          .padding(.top, 6)
        }
      }
      .frame(maxWidth: first ? 358 : 390)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 18)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background { CardArtwork(scene: scene, expanded: first, firstEntry: first) }
    .tint(accent)
    .contentShape(Rectangle())
    .onTapGesture { adding = true }
  }

  private func addItem() {
    let first = ids.isEmpty
    guard canAdd, model.addItem(title: title) != nil else { return }
    model.newItemTitle = ""
    adding = false
    if first && preferences.showsFocusTitle && model.displayedComponent != .priorities {
      model.onShowPriorities()
    }
  }
}
