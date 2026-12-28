import Darwin
import Foundation

// Own the library for exactly as long as the resolved function pointers are in use.
private final class MediaRemoteFramework {
  private static let frameworkPath =
    "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"

  private let handle: UnsafeMutableRawPointer

  init?() {
    guard let handle = dlopen(Self.frameworkPath, RTLD_LAZY | RTLD_LOCAL) else { return nil }
    self.handle = handle
  }

  deinit { dlclose(handle) }

  func lookup(_ name: String) -> UnsafeMutableRawPointer? {
    dlsym(handle, name)
  }

  private enum LoadError: Error {
    case missing(MediaRemoteSymbolResolver.Required)
  }

  func required<Function>(_ symbol: MediaRemoteSymbolResolver.Required) throws -> Function {
    guard let function: Function = optional(symbol.rawValue) else {
      throw LoadError.missing(symbol)
    }
    return function
  }

  func optional<Function>(_ name: String) -> Function? {
    guard let pointer = lookup(name) else { return nil }
    return unsafeBitCast(pointer, to: Function.self)
  }
}

final class MediaRemoteRuntime {
  private typealias CreateClientFunction =
    @convention(c) (Int32, CFString) -> Unmanaged<AnyObject>?
  private typealias SendCommandFunction =
    @convention(c) (Int32, AnyObject?) -> UInt8
  private typealias ClientCommandCompletion =
    @convention(block) (UInt8) -> Void
  private typealias SendCommandToClientFunction =
    @convention(c) (
      Int32,
      AnyObject?,
      AnyObject,
      AnyObject,
      AnyObject?,
      DispatchQueue,
      ClientCommandCompletion
    ) -> Void
  private typealias OverrideApplicationFunction = @convention(c) (CFString?) -> Int32
  private typealias SetElapsedTimeFunction =
    @convention(c) (Double) -> Void
  private typealias RegisterFunction =
    @convention(c) (DispatchQueue) -> Void
  private typealias UnregisterFunction =
    @convention(c) () -> Void
  private typealias InformationCompletion =
    @convention(block) (CFDictionary?) -> Void
  private typealias InformationFunction =
    @convention(c) (DispatchQueue, InformationCompletion) -> Void
  private typealias ClientCompletion =
    @convention(block) (AnyObject?) -> Void
  private typealias ClientsCompletion =
    @convention(block) (NSArray?) -> Void
  private typealias ClientFunction =
    @convention(c) (DispatchQueue, ClientCompletion) -> Void
  private typealias ClientsFunction =
    @convention(c) (DispatchQueue, ClientsCompletion) -> Void
  private typealias LocalOriginFunction =
    @convention(c) () -> Unmanaged<AnyObject>?
  private typealias InformationForClientFunction =
    @convention(c) (
      AnyObject,
      AnyObject,
      Int32,
      DispatchQueue,
      InformationCompletion
    ) -> Void
  private typealias PlayerCompletion =
    @convention(block) (AnyObject?) -> Void
  private typealias PlayerForClientFunction =
    @convention(c) (
      AnyObject,
      AnyObject,
      DispatchQueue,
      PlayerCompletion
    ) -> Void
  private typealias PlayerPathCreateFunction =
    @convention(c) (
      AnyObject,
      AnyObject,
      AnyObject
    ) -> Unmanaged<AnyObject>?
  private typealias InformationForPlayerFunction =
    @convention(c) (
      AnyObject,
      UInt8,
      DispatchQueue,
      InformationCompletion
    ) -> Void
  private typealias CommandsCompletion =
    @convention(block) (NSArray?) -> Void
  private typealias CommandsForClientFunction =
    @convention(c) (
      AnyObject,
      AnyObject,
      DispatchQueue,
      CommandsCompletion
    ) -> Void
  private typealias CommandsForPlayerFunction =
    @convention(c) (
      AnyObject,
      DispatchQueue,
      CommandsCompletion
    ) -> Void
  private typealias CreatePlaybackQueueRequestFunction =
    @convention(c) () -> Unmanaged<AnyObject>?
  private typealias SetPlaybackQueueRequestFlagFunction =
    @convention(c) (AnyObject, UInt8) -> Void
  private typealias PlaybackQueueCompletion =
    @convention(block) (AnyObject?, CFError?) -> Void
  private typealias RequestPlaybackQueueFunction =
    @convention(c) (
      AnyObject,
      AnyObject,
      DispatchQueue,
      PlaybackQueueCompletion
    ) -> Void
  private typealias ContentItemAtOffsetFunction =
    @convention(c) (AnyObject, Int) -> Unmanaged<AnyObject>?
  private typealias ContentItemArtworkDataFunction =
    @convention(c) (AnyObject) -> Unmanaged<CFData>?
  private typealias ContentItemArtworkMIMETypeFunction =
    @convention(c) (AnyObject) -> Unmanaged<CFString>?
  private typealias ClientIdentifierFunction =
    @convention(c) (UnsafeRawPointer?) -> Unmanaged<CFString>?
  private typealias ClientPIDFunction = @convention(c) (AnyObject) -> Int32
  private typealias PlaybackStateCompletion = @convention(block) (UInt32) -> Void
  private typealias PlaybackStateForClientFunction =
    @convention(c) (AnyObject, AnyObject, DispatchQueue, PlaybackStateCompletion) -> Void
  private typealias PlayingCompletion = @convention(block) (UInt8) -> Void
  private typealias PlayingFunction =
    @convention(c) (DispatchQueue, PlayingCompletion) -> Void
  private typealias PIDCompletion = @convention(block) (Int32) -> Void
  private typealias PIDFunction =
    @convention(c) (DispatchQueue, PIDCompletion) -> Void

