import Foundation
import Network

/// A tiny HTTP server on this machine serving fixed files, for what the
/// Gnorium server must fetch itself—a testament's IIIF manifest. It listens
/// on 127.0.0.1 at a port the system picks, answers GET with the file at the
/// path (404 for any other), and closes each connection after its answer.
///
/// The run's server (`WebTestServer`) fetches it only because `.env.dev` sets
/// `MANIFEST_FETCH_ALLOW_LOOPBACK=true` (gnorium-server `ManifestFetch`),
/// which production never honors.
final class FixtureServer: @unchecked Sendable {
  struct File: Sendable {
    let contentType: String
    let body: Data
  }

  private let listener: NWListener
  private let queue = DispatchQueue(label: "web-tests.fixture-server")
  private let stateLock = NSLock()
  private var files: [String: File]
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private var connectionTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
  private var stopped = false
  private let idleTimeout: TimeInterval
  private let responseTimeout: TimeInterval
  /// Maximum HTTP header block size accepted before returning 431.
  private static let maxHeaderBytes = 64 * 1024
  private static let headerDelimiter = Data("\r\n\r\n".utf8)
  /// The port the system picked.
  private(set) var port: UInt16 = 0

  /// `http://127.0.0.1:<port>`.
  var baseURL: String { "http://127.0.0.1:\(port)" }

