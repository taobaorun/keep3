import SwiftUI

struct ItemEditorView: View {
  let item: FocusItem
  let position: Int
  let scene: CardScene
  let unsaved: CardEdit?
  @ObservedObject var model: AppModel
  let expanded: Bool
  let count: Int
  let dragHandle: CardDragHandle
  @Environment(\.reduceCardMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var hovering = false

  private var accent: Color { scene.color(dark: scheme == .dark, accent: true) }

  var body: some View {
    GeometryReader { proxy in
      Group {
        if expanded {
          expandedCard(size: proxy.size)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
        } else {
          foldedCard(width: proxy.size.width)
            .transition(.opacity)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
      .clipShape(CardArtwork.shape)
      .background { CardArtwork(scene: scene, expanded: expanded) }
      .onHover { hovering = $0 }
    }
  }

  private func foldedCard(width: CGFloat) -> some View {
    Button {
      model.selectItem(id: item.id)
    } label: {
      HStack(spacing: 10) {
        rank
        Text(item.title)
          .font(.system(size: 16, weight: .semibold))
          .lineLimit(1)
          .frame(maxWidth: width * 0.61, alignment: .leading)
        Spacer(minLength: 0)
        if unsaved != nil {
          Label("未保存", systemImage: "exclamationmark.triangle")
            .font(.caption.bold())
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(scene.color(dark: scheme == .dark, accent: false), in: Capsule())
        }
      }
      .padding(.horizontal, 17)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .overlay { dragHandle.accessibilityHidden(true) }
    .accessibilityLabel(itemLabel)
    .accessibilityHint("展开卡片")
    .accessibilityIdentifier("editor.item.\(position)")
    .accessibilityActions { cardActions }
  }

  private func expandedCard(size: CGSize) -> some View {
    let editorWidth = max(0, min(size.width * 0.58, size.width - 238))
    return HStack(alignment: .top, spacing: 0) {
      Button(action: model.collapseEditor) {
        rank
          .frame(height: 38)
          .padding(.top, 11)
          .padding(.leading, 17)
          .frame(maxHeight: .infinity, alignment: .top)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .overlay { dragHandle.accessibilityHidden(true) }
      .accessibilityLabel(itemLabel)
      .accessibilityHint("收起卡片")
      .accessibilityAddTraits(.isSelected)
      .accessibilityIdentifier("editor.item.\(position)")
      .accessibilityActions { cardActions }

      // The editing column owns text selection and scrolling, including its note insets.
      CardContents(
        draft: Binding(
          get: { model.draft(for: item) },
          set: { model.updateDraft($0, for: item.id) }
        ),
        message: unsaved?.message, accent: accent,
        meetings: model.calendarMeetings.filter { $0.priority == item.id },
        onUnlink: model.onUnlinkMeeting
      )
      .frame(width: editorWidth, height: max(0, size.height - 28), alignment: .topLeading)
      .padding(.horizontal, DetailsTextView.inset.width)
      .padding(.vertical, 14)

      dragHandle
        .accessibilityHidden(true)
    }
  }

  private var itemLabel: String {
    "第 \(position) 件，\(item.title)\(position == 1 ? "，当前重点" : "")\(unsaved == nil ? "" : "，未保存")"
  }

  private var rank: some View {
    CardNumber(position: position, scene: scene)
      .overlay(alignment: .leading) {
        HStack(spacing: 2) {
          ForEach(0..<2, id: \.self) { _ in
            VStack(spacing: 2) {
              ForEach(0..<3, id: \.self) { _ in
                Circle().frame(width: 2, height: 2)
              }
            }
          }
        }
        .foregroundStyle(accent.opacity(hovering ? 0.85 : 0.36))
        .offset(x: -8)
        .allowsHitTesting(false)
      }
  }

  @ViewBuilder private var cardActions: some View {
    if unsaved == nil {
      Button("归档") { model.archiveItem(id: item.id) }
    }
    if position > 1 {
      Button("上移") { model.moveItem(id: item.id, to: position - 2) }
    }
    if position < count {
      Button("下移") { model.moveItem(id: item.id, to: position) }
    }
  }
}

private struct CardContents: View {
  @Binding var draft: CardDraft
  let message: String?
  let accent: Color
  let meetings: [CalendarLinkedMeeting]
  let onUnlink: (Data) -> Void
  @FocusState private var focused: Field?
  @State private var addingNote = false

  private enum Field: Hashable {
    case title
    case note(Int)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      TextField("这件事是什么？", text: $draft.title)
        .font(.system(size: 21, weight: .semibold))
        .lineLimit(1)
        .truncationMode(.tail)
        .help(draft.title)
        .focused($focused, equals: .title)
        .padding(.vertical, 3)
        .accessibilityLabel("事项标题")
        .accessibilityIdentifier("editor.title")
      if let message {
        HStack(spacing: 8) {
          Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout.weight(.medium))
            .foregroundStyle(accent)
            .accessibilityIdentifier("editor.draftError")
            .onAppear { announce(message) }
          Button("复制草稿") {
            let text = ([draft.title, draft.details] + draft.subitems).joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
          }
          .buttonStyle(.link)
          .fixedSize()
          .accessibilityIdentifier("editor.copyDraft")
        }
      }
      ScrollViewReader { scroll in
        ScrollView {
          VStack(alignment: .leading, spacing: 7) {
            ForEach(meetings) { meeting in
              HStack(spacing: 5) {
                Label(meeting.label, systemImage: "calendar")
                  .lineLimit(1)
                  .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                  onUnlink(meeting.id)
                } label: {
                  Image(systemName: "xmark.circle").frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help("解除本次日程关联")
                .accessibilityLabel("解除关联，\(meeting.title)")
                .accessibilityIdentifier("editor.unlinkMeeting")
              }
              .font(.caption.weight(.medium))
              .foregroundStyle(accent)
              .accessibilityElement(children: .contain)
              .accessibilityIdentifier("editor.linkedMeeting")
            }
            CardDetailsEditor(text: $draft.details, accent: accent)
              .padding(.horizontal, -DetailsTextView.inset.width)

            ForEach(draft.subitems.indices, id: \.self) { index in
              HStack(spacing: 7) {
                Image(systemName: "minus").font(.caption2).foregroundStyle(accent)
                TextField(
                  "补充说明 \(index + 1)",
                  text: Binding(
                    get: { draft.subitems.indices.contains(index) ? draft.subitems[index] : "" },
                    set: {
                      if draft.subitems.indices.contains(index) {
                        draft.subitems[index] = $0
                      }
                    }
                  )
                )
                .focused($focused, equals: .note(index))
                .accessibilityLabel("补充说明 \(index + 1)")
                .accessibilityIdentifier("editor.subitem.\(index + 1)")
                Button {
                  draft.subitems.remove(at: index)
                } label: {
                  Image(systemName: "xmark").font(.caption2).frame(width: 21, height: 20)
                }
                .buttonStyle(.plain)
                .opacity(focused == .note(index) ? 0.7 : 0.33)
                .accessibilityLabel("移除补充说明 \(index + 1)")
                .accessibilityIdentifier("editor.removeSubitem.\(index + 1)")
              }
              .id(index)
            }
            if draft.subitems.count < FocusItem.maximumSubitemCount {
              Button("补充说明", systemImage: "plus") {
                addingNote = true
                draft.subitems.append("")
              }
              .font(.system(size: 12, weight: .medium))
              .buttonStyle(.plain)
              .foregroundStyle(.secondary)
              .accessibilityLabel("添加补充说明")
              .accessibilityIdentifier("editor.addSubitem")
            }
          }
          .padding(.horizontal, DetailsTextView.inset.width)
          .padding(.bottom, 5)
        }
        .padding(.horizontal, -DetailsTextView.inset.width)
        .onChange(of: draft.subitems.count) { previous, count in
          if addingNote && count > previous {
            addingNote = false
            focused = .note(count - 1)
            scroll.scrollTo(count - 1, anchor: .bottom)
          }
        }
      }
    }
    .textFieldStyle(.plain)
    .focusEffectDisabled()
    .tint(accent)
  }

  private func announce(_ text: String) {
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
  }
}
