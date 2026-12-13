import SwiftUI

struct HistoryView: View {
  private static let archiveDate = Date.FormatStyle()
    .locale(Locale(identifier: "zh-Hans"))
    .year().month().day().hour().minute()
  @ObservedObject var model: AppModel
  let onOpenEditor: () -> Void

  @State private var selectedArchiveID: UUID?
  @State private var deletionTarget: ArchivedFocusItem?
  @State private var exportDocument: MarkdownDocument?
  @State private var exportFilename = "Keep3-导出.md"
  @State private var isExporting = false
  @State private var exportMessage: String?
  @State private var hoveredArchiveID: UUID?
  @FocusState private var focusedArchiveID: UUID?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text("历史记录").font(.title2.weight(.semibold))
        Spacer()
        if model.hasPendingInput {
          Text("草稿不导出").foregroundStyle(.secondary).font(.callout)
        }
        Button("导出全部", systemImage: "square.and.arrow.up", action: beginCompleteExport)
          .disabled(model.state.items.isEmpty && model.state.archivedItems.isEmpty)
          .help("导出当前重点与历史记录")
          .accessibilityIdentifier("history.exportAll")
      }
      .padding(.horizontal, 24)
      .padding(.vertical, 16)
      if let message = exportMessage {
        Label(message, systemImage: "exclamationmark.triangle")
          .font(.callout)
          .foregroundStyle(.red)
          .accessibilityLabel("导出错误，\(message)")
          .accessibilityIdentifier("history.exportError")
          .padding(.bottom, 10)
          .id(message)
          .transition(transientMessageTransition)
      }
      if let message = model.persistenceMessage, model.hasUnsavedState {
        Label(message, systemImage: "exclamationmark.triangle")
          .font(.callout)
          .padding(.bottom, 10)
      }
      if model.state.archivedItems.isEmpty {
        ContentUnavailableView {
          Label("还没有归档的重点", systemImage: "archivebox")
        } actions: {
          Button("回到重点", action: onOpenEditor)
            .accessibilityIdentifier("history.backToEditor")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.empty")
      } else {
        Divider()
        HSplitView {
          ScrollView {
            LazyVStack(spacing: 6) {
              ForEach(model.state.archivedItems) { item in historyButton(item) }
            }
            .padding(12)
          }
          .frame(minWidth: 210, idealWidth: 240, maxWidth: 280)
          detail
            .frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .frame(minWidth: 720, minHeight: 520)
    .onAppear(perform: repairSelection)
    .onChange(of: model.state.archivedItems.map(\.id)) {
      repairSelection()
    }
    .fileExporter(
      isPresented: $isExporting,
      document: exportDocument,
      contentType: MarkdownDocument.contentType,
      defaultFilename: exportFilename
    ) { result in
      handleExportResult(result)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("history.root")
  }

  @ViewBuilder
  private var detail: some View {
    if let archivedItem = selectedArchivedItem {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          VStack(alignment: .leading, spacing: 6) {
            Text(archivedItem.item.title)
              .font(.title2)
              .fontWeight(.semibold)
              .textSelection(.enabled)
            Text(archivedItem.archivedAt.formatted(Self.archiveDate))
              .font(.callout)
              .foregroundStyle(.secondary)
              .accessibilityLabel(
                "归档时间，\(archivedItem.archivedAt.formatted(Self.archiveDate))"
              )
          }

          if !archivedItem.item.details.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              Text("说明")
                .font(.headline)
              Text(archivedItem.item.details)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
          }

          if !archivedItem.item.subitems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
              Text("补充说明")
                .font(.headline)
              ForEach(
                Array(archivedItem.item.subitems.enumerated()),
                id: \.offset
              ) { _, subitem in
                Label(subitem, systemImage: "circle.fill")
                  .labelStyle(.titleAndIcon)
                  .font(.body)
                  .textSelection(.enabled)
              }
            }
          }

          Divider()

          HStack {
            Button("导出这一条", systemImage: "square.and.arrow.up") {
              beginExport(archivedItem)
            }
            .accessibilityIdentifier("history.exportSelected")

            Spacer()

            Button("永久删除", systemImage: "trash", role: .destructive) {
              deletionTarget = archivedItem
            }
            .accessibilityIdentifier("history.delete")
          }
        }
        .padding(28)
      }
      .confirmationDialog(
        "永久删除“\(deletionTarget?.item.title ?? "")”？",
        isPresented: Binding(
          get: { deletionTarget != nil }, set: { if !$0 { deletionTarget = nil } }),
        titleVisibility: .visible,
        presenting: deletionTarget
      ) { target in
        Button("删除", role: .destructive) {
          model.removeArchivedItem(id: target.id)
        }
        .accessibilityIdentifier("history.confirmDelete")
        Button("取消", role: .cancel) {}
          .accessibilityIdentifier("history.cancelDelete")
      }
      .accessibilityIdentifier("history.detail")
    }
  }

  private var selectedArchivedItem: ArchivedFocusItem? {
    guard let selectedArchiveID else {
      return nil
    }
    return model.state.archivedItems.first { $0.id == selectedArchiveID }
  }

  private func historyButton(_ archivedItem: ArchivedFocusItem) -> some View {
    Button {
      selectedArchiveID = archivedItem.id
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(archivedItem.item.title)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(archivedItem.archivedAt.formatted(Self.archiveDate))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(8)
      .contentShape(Rectangle())
      .background(
        rowBackground(for: archivedItem)
      )
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .overlay(alignment: .leading) {
        if selectedArchiveID == archivedItem.id {
          Capsule()
            .fill(Color("AccentColor"))
            .frame(width: 3)
            .padding(.vertical, 6)
        }
      }
      .overlay {
        if focusedArchiveID == archivedItem.id {
          RoundedRectangle(cornerRadius: 6)
            .stroke(.primary.opacity(0.46), lineWidth: 1)
        }
      }
    }
    .buttonStyle(SidebarRowPressButtonStyle())
    .focused($focusedArchiveID, equals: archivedItem.id)
    .onHover { isHovered in
      hoveredArchiveID = isHovered ? archivedItem.id : nil
    }
    .accessibilityAddTraits(
      selectedArchiveID == archivedItem.id ? .isSelected : []
    )
    .accessibilityIdentifier("history.item.\(archivedItem.id.uuidString)")
    .accessibilityLabel(
      "\(archivedItem.item.title)，归档于 \(archivedItem.archivedAt.formatted(Self.archiveDate))"
    )
  }

  private func repairSelection() {
    if let deletionTarget,
      !model.state.archivedItems.contains(where: { $0.id == deletionTarget.id })
    {
      self.deletionTarget = nil
    }
    if let selectedArchiveID,
      model.state.archivedItems.contains(where: { $0.id == selectedArchiveID })
    {
      return
    }
    selectedArchiveID = model.state.archivedItems.first?.id
  }

  private func rowBackground(
    for archivedItem: ArchivedFocusItem
  ) -> Color {
    if selectedArchiveID == archivedItem.id {
      return Color("AccentColor").opacity(0.14)
    }
    if hoveredArchiveID == archivedItem.id {
      return Color.primary.opacity(0.055)
    }
    return .clear
  }

  private var transientMessageTransition: AnyTransition {
    .asymmetric(
      insertion: .opacity.animation(
        InteractionMotion.strongEaseOut(
          duration:
            reduceMotion
            ? InteractionMotion.reducedMotionDuration
            : InteractionMotion.stateChangeDuration
        )
      ),
      removal: .opacity.animation(
        InteractionMotion.strongEaseOut(
          duration: InteractionMotion.transientExitDuration
        )
      )
    )
  }

  private func beginCompleteExport() {
    beginExport(
      document: MarkdownDocument(
        text: MarkdownExporter().complete(state: model.state)
      ),
      filename: "Keep3-导出.md"
    )
  }

  private func beginExport(_ archivedItem: ArchivedFocusItem) {
    beginExport(
      document: MarkdownDocument(
        text: MarkdownExporter().archivedItem(archivedItem)
      ),
      filename: "\(safeFilename(archivedItem.item.title))-归档.md"
    )
  }

  private func beginExport(
    document: MarkdownDocument,
    filename: String
  ) {
    exportMessage = nil
    #if DEBUG
      if ProcessInfo.processInfo.environment[
        "KEEP3_UI_TEST_EXPORT_FAILURE"
      ] == true.description {
        handleExportResult(.failure(CocoaError(.fileWriteNoPermission)))
        return
      }
    #endif
    exportFilename = filename
    exportDocument = document
    isExporting = true
  }

  private func handleExportResult(_ result: Result<URL, any Error>) {
    exportDocument = nil
    exportMessage = MarkdownExportFeedback.message(for: result)
  }

  private func safeFilename(_ title: String) -> String {
    let forbidden = CharacterSet(charactersIn: "/:")
    let components = title.components(separatedBy: forbidden)
    let joined = components.joined(separator: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return joined.isEmpty ? "Keep3" : String(joined.prefix(48))
  }
}