  /// Number of currently tracked active client connections (for lifecycle tests).
  var activeConnectionCount: Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return connections.count
  }

  init(files: [String: File], idleTimeout: TimeInterval = 10, responseTimeout: TimeInterval? = nil) async throws {
    self.files = files
    self.idleTimeout = idleTimeout
    self.responseTimeout = responseTimeout ?? idleTimeout
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
    let listener = self.listener
    port = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, any Error>) in
        let resumed = Resumed()
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready:
            if resumed.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
          case .failed(let error):
            if resumed.claim() { continuation.resume(throwing: error) }
          case .cancelled:
            if resumed.claim() { continuation.resume(throwing: CancellationError()) }
          default: break
          }
        }
        listener.start(queue: queue)
      }
    } onCancel: {
      listener.cancel()
    }
  }

  deinit { stop() }

  func stop() {
    let (activeConnections, activeTimers): ([NWConnection], [DispatchWorkItem]) = {
      stateLock.lock()
      defer { stateLock.unlock() }
      stopped = true
      let conns = Array(connections.values)
      let timers = Array(connectionTimers.values)
      connections.removeAll()
      connectionTimers.removeAll()
      return (conns, timers)
    }()
    for timer in activeTimers { timer.cancel() }
    for connection in activeConnections { connection.forceCancel() }
    listener.cancel()
  }

  /// Replaces the full served file table safely.
  private func setFiles(_ next: [String: File]) {
    stateLock.lock()
    files = next
    stateLock.unlock()
  }

  /// Serve `file` at `path` too, from the next request on.
  func serve(_ file: File, at path: String) {
    stateLock.lock()
    files[path] = file
    stateLock.unlock()
  }

  private func snapshotFiles() -> [String: File] {
    stateLock.lock()
    defer { stateLock.unlock() }
    return files
  }

  /// A one-page IIIF v3 manifest at `path`, for a form whose Source URL the
  /// server reads before it takes the submission: the testament's source is
  /// `baseURL + path`, a path no other test names.
  static func manifest(at path: String) async throws -> FixtureServer {
    try await manifests(at: [path])
  }

  /// A one-page IIIF v3 manifest at each of `paths`.
  static func manifests(at paths: [String]) async throws -> FixtureServer {
    var files: [String: File] = [:]
    for path in paths {
      let service = "\(path)/page-1"
      files[path] = File(
        contentType: "application/ld+json",
        body: Data(
          #"{"type":"Manifest","label":{"none":["Web tests"]},"items":[{"type":"Canvas","width":1000,"height":1400,"label":{"none":["p1"]},"items":[{"items":[{"body":{"id":"\#(service)/full/max/0/default.jpg","service":[{"id":"\#(service)"}]}}]}]}]}"#
            .utf8))
    }
    return try await FixtureServer(files: files)
  }

  /// A one-page IIIF v3 manifest at `path` whose page is served too: its
  /// image service at `baseURL + path + "/page-1"` (absolute, as a reader's
  /// `<pb facs>` names it: a relative one is fetched from Gnorium and is not
  /// found), with its `info.json` and every size of its image.
  static func imagedManifest(at path: String) async throws -> FixtureServer {
    let server = try await FixtureServer(files: [:])
    let service = server.baseURL + path + "/page-1"
    server.setFiles([
      path: .init(
        contentType: "application/ld+json",
        body: Data(
          #"{"type":"Manifest","label":{"none":["Web tests"]},"items":[{"type":"Canvas","width":1000,"height":1400,"label":{"none":["p1"]},"items":[{"items":[{"body":{"id":"\#(service)/full/max/0/default.jpg","service":[{"id":"\#(service)","type":"ImageService3"}]}}]}]}]}"#
            .utf8)),
      "\(path)/page-1/info.json": .init(
        contentType: "application/json",
        body: Data(
          #"{"@context":"http://iiif.io/api/image/3/context.json","id":"\#(service)","type":"ImageService3","protocol":"http://iiif.io/api/image","profile":"level0","width":1000,"height":1400}"#
            .utf8)),
      "\(path)/page-1/*": .init(
        contentType: "image/svg+xml",
        body: Data(
          #"<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1400"><rect width="1000" height="1400" fill="white"/><text x="80" y="100">Web tests</text></svg>"#
            .utf8)),
    ])
    return server
  }

  /// A locally served, identified three-page witness. Configured before any
  /// caller receives the server; no live data or external host is involved.
  static func threePageManifest() async throws -> FixtureServer {
    let server = try await FixtureServer(files: [:])
    let base = server.baseURL
    let items = (1...3).map { n in
      #"{"id":"\#(base)/canvas/\#(n)","type":"Canvas","width":800,"height":1100,"label":{"en":["\#(n == 3 ? "Colophon" : "Title page")"]},"items":[{"type":"AnnotationPage","items":[{"body":{"id":"\#(base)/page-\#(n)/full/max/0/default.jpg","service":[{"id":"\#(base)/page-\#(n)","type":"ImageService3"}]}}]}]}"#
    }.joined(separator: ",")
    var files: [String: File] = ["/manifest.json": .init(contentType: "application/json", body: Data(#"{"id":"\#(base)/manifest.json","type":"Manifest","label":{"en":["Evidence test"]},"items":[\#(items)]}"#.utf8))]
    for n in 1...3 {
      files["/page-\(n)/info.json"] = .init(contentType: "application/json", body: Data(#"{"@context":"http://iiif.io/api/image/3/context.json","id":"\#(base)/page-\#(n)","type":"ImageService3","protocol":"http://iiif.io/api/image","profile":"level0","width":800,"height":1100}"#.utf8))
      files["/page-\(n)/*"] = .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="800" height="1100"><rect width="800" height="1100" fill="white"/><text x="80" y="100">Evidence fixture \#(n)</text></svg>"#.utf8))
    }
    server.setFiles(files)
    return server
  }

  /// Skeat's canvases (design-notes/skeat) as a locally served witness:
  /// each canvas's scan behind a level-0 image service, and the document
  /// an explication assembles of them—the witness's renditions in its
  /// header (`header.xml`), each canvas's surface with its measured text
  /// block, one page break per page carrying the image—as `document`.
  static func skeatWitness(canvases: [Int]) async throws -> (server: FixtureServer, document: String) {
    let skeat = WebTestServer.Harness.root
      .deletingLastPathComponent()
      .appendingPathComponent("design-notes/skeat")
    let server = try await FixtureServer(files: [:])
    let base = server.baseURL
    var files: [String: File] = [:]
    var items: [String] = []
    var surfaces = ""
    var body = ""
    for n in canvases {
      let scan = try Data(contentsOf: skeat.appendingPathComponent("scans/canvas-\(n).jpg"))
      let size = Self.jpegSize(scan) ?? (2820, 3781)
      let image = "\(base)/page-\(n)/full/1300,/0/default.jpg"
      items.append(
        #"{"id":"\#(base)/canvas/\#(n)","type":"Canvas","width":\#(size.width),"height":\#(size.height),"label":{"en":["\#(n)"]},"items":[{"type":"AnnotationPage","items":[{"body":{"id":"\#(base)/page-\#(n)/full/max/0/default.jpg","service":[{"id":"\#(base)/page-\#(n)","type":"ImageService3"}]}}]}]}"#)
      files["/page-\(n)/info.json"] = .init(
        contentType: "application/json",
        body: Data(#"{"@context":"http://iiif.io/api/image/3/context.json","id":"\#(base)/page-\#(n)","type":"ImageService3","protocol":"http://iiif.io/api/image","profile":"level0","width":\#(size.width),"height":\#(size.height)}"#.utf8))
      files["/page-\(n)/*"] = .init(contentType: "image/jpeg", body: scan)
      var tei = try String(contentsOf: skeat.appendingPathComponent("canvas-\(n).xml"), encoding: .utf8)
      if let facsimile = tei.range(of: #"<facsimile\b[\s\S]*?</facsimile>"#, options: .regularExpression) {
        var surface = String(tei[facsimile])
        tei.removeSubrange(facsimile)
        surface = surface.replacingOccurrences(of: "<facsimile>", with: "").replacingOccurrences(of: "</facsimile>", with: "")
        surface = surface.replacingOccurrences(of: #"url="[^"]*""#, with: "url=\"\(image)\"", options: .regularExpression)
        surfaces += surface
      }
      // The image's break and the side's, folded into one.
      tei = tei.replacingOccurrences(of: #"<pb\b[^>]*facs="[^"]*"[^>]*/>\s*"#, with: "", options: .regularExpression)
      tei = tei.replacingOccurrences(of: #"^\s*<pb n="\#(n)"/>\s*"#, with: "", options: .regularExpression)
      body += "<pb n=\"\(n)\" facs=\"\(image)\"/>\n" + tei.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }
    files["/manifest.json"] = .init(
      contentType: "application/json",
      body: Data(#"{"id":"\#(base)/manifest.json","type":"Manifest","label":{"en":["Skeat"]},"items":[\#(items.joined(separator: ","))]}"#.utf8))
    server.setFiles(files)
    let renditions = try String(contentsOf: skeat.appendingPathComponent("header.xml"), encoding: .utf8)
    let document =
      #"<TEI xmlns="http://www.tei-c.org/ns/1.0"><teiHeader><encodingDesc><tagsDecl>"# + renditions
      + "</tagsDecl></encodingDesc></teiHeader><facsimile>" + surfaces + "</facsimile><text><body>\n" + body
      + "</body></text></TEI>"
    return (server, document)
  }

  /// A JPEG's size, from its frame header (SOF0–SOF2).
  static func jpegSize(_ data: Data) -> (width: Int, height: Int)? {
    let bytes = [UInt8](data)
    var at = 2
    while at + 9 < bytes.count {
      let marker = bytes[at + 1]
      let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
      if (0xC0...0xC2).contains(marker) {
        return (Int(bytes[at + 7]) << 8 | Int(bytes[at + 8]), Int(bytes[at + 5]) << 8 | Int(bytes[at + 6]))
      }
      at += 2 + length
    }
    return nil
  }

  private func serve(_ connection: NWConnection) {
    let id = ObjectIdentifier(connection)
    let timer = makeTimeoutWorkItem(for: connection, id: id)
    let accepted: Bool = {
      stateLock.lock()
      defer { stateLock.unlock() }
      if stopped { return false }
      connections[id] = connection
      connectionTimers[id] = timer
      queue.asyncAfter(deadline: .now() + idleTimeout, execute: timer)
      return true
    }()
    guard accepted else {
      timer.cancel()
      connection.forceCancel()
      return
    }
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled:
        self?.finishConnection(id: id)
      default:
        break
      }
    }
    connection.start(queue: queue)
    receiveHeaders(on: connection, id: id, buffer: Data())
  }

  private func makeTimeoutWorkItem(for connection: NWConnection, id: ObjectIdentifier) -> DispatchWorkItem {
    DispatchWorkItem { [weak self, weak connection] in
      self?.finishConnection(id: id)
      connection?.forceCancel()
    }
  }

  /// Replaces the connection's active deadline atomically; returns `false` if
  /// the server was stopped or the connection already finished.
  @discardableResult
  private func armConnectionTimer(
    for connection: NWConnection, id: ObjectIdentifier, timeout: TimeInterval
  ) -> Bool {
    let timer = makeTimeoutWorkItem(for: connection, id: id)
    let (armed, previous): (Bool, DispatchWorkItem?) = {
      stateLock.lock()
      defer { stateLock.unlock() }
      guard !stopped, connections[id] != nil else { return (false, nil) }
      let old = connectionTimers.updateValue(timer, forKey: id)
      queue.asyncAfter(deadline: .now() + timeout, execute: timer)
      return (true, old)
    }()
    previous?.cancel()
    if !armed {
      timer.cancel()
    }
    return armed
  }

  /// Idempotent connection cleanup: removes tracked connection & timer and
  /// cancels any pending deadline.
  private func finishConnection(id: ObjectIdentifier) {
    let timer: DispatchWorkItem? = {
      stateLock.lock()
      defer { stateLock.unlock() }
      connections.removeValue(forKey: id)
      return connectionTimers.removeValue(forKey: id)
    }()
    timer?.cancel()
  }

  /// Accumulates TCP chunks until the full HTTP header terminator (`\r\n\r\n`)
  /// arrives or the bounded header limit is exceeded. Keeps the deadline armed
  /// continuously through `sendRawResponse` until `.contentProcessed`.
  private func receiveHeaders(on connection: NWConnection, id: ObjectIdentifier, buffer: Data) {
    let remaining = Self.maxHeaderBytes - buffer.count + 1
    connection.receive(minimumIncompleteLength: 1, maximumLength: max(1, remaining)) { [weak self] data, _, isComplete, error in
      guard let self else {
        connection.forceCancel()
        return
      }
      if error != nil {
        self.finishConnection(id: id)
        connection.forceCancel()
        return
      }
      var accumulated = buffer
      if let data, !data.isEmpty {
        accumulated.append(data)
      }
      if let delimiterRange = accumulated.range(of: Self.headerDelimiter) {
        let headerData = accumulated.subdata(in: 0..<delimiterRange.lowerBound)
        self.respond(to: headerData, on: connection, id: id)
        return
      }
      if accumulated.count > Self.maxHeaderBytes {
        self.sendRawResponse(
          status: "431 Request Header Fields Too Large",
          contentType: "text/plain",
          body: Data("Request headers too large".utf8),
          on: connection,
          id: id)
        return
      }
      if isComplete {
        if accumulated.isEmpty {
          self.finishConnection(id: id)
          connection.cancel()
        } else {
          self.sendRawResponse(
            status: "400 Bad Request",
            contentType: "text/plain",
            body: Data("Incomplete HTTP request".utf8),
            on: connection,
            id: id)
        }
        return
      }
      self.receiveHeaders(on: connection, id: id, buffer: accumulated)
    }
  }

  private func respond(to headerData: Data, on connection: NWConnection, id: ObjectIdentifier) {
    let request = String(decoding: headerData, as: UTF8.self)
    let firstLine = request.components(separatedBy: "\r\n").first ?? request
    let parts = firstLine.split(separator: " ", maxSplits: 2)
    guard parts.count >= 2 else {
      sendRawResponse(
        status: "400 Bad Request", contentType: "text/plain", body: Data("Bad request".utf8),
        on: connection, id: id)
      return
    }
    let target = String(parts[1])
    let path = String(target.split(separator: "?", maxSplits: 1).first ?? "/")
    let files = snapshotFiles()
    let file = files[path] ?? files.first { key, _ in key.hasSuffix("*") && path.hasPrefix(String(key.dropLast())) }?.value
    let status = file == nil ? "404 Not Found" : "200 OK"
    let body = file?.body ?? Data("Not found".utf8)
    sendRawResponse(
      status: status, contentType: file?.contentType ?? "text/plain", body: body,
      on: connection, id: id)
  }

  private func sendRawResponse(
    status: String, contentType: String, body: Data, on connection: NWConnection, id: ObjectIdentifier
  ) {
    // Keep a response-completion deadline armed until `.contentProcessed` fires
    // so a backpressured client that stops reading cannot retain connections.
    guard armConnectionTimer(for: connection, id: id, timeout: responseTimeout) else {
      connection.forceCancel()
      return
    }
    var head = "HTTP/1.1 \(status)\r\n"
    head += "Content-Type: \(contentType)\r\n"
    head += "Access-Control-Allow-Origin: *\r\n"
    head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    connection.send(
      content: Data(head.utf8) + body,
      completion: .contentProcessed { [weak self] error in
        self?.finishConnection(id: id)
        if error != nil {
          connection.forceCancel()
        } else {
          connection.cancel()
        }
      })
  }

  /// Resumes a continuation once, whatever states follow.
  private final class Resumed: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      if done { return false }
      done = true
      return true
    }
  }
}
