import Foundation

/// An error a WebDriver endpoint returned: the spec's error code and its
/// message.
struct WebDriverError: Error, CustomStringConvertible {
  let error: String
  let message: String
  var description: String { "\(error): \(message)" }
}

/// W3C WebDriver (classic) over HTTP: JSON in, `{"value": …}` out.
struct WebDriverClient: Sendable {
  typealias MockCommand = @Sendable (String, String, JSONValue?, TimeInterval) async throws -> JSONValue
  typealias MockClose = @Sendable () -> Void

  private final class LifecycleState: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    func markClosed() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      if closed { return false }
      closed = true
      return true
    }

    var isClosed: Bool {
      lock.lock()
      defer { lock.unlock() }
      return closed
    }
  }

  let baseURL: URL
  private let session: URLSession?
  private let mockCommand: MockCommand?
  private let mockClose: MockClose?
  private let lifecycle = LifecycleState()

  init(baseURL: URL, session: URLSession? = nil) {
    self.baseURL = baseURL
    if let session {
      self.session = session
    } else {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = 120
      configuration.timeoutIntervalForResource = 300
      self.session = URLSession(configuration: configuration)
    }
    self.mockCommand = nil
    self.mockClose = nil
  }

  /// Creates an in-memory WebDriver client backed by synthetic command
  /// callbacks for deterministic unit tests without launching `safaridriver`.
  init(
    baseURL: URL = URL(string: "http://127.0.0.1:1")!,
    command: @escaping MockCommand,
    close: @escaping MockClose = {}
  ) {
    self.baseURL = baseURL
    self.session = nil
    self.mockCommand = command
    self.mockClose = close
  }

  /// Invalidates the underlying URLSession, cancelling any in-flight commands
  /// and releasing session resources.
  func close() {
    guard lifecycle.markClosed() else { return }
    if let mockClose {
      mockClose()
    } else {
      session?.invalidateAndCancel()
    }
  }

  /// Sends a command and returns its `value`.
  func command(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: TimeInterval = 120) async throws -> JSONValue {
    if lifecycle.isClosed {
      throw WebTestError("WebDriver client has been closed.")
    }
    if let mockCommand {
      return try await mockCommand(method, path, body, timeout)
    }
    guard let session else {
      throw WebTestError("WebDriver client has no transport session.")
    }
    var request = URLRequest(url: baseURL.appendingPathComponent(path))
    request.httpMethod = method
    request.timeoutInterval = timeout
    if method != "GET" && method != "DELETE" {
      request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
      request.httpBody = Data((body ?? [:]).jsonText.utf8)
    }
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch let error as URLError where error.code == .timedOut {
      throw WebTestError("safaridriver did not answer \(method) /\(path) within \(Int(timeout))s.")
    }
    guard let http = response as? HTTPURLResponse else {
      throw WebTestError("safaridriver returned a non-HTTP response for \(method) /\(path).")
    }
    let decoded: JSONValue
    do {
      decoded = try JSONDecoder().decode(JSONValue.self, from: data)
    } catch {
      let snippet = String(data: data.prefix(200), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !(200..<300).contains(http.statusCode) {
        let detail = snippet.isEmpty ? "" : ": \(snippet)"
        throw WebTestError("safaridriver returned HTTP \(http.statusCode) for \(method) /\(path)\(detail)")
      }
      let detail = snippet.isEmpty ? "empty body" : snippet
      throw WebTestError("safaridriver returned invalid JSON for \(method) /\(path) (HTTP \(http.statusCode)): \(detail)")
    }
    guard let members = decoded.object, let value = members["value"] else {
      if !(200..<300).contains(http.statusCode) {
        throw WebTestError("safaridriver returned HTTP \(http.statusCode) for \(method) /\(path) without a WebDriver value: \(decoded.jsonText)")
      }
      throw WebTestError("safaridriver returned malformed WebDriver JSON for \(method) /\(path) (missing \"value\"): \(decoded.jsonText)")
    }
    if let error = value["error"].string {
      throw WebDriverError(error: error, message: value["message"].string ?? "")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw WebTestError("safaridriver returned HTTP \(http.statusCode) for \(method) /\(path): \(decoded.jsonText)")
    }
    return value
  }
}
