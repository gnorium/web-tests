import Foundation

/// An event from the browser: a method name, its parameters, and the session
/// (tab) it came from, or none for the browser itself.
struct CDPEvent: Sendable {
  let method: String
  let params: JSONValue
  let sessionID: String?
}

/// An error the browser returned for a command.
struct CDPError: Error, CustomStringConvertible {
  let method: String
  let code: Int
  let message: String
  var description: String { "\(method) failed: \(message) (\(code))" }
}

/// One WebSocket to the browser, in CDP's flat mode: every tab's commands and
/// events share it, told apart by session id.
///
/// URLSessionWebSocketTask rather than swift-nio: the protocol needs nothing
/// but text frames in order, and Foundation already has that on every Apple
/// platform, so the package stays free of dependencies.
final class CDPConnection: @unchecked Sendable {
  typealias Listener = @Sendable (CDPEvent) -> Void

  private struct State {
    var nextID = 1
    var pending: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    var methods: [Int: String] = [:]
    var timeouts: [Int: Task<Void, Never>] = [:]
    var lateHandlers: [Int: @Sendable (JSONValue) -> Void] = [:]
    var lateCleanups: [Int: Task<Void, Never>] = [:]
    var listeners: [String: [UUID: Listener]] = [:]
    var closed: (any Error)?
    var invalidated = false
  }

  private let session: URLSession
  private let task: URLSessionWebSocketTask
  private let state = Locked(State())
  /// The key listeners are filed under for the browser's own events.
  private static let browserKey = ""