  private let framework: MediaRemoteFramework
  private let createClientFunction: CreateClientFunction
  private let sendCommandFunction: SendCommandFunction
  private let sendCommandToClientFunction: SendCommandToClientFunction
  private let registerFunction: RegisterFunction
  private let unregisterFunction: UnregisterFunction
  private let informationFunction: InformationFunction
  private let clientFunction: ClientFunction
  private let clientsFunction: ClientsFunction
  private let localOriginFunction: LocalOriginFunction
  private let informationForClientFunction: InformationForClientFunction
  private let playerForClientFunction: PlayerForClientFunction
  private let playerPathCreateFunction: PlayerPathCreateFunction
  private let informationForPlayerFunction: InformationForPlayerFunction
  private let commandsForClientFunction: CommandsForClientFunction
  private let commandsForPlayerFunction: CommandsForPlayerFunction
  private let createPlaybackQueueRequestFunction: CreatePlaybackQueueRequestFunction
  private let setPlaybackQueueRequestIncludeArtworkFunction: SetPlaybackQueueRequestFlagFunction
  private let setPlaybackQueueRequestReturnAssetsFunction: SetPlaybackQueueRequestFlagFunction
  private let requestPlaybackQueueFunction: RequestPlaybackQueueFunction
  private let contentItemAtOffsetFunction: ContentItemAtOffsetFunction
  private let contentItemArtworkDataFunction: ContentItemArtworkDataFunction
  private let contentItemArtworkMIMETypeFunction: ContentItemArtworkMIMETypeFunction
  private let clientBundleIdentifierFunction: ClientIdentifierFunction
  private let clientParentBundleIdentifierFunction: ClientIdentifierFunction
  private let clientPIDFunction: ClientPIDFunction?
  private let playbackStateForClient: PlaybackStateForClientFunction?
  private let playingFunction: PlayingFunction
  private let pidFunction: PIDFunction
  private let overrideApplication: OverrideApplicationFunction?
  private let setElapsedTimeFunction: SetElapsedTimeFunction?
  private let supportedCommands: SupportedCommandsRuntime

  static func compatibilityReport() -> MediaCompatibilityReport {
    guard let framework = MediaRemoteFramework() else {
      return .init(
        status: .unavailable,
        missingMandatorySymbols: MediaRemoteSymbolResolver.mandatorySymbols,
        missingOptionalSymbols: [],
        optionalCapabilities: []
      )
    }
    return MediaRemoteSymbolResolver.resolve(using: framework.lookup)
  }

