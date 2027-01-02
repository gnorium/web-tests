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
  typealias LateSuccessHandler = @Sendable (JSONValue) -> Void
  typealias SendFrame = @Sendable (String, @escaping @Sendable ((any Error)?) -> Void) -> Void
  typealias CloseTransport = @Sendable (Bool) -> Void

  enum LateHandlerRetention: Sendable, Hashable {
    /// Expire the callback after `lateHandlerTTL`.
    case ttl
    /// Keep the callback until Chrome sends a definitive response or the
    /// connection closes (for resource-creating commands so delayed replies
    /// cannot leak contexts or targets).
    case untilClosed
  }

  enum ResponseDisposition {
    case ordinary(CheckedContinuation<JSONValue, any Error>)
    case late(LateSuccessHandler, Task<Void, Never>?)
    case obsolete
  }

  private struct LateHandlerEntry {
    let handler: LateSuccessHandler
    let retention: LateHandlerRetention
  }

  private struct State {
    var nextID = 1
    var pending: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    var methods: [Int: String] = [:]
    var timeouts: [Int: Task<Void, Never>] = [:]
    var lateHandlers: [Int: LateHandlerEntry] = [:]
    var lateCleanups: [Int: Task<Void, Never>] = [:]
    var listeners: [String: [UUID: Listener]] = [:]
    var closed: (any Error)?
    var invalidated = false
  }

  private let session: URLSession?
  private let task: URLSessionWebSocketTask?
  private let mockSendFrame: SendFrame?
  private let mockCloseTransport: CloseTransport?
  private let lateHandlerTTL: Duration
  private let state = Locked(State())
  /// The key listeners are filed under for the browser's own events.
  private static let browserKey = ""

  init(url: URL, lateHandlerTTL: Duration = .seconds(30)) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 3600
    let session = URLSession(configuration: configuration)
    let task = session.webSocketTask(with: url)
    // Screenshots arrive as one base64 frame, well past the 1 MB default.
    task.maximumMessageSize = 256 * 1024 * 1024
    self.session = session
    self.task = task
    self.mockSendFrame = nil
    self.mockCloseTransport = nil
    self.lateHandlerTTL = lateHandlerTTL
    task.resume()
    receive()
  }

  /// Creates an in-memory connection backed by synthetic frame callbacks for
  /// deterministic unit tests without spawning Chrome.
  init(
    lateHandlerTTL: Duration = .seconds(30),
    sendFrame: @escaping SendFrame,
    closeTransport: @escaping CloseTransport = { _ in }
  ) {
    self.session = nil
    self.task = nil
    self.mockSendFrame = sendFrame
    self.mockCloseTransport = closeTransport
    self.lateHandlerTTL = lateHandlerTTL
  }

  deinit {
    close()
  }

  /// Sends a command and waits for its result.
  ///
  /// - Parameters:
  ///   - onLateSuccess: Optional cleanup invoked if Chrome sends a successful
  ///     reply after this call already timed out or was cancelled.
  ///   - lateHandlerRetention: Whether `onLateSuccess` expires after
  ///     `lateHandlerTTL` or stays registered until Chrome sends a definitive
  ///     response or the connection closes.
  func send(
    _ method: String, _ params: JSONValue = [:], sessionID: String? = nil, timeout: Duration = .seconds(30),
    onLateSuccess: LateSuccessHandler? = nil,
    lateHandlerRetention: LateHandlerRetention = .ttl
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
            state.lateHandlers[id] = LateHandlerEntry(handler: onLateSuccess, retention: lateHandlerRetention)
          }
          state.timeouts[id] = Task { [weak self] in
            do {
              try await Task.sleep(for: clampedTimeout)
            } catch {
              return
            }
            self?.failPending(
              id, with: WebTestError("Chrome did not answer \(method) within \(clampedTimeout.secondsText)."),
              keepLateHandler: onLateSuccess != nil)
          }
          return nil
        }
        if let immediateError {
          continuation.resume(throwing: immediateError)
          return
        }
        if let mockSendFrame {
          mockSendFrame(text) { [weak self] error in
            if let error { self?.failPending(id, with: error, keepLateHandler: false) }
          }
        } else if let task {
          task.send(.string(text)) { [weak self] error in
            if let error { self?.failPending(id, with: error, keepLateHandler: false) }
          }
        }
      }
    } onCancel: {
      failPending(id, with: CancellationError(), keepLateHandler: onLateSuccess != nil)
    }
  }

  /// Whether this connection has already closed or dropped.
  var isClosed: Bool {
    state.withLock { $0.closed != nil }
  }

  /// Number of timed-out/cancelled requests currently retaining a late-success
  /// cleanup handler awaiting a delayed Chrome reply or TTL expiry.
  var pendingLateHandlerCount: Int {
    state.withLock { $0.lateHandlers.count }
  }

  /// Sends a bounded teardown command inside a detached (uncanceled) task and
  /// awaits its completion so cancelling a test task cannot skip closing a
  /// tab, browser context, or browser.
  @discardableResult
  func sendUncanceled(
    _ method: String, _ params: JSONValue = [:], sessionID: String? = nil, timeout: Duration = .seconds(5),
    onLateSuccess: LateSuccessHandler? = nil,
    lateHandlerRetention: LateHandlerRetention = .ttl
  ) async throws -> JSONValue {
    try await Task.detached { [self] in
      try await self.send(
        method, params, sessionID: sessionID, timeout: timeout, onLateSuccess: onLateSuccess,
        lateHandlerRetention: lateHandlerRetention)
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

  func listenerCount(forSessionID sessionID: String?) -> Int {
    state.withLock { $0.listeners[sessionID ?? Self.browserKey]?.count ?? 0 }
  }

  func close() {
    terminate(with: WebTestError("The connection to Chrome is closed."), normalClosure: true)
  }

  /// Delivers a synthetic CDP JSON text frame through the exact production
  /// decoding and response-classification pipeline.
  func receiveIncomingText(_ text: String) {
    handle(Data(text.utf8))
  }

  // MARK: - Receiving

  private func receive() {
    guard let task else { return }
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
    handle(data)
  }

  private func handle(_ data: Data) {
    guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }

    if let id = value["id"].int {
      let error = value["error"]
      if error.isNull {
        let result = value["result"]
        switch classifyResponse(id: id, result: .success(result)) {
        case .ordinary(let continuation):
          continuation.resume(returning: result)
        case .late(let handler, let expiryTask):
          expiryTask?.cancel()
          Task.detached { handler(result) }
        case .obsolete:
          break
        }
      } else {
        let cdpError = CDPError(
          method: methodName(id),
          code: error["code"].int ?? 0,
          message: error["message"].string ?? "unknown error")
        switch classifyResponse(id: id, result: .failure(cdpError)) {
        case .ordinary(let continuation):
          continuation.resume(throwing: cdpError)
        case .late(_, let expiryTask):
          expiryTask?.cancel()
        case .obsolete:
          break
        }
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

  /// Atomically classifies an incoming Chrome response under the connection
  /// lock as ordinary (still awaited), late (caller timed out or cancelled,
  /// returning the late-success handler and its expiry task exactly once), or
  /// obsolete.
  private func classifyResponse(id: Int, result: Result<JSONValue, any Error>) -> ResponseDisposition {
    let (disposition, timeoutTask, discardedCleanup) = state.withLock {
      state -> (ResponseDisposition, Task<Void, Never>?, Task<Void, Never>?) in
      state.methods.removeValue(forKey: id)
      let timeoutTask = state.timeouts.removeValue(forKey: id)
      if let continuation = state.pending.removeValue(forKey: id) {
        state.lateHandlers.removeValue(forKey: id)
        let staleCleanup = state.lateCleanups.removeValue(forKey: id)
        return (.ordinary(continuation), timeoutTask, staleCleanup)
      }
      let lateEntry = state.lateHandlers.removeValue(forKey: id)
      let expiryTask = state.lateCleanups.removeValue(forKey: id)
      if case .success = result, let lateEntry {
        return (.late(lateEntry.handler, expiryTask), timeoutTask, nil)
      }
      return (.obsolete, timeoutTask, expiryTask)
    }
    timeoutTask?.cancel()
    discardedCleanup?.cancel()
    return disposition
  }

  private func failPending(_ id: Int, with error: any Error, keepLateHandler: Bool) {
    let (continuation, timeoutTask, staleCleanup) = state.withLock {
      state -> (CheckedContinuation<JSONValue, any Error>?, Task<Void, Never>?, Task<Void, Never>?) in
      guard let continuation = state.pending.removeValue(forKey: id) else {
        if !keepLateHandler {
          state.lateHandlers.removeValue(forKey: id)
          return (nil, state.timeouts.removeValue(forKey: id), state.lateCleanups.removeValue(forKey: id))
        }
        return (nil, nil, nil)
      }
      state.methods.removeValue(forKey: id)
      let timeoutTask = state.timeouts.removeValue(forKey: id)
      var staleCleanup: Task<Void, Never>?
      if keepLateHandler, let lateEntry = state.lateHandlers[id], state.closed == nil {
        staleCleanup = state.lateCleanups.removeValue(forKey: id)
        switch lateEntry.retention {
        case .ttl:
          let ttl = lateHandlerTTL
          state.lateCleanups[id] = Task { [weak self] in
            do {
              try await Task.sleep(for: ttl)
            } catch {
              return
            }
            self?.expireLateHandler(id)
          }
        case .untilClosed:
          // Keep resource-creation cleanup callbacks until Chrome sends a
          // definitive response or the connection closes.
          break
        }
      } else {
        state.lateHandlers.removeValue(forKey: id)
        staleCleanup = state.lateCleanups.removeValue(forKey: id)
      }
      return (continuation, timeoutTask, staleCleanup)
    }
    timeoutTask?.cancel()
    staleCleanup?.cancel()
    continuation?.resume(throwing: error)
  }

  private func expireLateHandler(_ id: Int) {
    let cleanup = state.withLock { state -> Task<Void, Never>? in
      guard state.pending[id] == nil else { return nil }
      if case .untilClosed = state.lateHandlers[id]?.retention { return nil }
      state.lateHandlers.removeValue(forKey: id)
      return state.lateCleanups.removeValue(forKey: id)
    }
    cleanup?.cancel()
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
      if let mockCloseTransport {
        mockCloseTransport(normalClosure)
      } else {
        task?.cancel(with: normalClosure ? .normalClosure : .abnormalClosure, reason: nil)
        session?.invalidateAndCancel()
      }
    }
  }
}
