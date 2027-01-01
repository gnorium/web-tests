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
  let baseURL: URL
  private let session: URLSession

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
  }

  /// Invalidates the underlying URLSession, cancelling any in-flight commands
  /// and releasing session resources.
  func close() {
    session.invalidateAndCancel()
  }

  /// Sends a command and returns its `value`.
  func command(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: TimeInterval = 120) async throws -> JSONValue {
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