  init?() {
    guard let framework = MediaRemoteFramework() else { return nil }
    self.framework = framework
    do {
      createClientFunction = try framework.required(.createClient)
      sendCommandFunction = try framework.required(.sendCommand)
      sendCommandToClientFunction = try framework.required(.sendCommandToClient)
      registerFunction = try framework.required(.register)
      unregisterFunction = try framework.required(.unregister)
      informationFunction = try framework.required(.information)
      clientFunction = try framework.required(.client)
      clientsFunction = try framework.required(.clients)
      localOriginFunction = try framework.required(.localOrigin)
      informationForClientFunction = try framework.required(.informationForClient)
      playerForClientFunction = try framework.required(.playerForClient)
      playerPathCreateFunction = try framework.required(.playerPathCreate)
      informationForPlayerFunction = try framework.required(.informationForPlayer)
      commandsForClientFunction = try framework.required(.commandsForClient)
      commandsForPlayerFunction = try framework.required(.commandsForPlayer)
      createPlaybackQueueRequestFunction = try framework.required(.createPlaybackQueueRequest)
      setPlaybackQueueRequestIncludeArtworkFunction = try framework.required(
        .setPlaybackQueueRequestIncludeArtwork)
      setPlaybackQueueRequestReturnAssetsFunction = try framework.required(
        .setPlaybackQueueRequestReturnAssets)
      requestPlaybackQueueFunction = try framework.required(.requestPlaybackQueue)
      contentItemAtOffsetFunction = try framework.required(.contentItemAtOffset)
      contentItemArtworkDataFunction = try framework.required(.contentItemArtworkData)
      contentItemArtworkMIMETypeFunction = try framework.required(.contentItemArtworkMIMEType)
      clientBundleIdentifierFunction = try framework.required(.clientBundleIdentifier)
      clientParentBundleIdentifierFunction = try framework.required(.clientParentBundleIdentifier)
      playingFunction = try framework.required(.playing)
      pidFunction = try framework.required(.pid)
      supportedCommands = try SupportedCommandsRuntime(framework: framework)
    } catch {
      return nil
    }
    overrideApplication = framework.optional("MRMediaRemoteSetOverriddenNowPlayingApplication")
    setElapsedTimeFunction = framework.optional(MediaRemoteSymbolResolver.elapsedTimeSymbol)
    playbackStateForClient = framework.optional("MRMediaRemoteGetPlaybackStateForClient")
    clientPIDFunction = framework.optional("MRNowPlayingClientGetProcessIdentifier")
  }

  func registerNotifications(on queue: DispatchQueue) {
    registerFunction(queue)
  }

  func unregisterNotifications() {
    unregisterFunction()
  }

  func createClient(
    processIdentifier: Int32,
    bundleIdentifier: String
  ) -> AnyObject? {
    createClientFunction(
      processIdentifier,
      bundleIdentifier as CFString
    )?.takeRetainedValue()
  }

  func getNowPlayingInfo(
    on queue: DispatchQueue,
    completion: @escaping (NSDictionary?) -> Void
  ) {
    let block: InformationCompletion = { information in
      completion(information as NSDictionary?)
    }
    informationFunction(queue, block)
  }

  func getNowPlayingClient(
    on queue: DispatchQueue,
    completion: @escaping (AnyObject?) -> Void
  ) {
    let block: ClientCompletion = completion
    clientFunction(queue, block)
  }

  func getNowPlayingClients(
    on queue: DispatchQueue,
    completion: @escaping ([AnyObject]) -> Void
  ) {
    let block: ClientsCompletion = { clients in
      completion(clients as? [AnyObject] ?? [])
    }
    clientsFunction(queue, block)
  }

  func getNowPlayingInfo(
    for client: AnyObject,
    on queue: DispatchQueue,
    completion: @escaping (NSDictionary?) -> Void
  ) {
    guard let origin = localOriginFunction()?.takeUnretainedValue() else {
      completion(nil)
      return
    }
    let block: InformationCompletion = { information in
      completion(information as NSDictionary?)
    }
    informationForClientFunction(
      client,
      origin,
      1,
      queue,
      block
    )
  }

  func getNowPlayingInfoForResolvedPlayer(
    for client: AnyObject,
    on queue: DispatchQueue,
    completion: @escaping (NSDictionary?) -> Void
  ) {
    guard let origin = localOriginFunction()?.takeUnretainedValue() else {
      completion(nil)
      return
    }
    let completion = UncheckedClosure(completion)
    let block: PlayerCompletion = {
      [playerPathCreateFunction, informationForPlayerFunction] player in
      guard
        let player,
        let playerPath = playerPathCreateFunction(
          origin,
          client,
          player
        )?.takeRetainedValue()
      else {
        queue.async {
          completion.call(nil)
        }
        return
      }
      let informationBlock: InformationCompletion = { information in
        completion.call(information as NSDictionary?)
      }
      informationForPlayerFunction(
        playerPath,
        1,
        queue,
        informationBlock
      )
    }
    playerForClientFunction(client, origin, queue, block)
  }

