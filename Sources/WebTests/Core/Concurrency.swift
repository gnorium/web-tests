import Foundation

/// A value behind a lock, for state that event callbacks write and async
/// callers read.
final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
    lock.lock()
    defer { lock.unlock() }
    return try body(&value)
  }

  var current: Value { withLock { $0 } }
}

/// A point in time a wait gives up at.
struct Deadline: Sendable {
  let instant: ContinuousClock.Instant
  let timeout: Duration

  init(_ timeout: Duration) {
    self.timeout = timeout
    self.instant = .now + timeout
  }

  var hasPassed: Bool { ContinuousClock.now >= instant }
  var remaining: Duration { max(.zero, instant - .now) }
}

extension Duration {
  /// Seconds, for messages: "5s", "0.5s".
  var secondsText: String {
    let (seconds, attoseconds) = components
    let value = Double(seconds) + Double(attoseconds) / 1e18
    return value.rounded() == value ? "\(Int(value))s" : String(format: "%.1fs", value)
  }

  var milliseconds: Double {
    let (seconds, attoseconds) = components
    return Double(seconds) * 1000 + Double(attoseconds) / 1e15
  }
}

/// The pauses between tries of a retrying wait: quick at first, for a UI that
/// settles within a frame, then every 100ms, as Playwright does.
struct Backoff {
  private var index = 0
  private static let steps: [Duration] = [.zero, .milliseconds(20), .milliseconds(50), .milliseconds(100), .milliseconds(100)]

  mutating func next() -> Duration {
    defer { index += 1 }
    return index < Self.steps.count ? Self.steps[index] : .milliseconds(100)
  }
}

/// Runs `operation`, failing with `error()` if it has not finished within
/// `timeout`. The operation is canceled on timeout.
func withTimeout<T: Sendable>(
  _ timeout: Duration,
  error: @escaping @Sendable () -> any Error,
  operation: @escaping @Sendable () async throws -> T
) async throws -> T {
  try await withThrowingTaskGroup(of: T.self) { group in
    group.addTask { try await operation() }
    group.addTask {
      try await Task.sleep(for: timeout)
      throw error()
    }
    defer { group.cancelAll() }
    return try await group.next()!
  }
}

/// A one-at-a-time lock for async code: Safari allows one automation
/// session, so contexts queue for it. Waiters wake promptly on task
/// cancellation or when the gate is closed.
final class AsyncGate: @unchecked Sendable {
  private struct Waiter {
    let id: UUID
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var busy = false
    var closedError: (any Error)?
    var waiters: [Waiter] = []
    var preCancelled: Set<UUID> = []
  }

  private let state = Locked(State())

  var waiterCount: Int {
    state.withLock { $0.waiters.count }
  }

  func acquire() async throws {
    try Task.checkCancellation()
    let immediate: Result<Bool, any Error> = state.withLock { state in
      if let closedError = state.closedError { return .failure(closedError) }
      if !state.busy {
        state.busy = true
        return .success(true)
      }
      return .success(false)
    }
    switch immediate {
    case .failure(let error):
      throw error
    case .success(true):
      return
    case .success(false):
      break
    }

    let id = UUID()
    defer {
      state.withLock { _ = $0.preCancelled.remove(id) }
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        let resolution: Result<Void, any Error>? = state.withLock { state in
          if state.preCancelled.remove(id) != nil || Task.isCancelled {
            return .failure(CancellationError())
          }
          if let closedError = state.closedError {
            return .failure(closedError)
          }
          if !state.busy {
            state.busy = true
            return .success(())
          }
          state.waiters.append(Waiter(id: id, continuation: continuation))
          return nil
        }
        if let resolution {
          continuation.resume(with: resolution)
        }
      }
    } onCancel: {
      let cancelled: CheckedContinuation<Void, any Error>? = state.withLock { state in
        if let index = state.waiters.firstIndex(where: { $0.id == id }) {
          return state.waiters.remove(at: index).continuation
        }
        state.preCancelled.insert(id)
        return nil
      }
      cancelled?.resume(throwing: CancellationError())
    }
  }

  func release() {
    let next: CheckedContinuation<Void, any Error>? = state.withLock { state in
      if state.closedError != nil {
        state.busy = false
        return nil
      }
      if state.waiters.isEmpty {
        state.busy = false
        return nil
      }
      return state.waiters.removeFirst().continuation
    }
    next?.resume(returning: ())
  }

  func close(with error: any Error = WebTestError("The Safari browser is closed.")) {
    let pending: [CheckedContinuation<Void, any Error>] = state.withLock { state in
      if state.closedError == nil {
        state.closedError = error
      }
      let waiters = state.waiters
      state.waiters.removeAll()
      return waiters.map(\.continuation)
    }
    for continuation in pending {
      continuation.resume(throwing: error)
    }
  }
}
