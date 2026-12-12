import SwiftUI

struct ItemEditorView: View {
  let item: FocusItem
  let position: Int
  let scene: CardScene
  // Snapshot these flags so an outgoing card keeps its contents during removal.
  let model: AppModel
  let expanded: Bool
  let current: Bool
  let count: Int
  let onDelete: () -> Void
  let dragHandle: CardDragHandle
  @Environment(\.reduceCardMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var hovering = false

  private var accent: Color { scene.color(dark: scheme == .dark, accent: true) }

  var body: some View {
    GeometryReader { proxy in
      let height = proxy.size.height
      ZStack(alignment: .topLeading) {
        if expanded {
          CardContents(item: item, accent: accent) { title, details, notes in
            model.updateItem(id: item.id, title: title, details: details, subitems: notes)
          }
          .frame(
            width: min(proxy.size.width * 0.61, proxy.size.width - 255),
            height: max(0, height - 35), alignment: .topLeading
          )
          .padding(.top, 17)
          .padding(.leading, 74)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -12)))

          actions
            .padding(.top, 15)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, alignment: .topTrailing)
            .transition(.opacity)
        }

        HStack(spacing: 14) {
          CardNumber(position: position, scene: scene)
            .overlay(alignment: .bottom) {
              if hovering && count > 1 {
                Image(systemName: "line.3.horizontal")
                  .font(.caption2).foregroundStyle(accent).offset(y: 12)
              }
            }
            .frame(height: 38)
            .overlay { dragHandle }
            .help("拖动调整优先级")
            .accessibilityElement(children: .ignore)
            .accessibilityHidden(!expanded)
            .accessibilityAddTraits([.isButton, .isSelected])
            .accessibilityAction { model.selectItem(id: item.id) }
            .accessibilityLabel(itemLabel)
            .accessibilityIdentifier("editor.item.\(position)")

          if !expanded {
            Button {
              model.selectItem(id: item.id)
            } label: {
              Text(item.title)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .frame(width: max(40, proxy.size.width - 246), height: height, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(itemLabel)
            .accessibilityIdentifier("editor.item.\(position)")
            .transition(.opacity)
          }
        }
        .frame(height: expanded ? 38 : height)
        .padding(.top, expanded ? 14 : 0)
        .padding(.leading, 20)

        HStack(spacing: 9) {
          if current {
            Label("当前重点", systemImage: "scope")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(accent)
              .padding(.horizontal, 11)
              .frame(height: 31)
              .background(.thickMaterial, in: Capsule())
              .overlay(Capsule().strokeBorder(.white.opacity(0.7)))
              .accessibilityIdentifier("editor.currentFocus")
          } else {
            Button("设为当前", systemImage: "scope") {
              model.setCurrentFocus(id: item.id)
            }
            .accessibilityLabel("设为当前重点")
            .accessibilityIdentifier(
              expanded ? "editor.makeCurrent" : "editor.makeCurrent.\(position)")
          }
          Button {
            if expanded { model.collapseEditor() } else { model.selectItem(id: item.id) }
          } label: {
            Image(systemName: "chevron.down")
              .rotationEffect(.degrees(expanded ? 180 : 0))
          }
          .accessibilityLabel(expanded ? "收起第 \(position) 件" : "展开第 \(position) 件")
          .accessibilityIdentifier("editor.toggle.\(position)")
        }
        .buttonStyle(CardActionStyle())
        .padding(.trailing, 16)
        .padding(.bottom, expanded ? 16 : 0)
        .frame(
          maxWidth: .infinity, maxHeight: .infinity,
          alignment: expanded ? .bottomTrailing : .trailing)
      }
      .frame(width: proxy.size.width, height: height, alignment: .topLeading)
      .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
      .background {
        CardArtwork(scene: scene, expanded: expanded)
        if !expanded {
          Color.clear.contentShape(Rectangle()).onTapGesture { model.selectItem(id: item.id) }
        }
      }
      .onHover { hovering = $0 }
    }
  }

  private var itemLabel: String {
    "第 \(position) 件，\(item.title)\(current ? "，当前重点" : "")"
  }

  private var actions: some View {
    HStack(spacing: 6) {
      Button("上移", systemImage: "arrow.up") { model.moveItem(id: item.id, to: position - 2) }
        .disabled(position == 1)
        .help("提高优先级")
        .accessibilityIdentifier("editor.moveUp")
      Button("下移", systemImage: "arrow.down") { model.moveItem(id: item.id, to: position) }
        .disabled(position == count)
        .help("降低优先级")
        .accessibilityIdentifier("editor.moveDown")
      Button("归档", systemImage: "archivebox") { model.archiveItem(id: item.id) }
        .help("归档到历史记录")
        .accessibilityIdentifier("editor.archive")
      Menu {
        Button("永久删除…", systemImage: "trash", role: .destructive, action: onDelete)
          .accessibilityIdentifier("editor.permanentDelete")
      } label: {
        Image(systemName: "ellipsis")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .frame(width: 31, height: 31)
      .background(.regularMaterial, in: Circle())
      .overlay(Circle().strokeBorder(.white.opacity(0.5)).allowsHitTesting(false))
      .tint(.primary)
      .accessibilityLabel("更多")
      .accessibilityIdentifier("editor.moreActions")
    }
    .labelStyle(.iconOnly)
    .buttonStyle(CardActionStyle())
  }
}