  func registeredIdentity(for client: AnyObject) -> MediaRemotePlayerIdentity {
    .registered(bundleID: bundleIdentifier(for: client), pid: processIdentifier(for: client))
  }

  func systemIdentity(pid: Int32, client: AnyObject?) -> MediaRemotePlayerIdentity {
    .active(
      pid: pid, client: client,
      bundleIdentifier: bundleIdentifier(for:), processIdentifier: processIdentifier(for:))
  }

  func processIdentifier(for client: AnyObject) -> Int32? {
    clientPIDFunction?(client)
  }

  func bundleIdentifier(for client: AnyObject) -> String? {
    let pointer = Unmanaged.passUnretained(client).toOpaque()
    let parentIdentifier =
      clientParentBundleIdentifierFunction(pointer)?
      .takeUnretainedValue() as String?
    let clientIdentifier =
      clientBundleIdentifierFunction(pointer)?
      .takeUnretainedValue() as String?
    return MediaSession.bounded(
      parentIdentifier ?? clientIdentifier,
      maximum: MediaSession.maximumBundleIdentifierBytes
    )
  }

  func getPlaybackState(
    for client: AnyObject, on queue: DispatchQueue, completion: @escaping (UInt32?) -> Void
  ) {
    guard let playbackStateForClient, let origin = localOriginFunction()?.takeUnretainedValue()
    else { return completion(nil) }
    let block: PlaybackStateCompletion = { state in completion(state) }
    playbackStateForClient(client, origin, queue, block)
  }

  func getIsPlaying(
    on queue: DispatchQueue,
    completion: @escaping (Bool) -> Void
  ) {
    let block: PlayingCompletion = { value in
      completion(value != 0)
    }
    playingFunction(queue, block)
  }

  func getApplicationPID(
    on queue: DispatchQueue,
    completion: @escaping (Int32) -> Void
  ) {
    let block: PIDCompletion = completion
    pidFunction(queue, block)
  }

  func getSupportedCapabilities(
    on queue: DispatchQueue,
    completion: @escaping (MediaRemoteTransport) -> Void
  ) {
    supportedCommands.getCapabilities(
      on: queue, hasIndependentSeek: setElapsedTimeFunction != nil, completion: completion)
  }

  func getSupportedCapabilities(
    for client: AnyObject,
    on queue: DispatchQueue,
    completion: @escaping (MediaRemoteTransport) -> Void
  ) {
    guard let origin = localOriginFunction()?.takeUnretainedValue() else {
      completion(.init())
      return
    }
    let completion = UncheckedClosure(completion)
    let block: CommandsCompletion = { [supportedCommands] commands in
      let capabilities = supportedCommands.capabilities(from: commands)
      queue.async {
        completion.call(capabilities)
      }
    }
    commandsForClientFunction(client, origin, queue, block)
  }

  func getSupportedCapabilitiesForResolvedPlayer(
    for client: AnyObject,
    on queue: DispatchQueue,
    completion: @escaping (MediaRemoteTransport) -> Void
  ) {
    let completion = UncheckedClosure(completion)
    resolvePlayerPath(for: client, on: queue) {
      [commandsForPlayerFunction, supportedCommands] playerPath in
      guard let playerPath else {
        completion.call(.init())
        return
      }
      let block: CommandsCompletion = { commands in
        completion.call(supportedCommands.capabilities(from: commands))
      }
      commandsForPlayerFunction(playerPath, queue, block)
    }
  }

  struct ResolvedItem {
    let details: MediaItemDetails?
    let artwork: MediaArtworkPayload?

    var hasDisplayUpdates: Bool {
      artwork != nil || details.map { $0.isLive || !$0.badges.isEmpty } == true
    }
  }

