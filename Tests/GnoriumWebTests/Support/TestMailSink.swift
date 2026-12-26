import Foundation
import WebTests

/// Reads outbound emails captured by `gnorium-server`'s non-production test
/// mail sink (`GNORIUM_TEST_MAIL_SINK_DIR`, Contract C2).
///
/// The server writes each message atomically as `<timestampMs>-<uuid>.json.tmp`
/// and renames it to `.json`. `TestMailSink` ignores `.tmp` files and polls
/// deterministically under a monotonic deadline so concurrent tests sharing one
/// `WebTestServer` isolate cleanly by throwaway recipient address.
struct TestMailSink: Sendable {
  /// Environment variable naming the per-run isolated mail sink directory.
  static let environmentKey = "GNORIUM_TEST_MAIL_SINK_DIR"

  /// One captured outbound email written by `EmailService` in Contract C2 JSON.
  struct Message: Codable, Equatable, Sendable {
    let recipient: String
    let subject: String
    let htmlBody: String
    let plainTextBody: String
    let createdAt: String
  }

  /// One captured message together with its sink filename for deduplication.
  struct CapturedMessage: Equatable, Sendable {
    let filename: String
    let message: Message
  }

  let directory: URL

  init(directory: URL) {
    self.directory = directory
  }

  /// Lists all completed `.json` messages currently in `directory` sorted by
  /// filename (oldest first for `<timestampMs>-<uuid>.json`), ignoring `.tmp`
  /// staging files and unreadable transient entries.
  func snapshotMessages() -> [CapturedMessage] {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }
    let decoder = JSONDecoder()
    var captured: [CapturedMessage] = []
    for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      let name = url.lastPathComponent
      guard name.hasSuffix(".json") else { continue }
      guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile != false else {
        continue
      }
      guard let data = try? Data(contentsOf: url),
        let decoded = try? decoder.decode(Message.self, from: data)
      else {
        continue
      }
      captured.append(CapturedMessage(filename: name, message: decoded))
    }
    return captured
  }

  /// Polls `directory` under a single monotonic deadline until a message
  /// addressed to `recipient` (case-insensitive) satisfies `predicate`.
  func waitForMessage(
    to recipient: String,
    excluding seenFilenames: Set<String> = [],
    timeout: Duration = .seconds(15),
    pollInterval: Duration = .milliseconds(25),
    matching predicate: @Sendable (Message) -> Bool = { _ in true }
  ) async throws -> CapturedMessage {
    let normalizedRecipient = Self.normalizeAddress(recipient)
    guard !normalizedRecipient.isEmpty else {
      throw WebTestError("TestMailSink cannot wait for an empty recipient address.")
    }
    let deadline = ContinuousClock.now + timeout
    while true {
      try Task.checkCancellation()
      let matches = snapshotMessages().filter { entry in
        !seenFilenames.contains(entry.filename)
          && Self.normalizeAddress(entry.message.recipient) == normalizedRecipient
          && predicate(entry.message)
      }
      if let latest = matches.last {
        return latest
      }
      let remaining = deadline - ContinuousClock.now
      if remaining <= .zero {
        throw WebTestError(
          "Timed out waiting for mail addressed to \(normalizedRecipient) in \(directory.path).")
      }
      try await Task.sleep(for: min(pollInterval, remaining))
    }
  }

  /// Waits for a verification email addressed to `recipient` and returns its
  /// verified same-origin `/auth/verify-email?token=...` URL.
  func waitForVerificationURL(
    to recipient: String,
    baseURL: URL,
    path: String = "/auth/verify-email",
    excluding seenFilenames: Set<String> = [],
    timeout: Duration = .seconds(15),
    pollInterval: Duration = .milliseconds(25)
  ) async throws -> URL {
    let captured = try await waitForMessage(
      to: recipient,
      excluding: seenFilenames,
      timeout: timeout,
      pollInterval: pollInterval,
      matching: { Self.extractVerificationURL(from: $0, baseURL: baseURL, path: path) != nil }
    )
    guard let verificationURL = Self.extractVerificationURL(
      from: captured.message, baseURL: baseURL, path: path)
    else {
      throw WebTestError(
        "Mail for \(recipient) (\(captured.filename)) did not contain a valid \(path)?token=... URL for \(baseURL.absoluteString)."
      )
    }
    return verificationURL
  }

  /// Extracts a same-origin verification link (`<baseURL><path>?token=...`)
  /// from `message.plainTextBody` first, then `message.htmlBody` (decoding
  /// HTML entities such as `&amp;`).
  static func extractVerificationURL(
    from message: Message,
    baseURL: URL,
    path: String = "/auth/verify-email"
  ) -> URL? {
    let expectedOrigin = normalizedOrigin(of: baseURL)
    if let url = extractURL(in: message.plainTextBody, expectedOrigin: expectedOrigin, expectedPath: path) {
      return url
    }
    let decodedHTML = decodeBasicHTMLEntities(message.htmlBody)
    return extractURL(in: decodedHTML, expectedOrigin: expectedOrigin, expectedPath: path)
  }

  private static func extractURL(
    in text: String, expectedOrigin: String, expectedPath: String
  ) -> URL? {
    guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>]+"#) else {
      return nil
    }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    for match in regex.matches(in: text, range: range) {
      guard let swiftRange = Range(match.range, in: text) else { continue }
      var candidate = String(text[swiftRange])
      while let last = candidate.last, ".,;)]}>".contains(last) {
        candidate.removeLast()
      }
      guard let components = URLComponents(string: candidate),
        let url = components.url,
        normalizedOrigin(of: url) == expectedOrigin,
        components.path == expectedPath,
        let token = components.queryItems?.first(where: { $0.name == "token" })?.value,
        !token.isEmpty
      else {
        continue
      }
      return url
    }
    return nil
  }

  private static func normalizeAddress(_ address: String) -> String {
    address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  static func normalizedOrigin(of url: URL) -> String {
    let scheme = (url.scheme ?? "http").lowercased()
    var host = (url.host ?? "").lowercased()
    if host.contains(":"), !host.hasPrefix("[") {
      host = "[\(host)]"
    }
    if let port = url.port,
      !((scheme == "http" && port == 80) || (scheme == "https" && port == 443))
    {
      return "\(scheme)://\(host):\(port)"
    }
    return "\(scheme)://\(host)"
  }

  private static func decodeBasicHTMLEntities(_ text: String) -> String {
    text
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&#x27;", with: "'")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
  }
}
