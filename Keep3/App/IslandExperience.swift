import AppIntents
import SwiftUI

extension Color {
  static let mistBlue = Color(.sRGB, red: 169 / 255, green: 187 / 255, blue: 209 / 255)
}

/// The macOS Focus filter supplies this selection. Nothing is inferred from
/// other applications or from private system preference files.
enum IslandFocusProfile: String, AppEnum, CaseIterable, Codable, Sendable, Identifiable {
  case other, work, reading, sleep, gaming, personal, fitness, driving, mindfulness, quiet,
    important

  static var typeDisplayRepresentation: TypeDisplayRepresentation { "专注类型" }
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
    [
      .other: "专注", .work: "工作", .reading: "阅读", .sleep: "睡眠", .gaming: "游戏",
      .personal: "个人", .fitness: "健身", .driving: "驾驶", .mindfulness: "正念",
      .quiet: "勿扰", .important: "减少打扰",
    ]
  }
  var id: String { rawValue }

  var title: String {
    switch self {
    case .other: "专注"
    case .work: "工作"
    case .reading: "阅读"
    case .sleep: "睡眠"
    case .gaming: "游戏"
    case .personal: "个人"
    case .fitness: "健身"
    case .driving: "驾驶"
    case .mindfulness: "正念"
    case .quiet: "勿扰"
    case .important: "减少打扰"
    }
  }

  var symbol: String {
    switch self {
    case .other, .quiet: "moon.fill"
    case .work: "briefcase.fill"
    case .reading: "book.fill"
    case .sleep: "bed.double.fill"
    case .gaming: "gamecontroller.fill"
    case .personal: "person.fill"
    case .fitness: "figure.run"
    case .driving: "car.fill"
    case .mindfulness: "figure.mind.and.body"
    case .important: "bell.badge.fill"
    }
  }

  var color: Color {
    switch self {
    case .other, .quiet: .indigo
    case .work, .driving: .cyan
    case .sleep, .mindfulness: .mistBlue
    case .reading, .important: .orange
    case .gaming, .personal: .purple
    case .fitness: .green
    }
  }
}

struct IslandFocusRule: Codable, Equatable, Sendable {
  var showsSymbol: Bool
  var battery: Bool
  var devices: Bool
  var volume: Bool
  var brightness: Bool
  var calendar: Bool
  var prioritizeFocus: Bool
}

struct IslandGauge: Codable, Sendable, Equatable {
  var style: IslandHUDStyle = .white
  var response: IslandHUDResponse = .fast
  var percentage = true
  var duration: Double = 1.5
}

enum IslandVolumeIcon: String, CaseIterable, Codable, Sendable {
  case output, speaker, decibels
}

enum IslandDeviceStyle: String, Codable, CaseIterable, Sendable {
  case turntable, symbol
}

enum IslandHeadphoneFinish: String, CaseIterable, Codable, Sendable, Identifiable {
  case automatic, silver, midnight, graphite, blue, azure, green, orange, rose, violet, sand
  var id: String { rawValue }
  var title: String {
    switch self {
    case .automatic: "跟随设备"
    case .silver: "银白"
    case .midnight: "午夜"
    case .graphite: "石墨"
    case .blue: "深蓝"
    case .azure: "天蓝"
    case .green: "苔绿"
    case .orange: "珊瑚"
    case .rose: "蔷薇"
    case .violet: "紫藤"
    case .sand: "星沙"
    }
  }

  var tint: Color {
    switch self {
    case .automatic, .silver: .white
    case .midnight: Color(red: 0.38, green: 0.45, blue: 0.59)
    case .graphite: Color(white: 0.61)
    case .blue: Color(red: 0.43, green: 0.61, blue: 0.89)
    case .azure: Color(red: 0.74, green: 0.91, blue: 1)
    case .green: Color(red: 0.65, green: 0.87, blue: 0.71)
    case .orange: Color(red: 1, green: 0.60, blue: 0.43)
    case .rose: Color(red: 1, green: 0.69, blue: 0.73)
    case .violet: Color(red: 0.77, green: 0.67, blue: 0.97)
    case .sand: Color(red: 1, green: 0.9, blue: 0.76)
    }
  }

  static func infer(_ name: String) -> Self {
    let names: [(Self, [String])] = [
      (.midnight, ["midnight", "午夜"]), (.graphite, ["space gray", "space grey", "深空灰", "石墨"]),
      (.azure, ["sky blue", "天蓝"]), (.blue, ["blue", "蓝色"]), (.green, ["green", "绿色", "苔绿"]),
      (.orange, ["orange", "橙色", "珊瑚"]), (.rose, ["pink", "粉色", "玫瑰"]),
      (.violet, ["purple", "紫色"]),
      (.sand, ["starlight", "星光"]),
    ]
    return names.first { _, match in
      match.contains { name.localizedCaseInsensitiveContains($0) }
    }?.0 ?? .silver
  }
}

