import SwiftUI

enum Activity: String, CaseIterable {
  case priorities = "三件重点"
  case player = "正在播放"
  case calendar = "日历"

  var tip: String {
    switch self {
    case .priorities: "点左侧编号切换重点，点岛中央查看三件事。"
    case .player: "点右侧波形暂停或继续，点岛中央展开播放器。仅模拟播放。"
    case .calendar: "点右侧模拟加入或离开会议，点岛中央查看日程。"
    }
  }
}

struct SampleSession {
  static let titles = ["完成产品设计", "确认发布计划", "整理访谈记录"]
  static let songs = ["海边落日", "穿过松林", "山巅来信"]
  var activity: Activity = .priorities
  var priority = 0
  var song = 0
  var isPlaying = true
  var joined = false

  mutating func nextPriority() { priority = (priority + 1) % Self.titles.count }
  mutating func skip(_ direction: Int) {
    song = (song + direction + Self.songs.count) % Self.songs.count
    isPlaying = true
  }
}

private struct Album: View {
  let selection: Int
  let side: CGFloat
  private static let covers = ["Coast", "Forest", "Summit"].map {
    Bundle.main.url(forResource: $0, withExtension: "svg").flatMap(NSImage.init(contentsOf:))
  }

  var body: some View {
    Group {
      if let cover = Self.covers[selection] {
        Image(nsImage: cover).resizable().scaledToFill()
      } else {
        ZStack {
          LinearGradient(
            colors: [.pink, .orange], startPoint: .bottomLeading, endPoint: .topTrailing)
          Image(systemName: "music.note")
        }
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: side * 0.2, style: .continuous))
  }
}

private struct Waveform: View {
  let playing: Bool
  let song: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if playing {
      TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
        let t = reduceMotion ? 0.0 : context.date.timeIntervalSinceReferenceDate * 5
        HStack(spacing: 2) {
          ForEach(0..<7) { i in
            let phase = Double(i) * 1.13
            let level = 0.5 + 0.28 * sin(t + phase) + 0.22 * cos(t * 2.1 - phase)
            Capsule().frame(width: 2.5, height: 4 + level * (16 - abs(Double(i - 3)) * 3))
          }
        }
      }
      .foregroundStyle([Color(red: 1, green: 0.66, blue: 0.47), .mint, .cyan][song])
    } else {
      Image(systemName: "play.fill").font(.system(size: 13))
    }
  }
}

// The header stays anchored as the drawer opens below it.
struct ActivityHeader: View {
  @Binding var session: SampleSession
  let toggleDetails: () -> Void

  var body: some View {
    let wing =
      (PreviewGeometry.compactWidth(session.activity) - PreviewGeometry.notchWidth) / 2 - 16
    HStack(spacing: 0) {
      Group {
        switch session.activity {
        case .priorities:
          Button {
            session.nextPriority()
          } label: {
            HStack(spacing: 5) {
              Circle().fill(.mint).frame(width: 6, height: 6)
              Text("0\(session.priority + 1)").font(.custom("Georgia-Italic", size: 16))
            }
            .frame(width: wing, height: 32).contentShape(Rectangle())
          }
          .accessibilityLabel("切换到下一件重点")
        case .player:
          Button(action: toggleDetails) {
            Album(selection: session.song, side: 22)
              .frame(width: wing, height: 32).contentShape(Rectangle())
          }.accessibilityLabel("查看播放器")
        case .calendar:
          Button(action: toggleDetails) {
            HStack(spacing: 4) {
              Image(systemName: "calendar").foregroundStyle(.orange)
              Text("14:30").monospacedDigit()
            }
            .frame(width: wing, height: 32).contentShape(Rectangle())
          }.accessibilityLabel("查看日程")
        }
      }
      Button(action: toggleDetails) {
        Color.clear.frame(width: PreviewGeometry.notchWidth, height: 32).contentShape(Rectangle())
      }
      .accessibilityLabel("切换\(session.activity.rawValue)详情")
      Group {
        switch session.activity {
        case .priorities:
          Button(action: toggleDetails) {
            Text(SampleSession.titles[session.priority])
              .lineLimit(1).frame(width: wing, height: 32).contentShape(Rectangle())
          }
        case .player:
          Button {
            session.isPlaying.toggle()
          } label: {
            Waveform(playing: session.isPlaying, song: session.song)
              .frame(width: wing, height: 32).contentShape(Rectangle())
          }.accessibilityLabel(session.isPlaying ? "暂停" : "继续播放")
        case .calendar:
          Button {
            session.joined.toggle()
          } label: {
            HStack(spacing: 3) {
              Image(systemName: session.joined ? "checkmark" : "video.fill")
              Text(session.joined ? "已加入" : "加入会议")
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(session.joined ? .mint : .cyan)
            .frame(width: wing, height: 32).contentShape(Rectangle())
          }
          .accessibilityLabel(session.joined ? "模拟离开会议" : "模拟加入会议")
        }
      }
    }
    .buttonStyle(.plain)
    .font(.system(size: 12, weight: .medium))
    .foregroundStyle(.white)
  }
}

struct ActivityDetails: View {
  @Binding var session: SampleSession
  let dismiss: () -> Void

  var body: some View {
    Group {
      switch session.activity {
      case .priorities:
        VStack(spacing: 2) {
          ForEach(SampleSession.titles.indices, id: \.self) { i in
            Button {
              session.priority = i
              dismiss()
            } label: {
              HStack(spacing: 12) {
                Text("0\(i+1)").font(.custom("Georgia-Italic", size: 16)).foregroundStyle(
                  .secondary)
                Text(SampleSession.titles[i])
                Spacer()
                if i == session.priority { Image(systemName: "checkmark").foregroundStyle(.mint) }
              }
              .padding(.horizontal, 13).frame(height: 33)
              .background(
                .white.opacity(i == session.priority ? 0.12 : 0),
                in: RoundedRectangle(cornerRadius: 10)
              )
              .contentShape(Rectangle())
            }
          }
        }
      case .player:
        HStack(spacing: 20) {
          Album(selection: session.song, side: 84)
          VStack(alignment: .leading, spacing: 6) {
            Text(SampleSession.songs[session.song]).font(.headline)
            Text("Keep3  ·  模拟播放").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 22) {
              Button("上一首", systemImage: "backward.fill") { session.skip(-1) }
              Button(
                session.isPlaying ? "暂停" : "播放",
                systemImage: session.isPlaying ? "pause.fill" : "play.fill"
              ) {
                session.isPlaying.toggle()
              }
              Button("下一首", systemImage: "forward.fill") { session.skip(1) }
            }.labelStyle(.iconOnly).font(.system(size: 18)).padding(.top, 5)
          }
          Spacer()
        }
      case .calendar:
        HStack(spacing: 14) {
          Capsule().fill(.orange).frame(width: 3, height: 46)
          VStack(alignment: .leading, spacing: 5) {
            Text("产品设计评审").font(.headline)
            Text("今天  14:30 – 15:00").monospacedDigit().foregroundStyle(.secondary)
          }
          Spacer()
          Button(session.joined ? "离开会议" : "加入会议") { session.joined.toggle() }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.white.opacity(0.14), in: Capsule())
        }
      }
    }
    .frame(width: PreviewGeometry.contentWidth)
    .foregroundStyle(.white)
    .buttonStyle(.plain)
    .environment(\.colorScheme, .dark)
  }
}
