import Foundation

struct StateLoadResult: Equatable {
  let state: Keep3State
  let isNewDocument: Bool
  let recoveryFileURL: URL?
  let message: String?

  init(
    state: Keep3State,
    isNewDocument: Bool = false,
    recoveryFileURL: URL? = nil,
    message: String? = nil
  ) {
    self.state = state
    self.isNewDocument = isNewDocument
    self.recoveryFileURL = recoveryFileURL
    self.message = message
  }
}

protocol StateStore {
  func load() throws -> StateLoadResult
  func save(_ state: Keep3State) throws
}