enum IslandDeviceKind: String, CaseIterable, Codable, Sendable, Identifiable {
  case stem, bud, air, seal, sport, band, qc35ii, cushion, pod, mini, stereo, monitor, laptop
  var id: String { rawValue }
  var asset: String { self == .qc35ii ? "DeviceQC35II" : "Device" + rawValue.capitalized }
  var systemSymbol: String {
    switch self {
    case .stem, .bud, .air: "airpods"
    case .seal, .sport: "airpodspro"
    case .band: "airpodsmax"
    case .qc35ii, .cushion: "headphones"
    case .pod: "homepod.fill"
    case .mini: "homepodmini.fill"
    case .stereo: "hifispeaker.2.fill"
    case .monitor: "display"
    case .laptop: "laptopcomputer"
    }
  }
  var example: String {
    switch self {
    case .stem: "AirPods"
    case .bud: "AirPods 3"
    case .air: "AirPods 4"
    case .seal: "AirPods Pro 2"
    case .sport: "AirPods Pro 3"
    case .band: "AirPods Max"
    case .qc35ii: "Bose QC35 II"
    case .cushion: "无线耳机"
    case .pod: "HomePod"
    case .mini: "HomePod mini"
    case .stereo: "HomePod 立体声组合"
    case .monitor: "Studio Display"
    case .laptop: "MacBook Pro"
    }
  }

  static func detect(
    _ name: String, productID: UInt32? = nil, vendorID: UInt32? = nil,
    transport: IslandAudioRoute = .unknown
  ) -> Self {
    // Product IDs belong to the manufacturer. A user-supplied name can
    // change, and the same numeric ID can occur in another vendor's range.
    let bose = vendorID == 0x009E || vendorID == 0x05A7
    if bose, productID == 0x4020 { return .qc35ii }
    if vendorID == nil || vendorID == 0x004C || vendorID == 0x05AC,
      let productID, let known = bluetoothModels[productID]
    {
      return known
    }
    let label = name.lowercased().filter { $0.isLetter || $0.isNumber }
    if vendorID == nil || bose, productID == nil || productID == 0 || productID == 0x4020,
      [
        "boseqc35ii", "bosequietcomfort35ii", "qc35ii", "quietcomfort35ii",
        "boseqc35series2", "bosequietcomfort35series2",
      ].contains(label)
    {
      return .qc35ii
    }
    if label.contains("airpodsmax") { return .band }
    if label.contains("airpodspro") {
      return label.contains("pro3") || label.contains("pro第3") ? .sport : .seal
    }
    if label.contains("airpods") {
      if label.contains("pods4") || label.contains("pods第4") { return .air }
      if label.contains("pods3") || label.contains("pods第3") { return .bud }
      return .stem
    }
    if ["立体声", "组合", "stereo", "pair", "group"].contains(where: label.contains) { return .stereo }
    if label.contains("homepod") { return label.contains("mini") ? .mini : .pod }
    if label.contains("display") || label.contains("显示器") || transport == .display {
      return .monitor
    }
    if label.contains("macbook") || transport == .builtIn { return .laptop }
    if transport == .group || transport == .airPlay || label.contains("speaker")
      || label.contains("音箱")
    {
      return .stereo
    }
    return .cushion
  }

  private static let bluetoothModels: [UInt32: Self] = [
    0x2002: .stem, 0x200F: .stem, 0x2013: .bud, 0x2019: .air, 0x201B: .air,
    0x200E: .seal, 0x2014: .seal, 0x2024: .seal, 0x2027: .sport, 0x200A: .band, 0x201F: .band,
    0x202D: .band,
  ]
}

enum IslandAudioRoute: String, Equatable, Sendable {
  case unknown, builtIn, bluetooth, airPlay, display, usb, wired, group
}

extension IslandOptions {
  var volumeGauge: IslandGauge {
    get {
      IslandGauge(
        style: hudStyle, response: hudResponse, percentage: showPercentage, duration: hudDuration)
    }
    set {
      hudStyle = newValue.style
      hudResponse = newValue.response
      showPercentage = newValue.percentage
      hudDuration = newValue.duration
    }
  }

  func gauge(for notice: IslandNotice) -> IslandGauge {
    if case .brightness = notice, !linkAdjustments { return brightnessGauge }
    return volumeGauge
  }

  func rule(for profile: IslandFocusProfile) -> IslandFocusRule {
    if let rule = focusRules[profile.rawValue] { return rule }
    return IslandFocusRule(
      showsSymbol: focusInsteadOfWaveform, battery: profile != .work && allowBatteryDuringFocus,
      devices: profile != .work && allowDevicesDuringFocus,
      volume: profile != .work && allowAdjustmentsDuringFocus,
      brightness: profile != .work && allowAdjustmentsDuringFocus,
      calendar: allowCalendarDuringFocus || profile == .work,
      prioritizeFocus: profile == .work)
  }

  func resolved(for profile: IslandFocusProfile?) -> Self {
    guard let profile else { return self }
    let rules = rule(for: profile)
    var resolved = self
    resolved.focusInsteadOfWaveform = rules.showsSymbol
    resolved.allowBatteryDuringFocus = rules.battery
    resolved.allowDevicesDuringFocus = rules.devices
    resolved.allowAdjustmentsDuringFocus = rules.volume
    resolved.allowBrightnessDuringFocus = rules.brightness
    resolved.allowCalendarDuringFocus = rules.calendar
    if rules.prioritizeFocus {
      resolved.pinRestingChoice = true
      resolved.restingChoice = .priorities
    }
    return resolved
  }
}