  init(url: URL) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 3600
    session = URLSession(configuration: configuration)
    task = session.webSocketTask(with: url)
    // Screenshots arrive as one base64 frame, well past the 1 MB default.
    task.maximumMessageSize = 256 * 1024 * 1024
    task.resume()
    receive()
  }

  deinit {
    close()
  }

  /// Sends a command and waits for its result.
  ///
  /// - Parameter onLateSuccess: Optional cleanup invoked if Chrome sends a
  ///   successful reply after this call already timed out or was cancelled.
  func send(
    _ method: String, _ params: JSONValue = [:], sessionID: String? = nil, timeout: Duration = .seconds(30),
    onLateSuccess: (@Sendable (JSONValue) -> Void)? = nil
  ) async throws -> JSONValue {
    let clampedTimeout = max(.milliseconds(1), timeout)
    let id: Int = try state.withLock { state in
      if let error = state.closed { throw error }
      defer { state.nextID += 1 }
      return state.nextID
    }
    var message: [String: JSONValue] = ["id": JSONValue(id), "method": .string(method), "params": params]
    if let sessionID { message["sessionId"] = .string(sessionID) }
    let text = JSONValue.object(message).jsonText

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediateError: (any Error)? = state.withLock { state in
          if Task.isCancelled { return CancellationError() }
          if let error = state.closed { return error }
          state.pending[id] = continuation
          state.methods[id] = method
          if let onLateSuccess {
            state.lateHandlers[id] = onLateSuccess
          }
          state.timeouts[id] = Task { [weak self] in
            do {
              try await Task.sleep(for: clampedTimeout)
            } catch {
              return
            }
            self?.complete(
              id, with: .failure(WebTestError("Chrome did not answer \(method) within \(clampedTimeout.secondsText).")),
              keepLateHandler: onLateSuccess != nil)
          }
          return nil
        }
        if let immediateError {
          continuation.resume(throwing: immediateError)
          return
        }
        task.send(.string(text)) { [weak self] error in
          if let error { self?.complete(id, with: .failure(error)) }
        }
      }
    } onCancel: {
      complete(id, with: .failure(CancellationError()), keepLateHandler: onLateSuccess != nil)
    }
  }

  /// Whether this connection has already closed or dropped.
  var isClosed: Bool {
    state.withLock { $0.closed != nil }
  }

  /// Sends a bounded teardown command inside a detached (uncanceled) task and
  /// awaits its completion so cancelling a test task cannot skip closing a
  /// tab, browser context, or browser.
  @discardableResult
  func sendUncanceled(
    _ method: String, _ params: JSONValue = [:], sessionID: String? = nil, timeout: Duration = .seconds(5),
    onLateSuccess: (@Sendable (JSONValue) -> Void)? = nil
  ) async throws -> JSONValue {
    try await Task.detached { [self] in
      try await self.send(method, params, sessionID: sessionID, timeout: timeout, onLateSuccess: onLateSuccess)
    }.value
  }

  /// Calls `listener` for every event from `sessionID` (nil: the browser)
  /// until the returned token is passed to `removeListener`.
  @discardableResult
  func addListener(sessionID: String?, _ listener: @escaping Listener) -> UUID {
    let token = UUID()
    state.withLock { state in
      guard state.closed == nil else { return }
      state.listeners[sessionID ?? Self.browserKey, default: [:]][token] = listener
    }
    return token
  }

  func removeListeners(sessionID: String?) {
    _ = state.withLock { $0.listeners.removeValue(forKey: sessionID ?? Self.browserKey) }
  }

  func close() {
    terminate(with: WebTestError("The connection to Chrome is closed."), normalClosure: true)
  }

  // MARK: - Receiving

  private func receive() {
    task.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let message):
        self.handle(message)
        self.receive()
      case .failure(let error):
        self.terminate(
          with: WebTestError("The connection to Chrome dropped: \(error.localizedDescription)"),
          normalClosure: false)
      }
    }
  }

  private func handle(_ message: URLSessionWebSocketTask.Message) {
    let data: Data
    switch message {
    case .string(let text): data = Data(text.utf8)
    case .data(let bytes): data = bytes
    @unknown default: return
    }
    guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }

    if let id = value["id"].int {
      let error = value["error"]
      if error.isNull {
        let delivered = complete(id, with: .success(value["result"]))
        if !delivered, let lateHandler = consumeLateHandler(id) {
          let result = value["result"]
          Task.detached { lateHandler(result) }
        }
      } else {
        _ = consumeLateHandler(id)
        _ = complete(
          id,
          with: .failure(
            CDPError(method: methodName(id), code: error["code"].int ?? 0, message: error["message"].string ?? "unknown error")))
      }
      return
    }

    guard let method = value["method"].string else { return }
    let sessionID = value["sessionId"].string
    let event = CDPEvent(method: method, params: value["params"], sessionID: sessionID)
    let listeners = state.withLock { Array(($0.listeners[sessionID ?? Self.browserKey] ?? [:]).values) }
    for listener in listeners { listener(event) }
  }

  private func methodName(_ id: Int) -> String {
    state.withLock { $0.methods[id] } ?? "command \(id)"
  }

  @discardableResult
  private func complete(
    _ id: Int, with result: Result<JSONValue, any Error>, keepLateHandler: Bool = false
  ) -> Bool {
    let (continuation, timeoutTask, staleCleanup) = state.withLock {
      state -> (CheckedContinuation<JSONValue, any Error>?, Task<Void, Never>?, Task<Void, Never>?) in
      state.methods.removeValue(forKey: id)
      let continuation = state.pending.removeValue(forKey: id)
      let timeoutTask = state.timeouts.removeValue(forKey: id)
      var staleCleanup: Task<Void, Never>?
      if keepLateHandler && state.lateHandlers[id] != nil && state.closed == nil {
        staleCleanup = state.lateCleanups.removeValue(forKey: id)
        state.lateCleanups[id] = Task { [weak self] in
          try? await Task.sleep(for: .seconds(30))
          _ = self?.consumeLateHandler(id)
        }
      } else {
        state.lateHandlers.removeValue(forKey: id)
        staleCleanup = state.lateCleanups.removeValue(forKey: id)
      }
      return (continuation, timeoutTask, staleCleanup)
    }
    timeoutTask?.cancel()
    staleCleanup?.cancel()
    if let continuation {
      continuation.resume(with: result)
      return true
    }
    return false
  }

  private func consumeLateHandler(_ id: Int) -> (@Sendable (JSONValue) -> Void)? {
    let (handler, cleanup) = state.withLock { state -> ((@Sendable (JSONValue) -> Void)?, Task<Void, Never>?) in
      (state.lateHandlers.removeValue(forKey: id), state.lateCleanups.removeValue(forKey: id))
    }
    cleanup?.cancel()
    return handler
  }

  private func terminate(with error: any Error, normalClosure: Bool) {
    let (pending, timeouts, lateCleanups, shouldInvalidate) = state.withLock {
      state -> ([CheckedContinuation<JSONValue, any Error>], [Task<Void, Never>], [Task<Void, Never>], Bool) in
      let firstInvalidation = !state.invalidated
      if state.closed == nil { state.closed = error }
      state.invalidated = true
      defer {
        state.pending.removeAll()
        state.methods.removeAll()
        state.timeouts.removeAll()
        state.lateHandlers.removeAll()
        state.lateCleanups.removeAll()
        state.listeners.removeAll()
      }
      return (
        Array(state.pending.values),
        Array(state.timeouts.values),
        Array(state.lateCleanups.values),
        firstInvalidation
      )
    }
    for task in timeouts { task.cancel() }
    for task in lateCleanups { task.cancel() }
    for continuation in pending { continuation.resume(throwing: error) }
    if shouldInvalidate {
      task.cancel(with: normalClosure ? .normalClosure : .abnormalClosure, reason: nil)
      session.invalidateAndCancel()
    }
  }
}
