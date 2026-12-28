import ApplicationServices
import SwiftUI

struct MediaSettingsView: View {
  @ObservedObject var preferences: MediaPreferences
  let display: DisplayDescriptor?
  @State private var canUsePauseMenu = AXIsProcessTrusted()

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      MediaSettingsPreview(preferences: preferences, display: display)
      behaviorSection
      appearanceSection
      sourceSection
    }
  }

  private var behaviorSection: some View {
    GroupBox("播放") {
      VStack(alignment: .leading, spacing: 12) {
        Toggle(
          "在屏幕顶部显示播放器",
          isOn: binding(
            get: { preferences.isMediaFirstEnabled },
            set: preferences.setMediaFirstEnabled
          )
        )
        .accessibilityIdentifier("settings.media.enabled")

        VStack(alignment: .leading, spacing: 4) {
          Toggle(
            "其他应用播放音频或通话时自动暂停",
            isOn: binding(
              get: { preferences.pausesForOtherAudio },
              set: preferences.setPausesForOtherAudio)
          )
          .accessibilityIdentifier("settings.media.pauseForOtherAudio")
          if preferences.pausesForOtherAudio {
            Text("暂停后需手动继续。若系统无法单独控制原播放器，允许辅助功能后，Keep3 还可尝试点按它的“暂停”菜单项。")
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .disabled(!preferences.isMediaFirstEnabled)
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
          canUsePauseMenu = AXIsProcessTrusted()
        }

        Picker(
          "暂停后保留播放器",
          selection: binding(get: { preferences.pauseTimeout }, set: preferences.setPauseTimeout)
        ) {
          ForEach(MediaPauseTimeout.allCases, id: \.self) { value in
            Text(value.label).tag(value)
          }
        }
        .accessibilityIdentifier("settings.media.pauseTimeout")
        if preferences.pauseTimeout != .never {
          Text("自动出现的播放器闲置后会让出顶部位置。仍可手动切回，继续播放。手动选择或固定的播放器保持显示。")
            .font(.caption).foregroundStyle(.secondary)
        }

        Toggle(
          "切歌时显示歌曲信息",
          isOn: binding(
            get: { preferences.isQuickPeekEnabled },
            set: preferences.setQuickPeekEnabled
          )
        )
        .accessibilityIdentifier("settings.media.quickPeek")

        if preferences.isQuickPeekEnabled {
          HStack {
            Text("停留时长")
            Slider(
              value: binding(
                get: { preferences.quickPeekDuration },
                set: preferences.setQuickPeekDuration
              ),
              in: MediaPreferences.quickPeekDurationRange,
              step: 0.5
            )
            Text(
              preferences.quickPeekDuration.formatted(
                .number.precision(.fractionLength(1))
              ) + " 秒"
            )
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 52, alignment: .trailing)
          }
          .accessibilityIdentifier("settings.media.quickPeekDuration")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var appearanceSection: some View {
    GroupBox("外观与控制") {
      VStack(alignment: .leading, spacing: 12) {
        Picker(
          "封面处理",
          selection: binding(
            get: { preferences.artworkTreatment },
            set: preferences.setArtworkTreatment
          )
        ) {
          Text("原色").tag(MediaArtworkTreatment.artwork)
          Text("单色").tag(MediaArtworkTreatment.monochrome)
          Text("渐变").tag(MediaArtworkTreatment.gradient)
        }

        Toggle(
          "显示动态波形",
          isOn: binding(
            get: { preferences.showsWaveform },
            set: preferences.setShowsWaveform
          )
        )

        Toggle(
          "切歌时柔和虚化封面",
          isOn: binding(
            get: { preferences.usesSoftArtworkTransition },
            set: preferences.setUsesSoftArtworkTransition
          )
        )

        Toggle(
          "自动滚动过长的标题和艺人名",
          isOn: binding(
            get: { preferences.scrollsLongTitles }, set: preferences.setScrollsLongTitles)
        )
        .accessibilityIdentifier("settings.media.scrollsLongTitles")

        Toggle(
          "显示媒体标题附加信息",
          isOn: binding(
            get: { preferences.showsMediaTitleExtras },
            set: preferences.setShowsMediaTitleExtras
          )
        )

        Picker(
          "辅助按钮",
          selection: binding(
            get: { preferences.secondaryAction },
            set: preferences.setSecondaryAction
          )
        ) {
          Text("自动隐藏").tag(MediaSecondaryAction.none)
          Text("收藏（喜欢）").tag(MediaSecondaryAction.favorite)
          Text("随机播放").tag(MediaSecondaryAction.shuffle)
          Text("循环模式").tag(MediaSecondaryAction.repeatMode)
          Text("单曲循环").tag(MediaSecondaryAction.repeatOne)
          Text("复制来源链接").tag(MediaSecondaryAction.copySource)
        }

        if let hint = secondaryActionHint {
          Text(hint)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        if display.flatMap({ DisplayGeometry(descriptor: $0).focusWidthRange }) == nil {
          HStack {
            Text("背景不透明度")
            Slider(
              value: binding(
                get: { preferences.backgroundOpacity },
                set: preferences.setBackgroundOpacity
              ),
              in: MediaPreferences.backgroundOpacityRange
            )
            Text("\(Int(preferences.backgroundOpacity * 100))%")
              .monospacedDigit()
              .foregroundStyle(.secondary)
              .frame(width: 42, alignment: .trailing)
          }
        }
      }
    }
  }

  private var sourceSection: some View {
    GroupBox("播放器") {
      VStack(alignment: .leading, spacing: 10) {
        Picker(
          "播放来源",
          selection: binding(
            get: { preferences.playbackSource }, set: preferences.setPlaybackSource)
        ) {
          Text("自动").tag(MediaPlaybackSource.automatic)
          Text("跟随系统").tag(MediaPlaybackSource.system)
          Text("音乐").tag(MediaPlaybackSource.music)
          Text("Spotify").tag(MediaPlaybackSource.spotify)
        }
        .accessibilityIdentifier("settings.media.source")
        Text(sourceDescription).font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Text("指针停在展开的播放器上时，按空格播放或暂停。移开后空格恢复正常输入。")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !canUsePauseMenu && preferences.isMediaFirstEnabled
          && (preferences.playbackSource == .automatic || preferences.pausesForOtherAudio)
        {
          Button("设置辅助功能权限…") {
            if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            {
              SystemSettingsPane.accessibility.open()
            }
          }
          .buttonStyle(.link)
          .accessibilityIdentifier("settings.media.pauseAccessibility")
        }
        Text("仅在播放器提供相应信息时显示倍速、跳转和音质标记。直播不显示进度条。")
          .font(.caption).foregroundStyle(.secondary)

        Toggle(
          "播放器在最前方时隐藏顶部播放控制",
          isOn: binding(
            get: { preferences.hidesFrontmostSource },
            set: preferences.setHidesFrontmostSource
          )
        )

        if !preferences.suppressedBundleIdentifiers.isEmpty {
          Divider()
          Text("已隐藏的播放器")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          ForEach(
            preferences.suppressedBundleIdentifiers.sorted(),
            id: \.self
          ) { identifier in
            HStack {
              Text(identifier)
                .font(.caption.monospaced())
                .lineLimit(1)
              Spacer()
              Button("恢复显示") {
                preferences.setSuppressed(
                  identifier,
                  isSuppressed: false
                )
              }
              .buttonStyle(.link)
            }
          }
        }

        Divider()
        Toggle(
          "点击封面时定位浏览器播放标签页",
          isOn: binding(
            get: { preferences.focusesBrowserPlaybackTab },
            set: preferences.setFocusesBrowserPlaybackTab)
        )
        .disabled(preferences.playbackSource.bundleIdentifier != nil)
        .accessibilityIdentifier("settings.media.browserPlaybackTab")
        Text(
          "支持 Safari、Safari 技术预览版、Microsoft Edge、Brave 和 Vivaldi。点击封面时才请求“自动化”权限，在本机临时比对标签标题，不读取网页内容或保存标题。未授权或没有唯一匹配时，只切回浏览器。"
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if preferences.focusesBrowserPlaybackTab { PlayingTabCompanionView() }
        Label("切换卡片不会更改 Mac 媒体键的控制对象。", systemImage: "keyboard")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var sourceDescription: String {
    if let source = preferences.playbackSource.bundleIdentifier,
      preferences.suppressedBundleIdentifiers.contains(source)
    {
      return "这个播放器已隐藏，可在下方恢复显示。"
    }
    switch preferences.playbackSource {
    case .automatic: return "展开后下扫或按鼠标中键逐个查看播放器。点播放切换到该来源，收起时跟随 Mac 的“正在播放”。"
    case .system: return "只显示系统“正在播放”的来源。系统没有活动来源时隐藏播放器。"
    case .music: return "只控制“音乐”。应用未运行或未提供播放控制时隐藏播放器。"
    case .spotify: return "只控制 Spotify。应用未运行或未提供播放控制时隐藏播放器。"
    }
  }

  private var secondaryActionHint: String? {
    switch preferences.secondaryAction {
    case .none:
      nil
    case .favorite:
      "点按爱心可喜欢当前曲目或取消喜欢。是否加入资料库由播放器决定。来源未提供“喜欢”命令、状态或曲目标识时，按钮会隐藏。"
    case .repeatOne:
      "点按可开启或关闭单曲循环。来源仅支持轮换循环模式，或未提供当前模式、曲目标识时，按钮会隐藏。"
    case .copySource:
      "仅在播放器提供可分享的公开 HTTPS 链接时显示。"
    case .shuffle, .repeatMode:
      "仅在播放器支持时显示。"
    }
  }

  private func binding<Value: Sendable>(
    get: @escaping @MainActor @Sendable () -> Value,
    set: @escaping @MainActor @Sendable (Value) -> Void
  ) -> Binding<Value> {
    Binding(get: get, set: set)
  }
}

private struct MediaSettingsPreview: View {
  let preferences: MediaPreferences
  let display: DisplayDescriptor?

  private var payload: MediaSurfacePayload {
    let source = preferences.playbackSource
    let previewName = source == .music ? "音乐" : source == .spotify ? "Spotify" : "播放器"
    let session = MediaSession.normalize(
      .init(
        sessionID: "media-settings-preview",
        sourceBundleIdentifier: source.bundleIdentifier,
        title: "夏夜晚风",
        artist: "Keep3 Radio",
        applicationName: previewName,
        duration: 238,
        progress: 72,
        capabilities: MediaCapability.allCases.map(\.rawValue)
      )
    )
    return MediaSurfacePayload(
      sessionID: "media-settings-preview",
      contentRevision: preferences.usesSoftArtworkTransition ? 2 : 1,
      isExpanded: false,
      areControlsEnabled: true,
      session: session,
      playbackState: .playing,
      capabilityRevision: 1,
      appearance: preferences.appearance
    )
  }

  var body: some View {
    return SurfacePreviewFrame(display: display, metrics: .media) { style, size in
      MediaSurfaceView(
        payload: payload, presentationStyle: style, surfaceSize: size,
        onAction: { _ in }, onActivateSurface: {}, onRequestKeyboardNavigation: {},
        onSurfaceNavigation: { _ in }
      )
    }
    .accessibilityLabel("正在播放的外观预览")
    .accessibilityIdentifier("settings.media.preview.surface")
  }
}