private struct CardContents: View {
  let accent: Color
  let onUpdate: (String, String, [String]) -> Void
  @State private var title: String
  @State private var details: String
  @State private var subitems: [String]
  @FocusState private var focused: Field?

  private enum Field: Hashable {
    case title
    case note(Int)
  }

  init(item: FocusItem, accent: Color, onUpdate: @escaping (String, String, [String]) -> Void) {
    self.accent = accent
    self.onUpdate = onUpdate
    _title = State(initialValue: item.title)
    _details = State(initialValue: item.details)
    _subitems = State(initialValue: item.subitems)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      TextField("这件事是什么？", text: $title)
        .font(.system(size: 21, weight: .semibold))
        .focused($focused, equals: .title)
        .padding(.vertical, 3)
        .accessibilityLabel("事项标题")
        .accessibilityIdentifier("editor.title")
      ScrollViewReader { scroll in
        ScrollView {
          VStack(alignment: .leading, spacing: 7) {
            CardDetailsEditor(text: $details, accent: accent)
              .padding(.horizontal, -DetailsTextView.inset.width)

            ForEach(subitems.indices, id: \.self) { index in
              HStack(spacing: 7) {
                Image(systemName: "minus").font(.caption2).foregroundStyle(accent)
                TextField(
                  "补充说明 \(index + 1)",
                  text: Binding(
                    get: { subitems.indices.contains(index) ? subitems[index] : "" },
                    set: { if subitems.indices.contains(index) { subitems[index] = $0 } }
                  )
                )
                .focused($focused, equals: .note(index))
                .accessibilityLabel("补充说明 \(index + 1)")
                .accessibilityIdentifier("editor.subitem.\(index + 1)")
                Button {
                  subitems.remove(at: index)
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
            if subitems.count < FocusItem.maximumSubitemCount {
              Button("补充说明", systemImage: "plus") { subitems.append("") }
                .font(.system(size: 12, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .accessibilityLabel("添加补充说明")
                .accessibilityIdentifier("editor.addSubitem")
            }
          }
          .padding(.horizontal, DetailsTextView.inset.width)
          .padding(.bottom, 5)
        }
        .padding(.horizontal, -DetailsTextView.inset.width)
        .onChange(of: subitems.count) { previous, count in
          if count > previous {
            focused = .note(count - 1)
            scroll.scrollTo(count - 1, anchor: .bottom)
          }
        }
      }
    }
    .textFieldStyle(.plain)
    .focusEffectDisabled()
    .tint(accent)
    .onChange(of: title) { save() }
    .onChange(of: details) { save() }
    .onChange(of: subitems) { save() }
  }

  private func save() { onUpdate(title, details, subitems) }
}

// Limit mouse tracking to the rank so selecting and dragging text remains native.
struct CardDragHandle: NSViewRepresentable {
  enum Change {
    case click
    case move(CGFloat)
    case release(CGFloat)
    case cancel
  }

  let onChange: (Change) -> Void

  func makeNSView(context: Context) -> HandleView {
    let view = HandleView()
    view.onChange = onChange
    return view
  }

  func updateNSView(_ view: HandleView, context: Context) {
    view.onChange = onChange
  }

  final class HandleView: NSView {
    var onChange: ((Change) -> Void)?
    private var startY: CGFloat?
    private var moving = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
      startY = event.locationInWindow.y
      moving = false
    }

    override func mouseDragged(with event: NSEvent) {
      guard let startY else { return }
      let distance = startY - event.locationInWindow.y
      guard moving || abs(distance) > 3 else { return }
      moving = true
      onChange?(.move(distance))
    }

    override func mouseUp(with event: NSEvent) {
      guard let startY else { return }
      self.startY = nil
      onChange?(moving ? .release(startY - event.locationInWindow.y) : .click)
    }

    override func cancelOperation(_ sender: Any?) {
      startY = nil
      onChange?(.cancel)
    }
  }
}
