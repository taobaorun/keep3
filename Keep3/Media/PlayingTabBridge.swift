import AppKit
import SwiftUI

/// The opt-in browser companion accepts a single, time-limited user action.
/// The browser never sends its tab list or browsing data to the app.
enum PlayingTabBridge {
  static let bundleIdentifier = "com.google.Chrome"
  static let origin = "chrome-extension://pophniiflonilgklccegmdijkgfaggmh/"
  static let host = "dev.keep3.playing_tab"
  private static let request = Notification.Name("dev.keep3.playingTab.request")
  private static let stop = Notification.Name("dev.keep3.playingTab.stop")

  static func isCompanion(_ args: [String]) -> Bool {
    args.count >= 2 && args[1] == origin
  }

  static func frame(at date: Date) throws -> Data {
    let data = try JSONSerialization.data(withJSONObject: [
      "action": "revealAudible", "time": date.timeIntervalSince1970 * 1000,
    ])
    var length = UInt32(data.count)
    var result = withUnsafeBytes(of: &length) { Data($0) }
    result.append(data)
    return result
  }

  static func reveal() {
    DistributedNotificationCenter.default().postNotificationName(
      request, object: String(ProcessInfo.processInfo.processIdentifier),
      userInfo: ["time": Date().timeIntervalSince1970], deliverImmediately: true)
  }

  static func disconnect() {
    DistributedNotificationCenter.default().postNotificationName(
      stop, object: nil, userInfo: nil, deliverImmediately: true)
  }

  @MainActor
  static func serve() {
    // No SwiftUI scenes, document, login item, or media service in this process.
    let center = DistributedNotificationCenter.default()
    let action = center.addObserver(forName: request, object: nil, queue: .main) { note in
      guard let time = note.userInfo?["time"] as? Double,
        abs(Date().timeIntervalSince1970 - time) < 0.8,
        let sender = note.object as? String, let pid = Int32(sender),
        let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
        app.bundleIdentifier == Bundle.main.bundleIdentifier,
        app.executableURL == Bundle.main.executableURL,
        let packet = try? frame(at: Date(timeIntervalSince1970: time))
      else { return }
      try? FileHandle.standardOutput.write(contentsOf: packet)
    }
    let close = center.addObserver(forName: stop, object: nil, queue: .main) { _ in exit(0) }
    FileHandle.standardInput.readabilityHandler = { stream in
      // The extension is a one-way client. Finish on EOF or unsolicited data.
      _ = try? stream.read(upToCount: 1)
      exit(0)
    }
    withExtendedLifetime((action, close)) { RunLoop.main.run() }
  }
}

struct PlayingTabRegistration {
  let support: URL
  let executable: URL
  let resources: URL
  var manifest: URL {
    support.appendingPathComponent(
      "Google/Chrome/NativeMessagingHosts/" + PlayingTabBridge.host + ".json")
  }
  var folder: URL {
    support.appendingPathComponent("Keep3 Extensions/Playing Tab", isDirectory: true)
  }

  static var local: Self? {
    guard
      let directory = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
      ).first,
      let executable = Bundle.main.executableURL,
      let resources = Bundle.main.resourceURL?.appendingPathComponent("PlayingTab")
    else { return nil }
    return Self(support: directory, executable: executable, resources: resources)
  }

  private var metadata: [String: Any] {
    [
      "name": PlayingTabBridge.host, "description": "Keep3 playing tab",
      "type": "stdio", "path": executable.path, "allowed_origins": [PlayingTabBridge.origin],
    ]
  }

  private var ownedManifest: [String: Any]? {
    guard let data = try? Data(contentsOf: manifest),
      let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      info["allowed_origins"] as? [String] == [PlayingTabBridge.origin],
      info["name"] as? String == PlayingTabBridge.host,
      info["type"] as? String == "stdio"
    else { return nil }
    return info
  }

  var registered: Bool { ownedManifest?["path"] as? String == executable.path }

  // A missing registration is an opt-out. Never take the connection from
  // another installed copy, or silently install or replace extension scripts.
  @discardableResult
  func repairMovedConnection() throws -> Bool {
    let fm = FileManager.default
    guard var info = ownedManifest, let old = info["path"] as? String,
      old != executable.path, old.hasPrefix("/"),
      old.hasSuffix(".app/Contents/MacOS/Keep3"),
      !fm.fileExists(atPath: old),
      !executable.pathComponents.contains("AppTranslocation"),
      fm.isExecutableFile(atPath: executable.path),
      fm.fileExists(atPath: folder.appendingPathComponent("manifest.json").path),
      fm.fileExists(atPath: folder.appendingPathComponent("worker.js").path),
      try manifest.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { return false }
    info["path"] = executable.path
    try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
      .write(to: manifest, options: .atomic)
    return true
  }

  func restoreIfMoved() {
    if (try? repairMovedConnection()) == true { PlayingTabBridge.disconnect() }
  }

  func install() throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: manifest.path) && ownedManifest == nil {
      throw CocoaError(.fileWriteFileExists)
    }
    let files = try ["manifest.json", "worker.js"].map { name in
      (name, try Data(contentsOf: resources.appendingPathComponent(name)))
    }
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, data) in files {
      try data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
    try fm.createDirectory(
      at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
      .write(to: manifest, options: .atomic)
  }

  func remove() throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: manifest.path) {
      guard ownedManifest != nil else { throw CocoaError(.fileWriteNoPermission) }
      try fm.removeItem(at: manifest)
    }
    for file in ["manifest.json", "worker.js"] {
      let local = folder.appendingPathComponent(file)
      if fm.contentsEqual(atPath: local.path, andPath: resources.appendingPathComponent(file).path)
      {
        try fm.removeItem(at: local)
      }
    }
    if (try? fm.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
      try? fm.removeItem(at: folder)
    }
  }
}

struct PlayingTabCompanionView: View {
  @State private var installed = false
  @State private var error: String?
  @State private var showInstructions = false
  var body: some View {
    if let companion = PlayingTabRegistration.local {
      DisclosureGroup("Chrome 有声标签扩展", isExpanded: $showInstructions) {
        VStack(alignment: .leading, spacing: 9) {
          Text("可选。准备扩展会在你的应用支持目录创建扩展文件和本机通信配置，需要你在浏览器中手动加载。只在有一个普通标签正在发声时定位，多个标签时回到浏览器。")
            .islandHint
          if installed {
            Text("在 Chrome 的扩展程序页开启开发者模式，选择「加载已解压的扩展程序」，选中 Finder 里的 Playing Tab 文件夹。只在一个个人资料中启用。")
              .islandHint
          }
          HStack {
            Button(installed ? "刷新并显示扩展文件" : "准备扩展并在 Finder 中显示") {
              do {
                try companion.install()
                installed = companion.registered
                NSWorkspace.shared.activateFileViewerSelecting([companion.folder])
                error = nil
              } catch { self.error = error.localizedDescription }
            }
            if installed {
              Button("移除本机连接") {
                do {
                  try companion.remove()
                  PlayingTabBridge.disconnect()
                  installed = false
                  error = nil
                } catch { self.error = error.localizedDescription }
              }
            }
          }
          if let error { Text(error).islandHint }
          if installed { Text("本机连接已准备。要完全卸载，请同时移除浏览器中的扩展。").islandHint }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
      }.onChange(of: showInstructions) { _, open in if open { installed = companion.registered } }
    }
  }
}