  func getNowPlayingItem(
    for client: AnyObject, includeArtwork: Bool,
    on queue: DispatchQueue,
    completion: @escaping (ResolvedItem?) -> Void
  ) {
    let completion = UncheckedClosure(completion)
    resolvePlayerPath(for: client, on: queue) {
      [
        createPlaybackQueueRequestFunction,
        setPlaybackQueueRequestIncludeArtworkFunction,
        setPlaybackQueueRequestReturnAssetsFunction,
        requestPlaybackQueueFunction,
        contentItemAtOffsetFunction,
        contentItemArtworkDataFunction,
        contentItemArtworkMIMETypeFunction,
      ] playerPath in
      guard
        let playerPath,
        let request =
          createPlaybackQueueRequestFunction()?.takeRetainedValue()
      else {
        completion.call(nil)
        return
      }
      setPlaybackQueueRequestIncludeArtworkFunction(request, includeArtwork ? 1 : 0)
      setPlaybackQueueRequestReturnAssetsFunction(request, includeArtwork ? 1 : 0)
      if let object = request as? NSObject,
        object.responds(to: NSSelectorFromString("setIncludeMetadata:"))
      {
        object.setValue(true, forKey: "includeMetadata")
      }
      let artworkRequestSelectors = [
        NSSelectorFromString("setArtworkWidth:"),
        NSSelectorFromString("setArtworkHeight:"),
        NSSelectorFromString("setCachingPolicy:"),
        NSSelectorFromString("setLegacyNowPlayingInfoRequest:"),
      ]
      if includeArtwork, let requestObject = request as? NSObject,
        artworkRequestSelectors.allSatisfy({
          requestObject.responds(to: $0)
        })
      {
        requestObject.setValue(
          NSNumber(value: 512),
          forKey: "artworkWidth"
        )
        requestObject.setValue(
          NSNumber(value: 512),
          forKey: "artworkHeight"
        )
        requestObject.setValue(
          NSNumber(value: 2),
          forKey: "cachingPolicy"
        )
        requestObject.setValue(
          true,
          forKey: "legacyNowPlayingInfoRequest"
        )
      }
      let block: PlaybackQueueCompletion = { playbackQueue, _ in
        guard let playbackQueue,
          let item = contentItemAtOffsetFunction(playbackQueue, 0)?.takeUnretainedValue()
        else {
          completion.call(nil)
          return
        }
        var artwork: MediaArtworkPayload?
        if includeArtwork,
          let data = contentItemArtworkDataFunction(item)?.takeUnretainedValue() as Data?,
          !data.isEmpty, data.count <= MediaSession.maximumArtworkBytes
        {
          artwork = .init(
            data: data,
            mimeType: contentItemArtworkMIMETypeFunction(item)?
              .takeUnretainedValue() as String?)
        }
        completion.call(.init(details: Self.details(for: item), artwork: artwork))
      }
      requestPlaybackQueueFunction(request, playerPath, queue, block)
    }
  }

  private static func details(for item: AnyObject) -> MediaItemDetails? {
    // Metadata and format properties vary across OS versions. Read only known
    // getters, and never forward the queue, asset locations or provider payload.
    func field(_ object: NSObject?, _ key: String) -> Any? {
      guard let object, object.responds(to: NSSelectorFromString(key)) else { return nil }
      return object.value(forKey: key)
    }
    guard let metadata = field(item as? NSObject, "metadata") as? NSObject else { return nil }
    let format = field(metadata, "activeFormat") as? NSObject
    return .init(
      identifier: field(item as? NSObject, "identifier") as? String,
      title: field(metadata, "title") as? String,
      artist: field(metadata, "trackArtistName") as? String,
      album: field(metadata, "albumName") as? String,
      isLive: MediaPlaybackMetadata.flag(field(metadata, "isAlwaysLive")),
      isExplicit: MediaPlaybackMetadata.flag(field(metadata, "isExplicitItem")),
      activeFormat: field(format, "dictionaryRepresentation") as? NSDictionary)
  }

  /// Limit a manual page command to one registered app. The service owns
  /// the lifetime and verifies the resulting client and PID before sending.
  func selectApplication(_ bundleID: String?) -> Bool {
    guard let overrideApplication else { return false }
    return overrideApplication(bundleID as CFString?) == 0
  }

  func send(
    _ dispatch: MediaRemoteDispatch,
    to client: AnyObject?,
    on queue: DispatchQueue,
    completion: @escaping (Bool) -> Void
  ) {
    let options = dispatch.nativeOptions
    guard let client else {
      guard dispatch.command != MediaRemoteCommandName.pause.commandValue,
        dispatch.undoLike == nil, dispatch.selectedRepeatMode == nil
      else {
        completion(false)
        return
      }
      if dispatch.command == MediaRemoteCommandName.seek.commandValue,
        let time = dispatch.options["kMRMediaRemoteOptionPlaybackPosition"],
        let setElapsedTimeFunction
      {
        setElapsedTimeFunction(time)
        completion(true)
      } else {
        completion(sendCommandFunction(dispatch.command, options) != 0)
      }
      return
    }
    guard let origin = localOriginFunction()?.takeUnretainedValue() else {
      completion(false)
      return
    }
    let block: ClientCommandCompletion = { status in
      completion(MediaRemoteClientCommandStatus.isAccepted(status))
    }
    sendCommandToClientFunction(
      dispatch.command, options, origin, client, nil, queue, block)
  }

  private func resolvePlayerPath(
    for client: AnyObject,
    on queue: DispatchQueue,
    completion: @escaping (AnyObject?) -> Void
  ) {
    guard let origin = localOriginFunction()?.takeUnretainedValue() else {
      completion(nil)
      return
    }
    let completion = UncheckedClosure(completion)
    let block: PlayerCompletion = { [playerPathCreateFunction] player in
      let playerPath = player.flatMap {
        playerPathCreateFunction(
          origin,
          client,
          $0
        )?.takeRetainedValue()
      }
      completion.call(playerPath)
    }
    playerForClientFunction(client, origin, queue, block)
  }

}

private final class SupportedCommandsRuntime {
  private typealias CommandsCompletion =
    @convention(block) (NSArray?) -> Void
  private typealias CopySupportedCommandsFunction =
    @convention(c) (DispatchQueue, CommandsCompletion) -> Void
  private typealias CommandInfoGetCommandFunction =
    @convention(c) (UnsafeRawPointer) -> Int32
  private typealias CommandInfoGetEnabledFunction =
    @convention(c) (UnsafeRawPointer) -> UInt8

  private let copySupportedCommands: CopySupportedCommandsFunction
  private let getCommand: CommandInfoGetCommandFunction
  private let getEnabled: CommandInfoGetEnabledFunction

  init(framework: MediaRemoteFramework) throws {
    copySupportedCommands = try framework.required(.copySupportedCommands)
    getCommand = try framework.required(.getCommand)
    getEnabled = try framework.required(.getEnabled)
  }

  func getCapabilities(
    on queue: DispatchQueue,
    hasIndependentSeek: Bool,
    completion: @escaping (MediaRemoteTransport) -> Void
  ) {
    let getCommand = getCommand
    let getEnabled = getEnabled
    let completion = UncheckedClosure(completion)
    let block: CommandsCompletion = { commands in
      let capabilities = Self.capabilities(
        from: commands,
        hasIndependentSeek: hasIndependentSeek,
        getCommand: getCommand,
        getEnabled: getEnabled
      )
      queue.async {
        completion.call(capabilities)
      }
    }
    copySupportedCommands(queue, block)
  }

  func capabilities(from commands: NSArray?) -> MediaRemoteTransport {
    Self.capabilities(
      from: commands,
      getCommand: getCommand,
      getEnabled: getEnabled
    )
  }

  private static func capabilities(
    from commands: NSArray?,
    hasIndependentSeek: Bool = false,
    getCommand: CommandInfoGetCommandFunction,
    getEnabled: CommandInfoGetEnabledFunction
  ) -> MediaRemoteTransport {
    var transport = MediaRemoteTransport()
    for info in commands as? [AnyObject] ?? [] {
      let pointer = Unmanaged.passUnretained(info).toOpaque()
      let command = getCommand(pointer)
      guard getEnabled(pointer) != 0 else {
        transport.noteDisabled(command)
        continue
      }
      var options: NSDictionary?
      if (17...19).contains(command) || command == 21 || command == 25,
        let commandInfo = info as? NSObject,
        commandInfo.responds(to: NSSelectorFromString("options"))
      {
        options = commandInfo.value(forKey: "options") as? NSDictionary
      }
      transport.include(command: command, options: options)
    }
    // Older global players omit the seek command but accept the independent
    // transport. An explicitly disabled seek command takes precedence.
    if hasIndependentSeek,
      !transport.disabledCommands.contains(MediaRemoteCommandName.seek.commandValue)
    {
      transport.capabilities.insert(.seek)
    }
    return transport
  }

}

private final class UncheckedClosure<Input>: @unchecked Sendable {
  private let body: (Input) -> Void

  init(_ body: @escaping (Input) -> Void) {
    self.body = body
  }

  func call(_ input: Input) {
    body(input)
  }
}
