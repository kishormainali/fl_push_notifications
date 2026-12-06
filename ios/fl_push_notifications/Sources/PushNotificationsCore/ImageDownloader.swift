import Foundation

/// Seam over [ImageDownloader] so the service extension can be tested.
public protocol ImageDownloading: AnyObject {
  /// A local file holding the image, or `nil` on any failure.
  func download(url: String, timeout: TimeInterval, maxBytes: Int64, httpsOnly: Bool) async -> URL?
}

/// Downloads notification images into a temp directory. Every failure yields
/// `nil` so callers fall back to text-only: malformed url, disallowed scheme
/// (also on redirects), non-2xx status, timeout, body over `maxBytes`
/// (declared or streamed), empty body, or bytes that are not JPEG, PNG or GIF
/// (sniffed from the content; the MIME type and URL path are not trusted).
///
/// There is no cache: an image is used for one notification, so each download
/// gets its own file and the caller deletes it once it is attached (the
/// attachment is a copy). Files that outlive a crash are swept `staleAfter`
/// seconds after their last write, at the start of the next download.
public final class ImageDownloader: ImageDownloading {
  /// Shared instance writing to `<tmp>/push_notifications_images`.
  public static let shared = ImageDownloader(
    directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("push_notifications_images", isDirectory: true))

  /// How long a leftover file lives before the next download deletes it.
  public static let staleAfter: TimeInterval = 3600

  private static let prefix = "push_notifications_img_"
  private let directory: URL
  private let configuration: URLSessionConfiguration

  public init(directory: URL, configuration: URLSessionConfiguration = .ephemeral) {
    self.directory = directory
    self.configuration = configuration
  }

  public func download(url: String, timeout: TimeInterval, maxBytes: Int64, httpsOnly: Bool) async -> URL? {
    guard let parsed = Self.parse(url) else { return fail("malformed url") }
    guard Self.isAllowed(parsed, httpsOnly: httpsOnly) else { return fail("url not allowed") }
    Self.sweepStale(directory: directory, now: Date())

    let config = configuration.copy() as! URLSessionConfiguration
    let t = max(timeout, 0.001)
    config.timeoutIntervalForRequest = t
    config.timeoutIntervalForResource = t
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.urlCache = nil

    let fetch = Fetch(maxBytes: maxBytes, httpsOnly: httpsOnly)
    let session = URLSession(configuration: config, delegate: fetch, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let result = await fetch.run(session: session, url: parsed, timeout: t)
    guard case .success(let data, _) = result else {
      if case .failure(let reason) = result { return fail(reason) }
      return nil
    }
    // Only the signature decides: a wrong MIME plus an image-looking URL
    // path must not get an HTML page saved under a `.jpg` name.
    guard let ext = Self.imageType(of: data) else {
      return fail("not a JPEG, PNG or GIF")
    }
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let file = directory.appendingPathComponent("\(Self.prefix)\(UUID().uuidString).\(ext)")
      try data.write(to: file)
      return file
    } catch {
      return fail("write failed: \(error)")
    }
  }

  private func fail(_ reason: String) -> URL? {
    NSLog("fl_push_notifications: image download skipped: \(reason)")
    return nil
  }

  // MARK: - Rules

  /// https always; http only when `httpsOnly` is false; nothing else.
  static func isAllowed(_ url: URL, httpsOnly: Bool) -> Bool {
    let scheme = url.scheme?.lowercased()
    return scheme == "https" || (!httpsOnly && scheme == "http")
  }

  static func parse(_ s: String) -> URL? {
    guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty, c.scheme != nil else {
      return nil
    }
    return c.url
  }

  /// Extension for the accepted image types, from the content signature
  /// only: JPEG (`FF D8 FF`), PNG (`89 50 4E 47`), GIF (`GIF8`). Anything
  /// else (an HTML error page served with an image MIME or `.jpg` path) is nil.
  static func imageType(of data: Data) -> String? {
    let b = [UInt8](data.prefix(4))
    if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
    if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
    if b.starts(with: Array("GIF8".utf8)) { return "gif" }
    return nil
  }

  /// Deletes this downloader's files last written more than `staleAfter`
  /// seconds before `now` (left behind by a crash). Never throws.
  static func sweepStale(
    directory: URL, now: Date, staleAfter: TimeInterval = ImageDownloader.staleAfter,
    fileManager fm: FileManager = .default
  ) {
    guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
    for name in names where name.hasPrefix(prefix) {
      let u = directory.appendingPathComponent(name)
      guard let attrs = try? fm.attributesOfItem(atPath: u.path),
        (attrs[.type] as? FileAttributeType) == .typeRegular
      else { continue }
      let date = (attrs[.modificationDate] as? Date) ?? .distantPast
      if now.timeIntervalSince(date) > staleAfter { try? fm.removeItem(at: u) }
    }
  }
}

/// One download: enforces the redirect policy, status, size cap and deadline.
private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  enum Result {
    case success(Data, String?)
    case failure(String)
  }

  private let maxBytes: Int64
  private let httpsOnly: Bool
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Result, Never>?
  private var finished = false
  private var data = Data()
  private var mime: String?
  private var failure: String?

  init(maxBytes: Int64, httpsOnly: Bool) {
    self.maxBytes = maxBytes
    self.httpsOnly = httpsOnly
  }

  func run(session: URLSession, url: URL, timeout: TimeInterval) async -> Result {
    await withCheckedContinuation { c in
      lock.lock()
      continuation = c
      lock.unlock()
      let task = session.dataTask(with: url)
      // Hard deadline for the whole transfer, independent of URLSession's.
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self, weak task] in
        task?.cancel()
        self?.finish(.failure("timeout"))
      }
      task.resume()
    }
  }

  private func finish(_ r: Result) {
    lock.lock()
    guard !finished, let c = continuation else {
      lock.unlock()
      return
    }
    finished = true
    continuation = nil
    lock.unlock()
    c.resume(returning: r)
  }

  private func reject(_ task: URLSessionTask, _ reason: String) {
    lock.lock()
    if failure == nil { failure = reason }
    lock.unlock()
    task.cancel()
    finish(.failure(reason))
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let u = request.url, ImageDownloader.isAllowed(u, httpsOnly: httpsOnly) else {
      completionHandler(nil)
      reject(task, "redirect not allowed")
      return
    }
    completionHandler(request)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      completionHandler(.cancel)
      reject(dataTask, "http \((response as? HTTPURLResponse)?.statusCode ?? -1)")
      return
    }
    if response.expectedContentLength > maxBytes {
      completionHandler(.cancel)
      reject(dataTask, "content-length over cap")
      return
    }
    lock.lock()
    mime = http.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType
    lock.unlock()
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    lock.lock()
    data.append(chunk)
    let over = Int64(data.count) > maxBytes
    lock.unlock()
    if over { reject(dataTask, "body over cap") }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    let reason = failure
    let body = data
    let type = mime
    let status = (task.response as? HTTPURLResponse)?.statusCode
    lock.unlock()
    if let reason { return finish(.failure(reason)) }
    if let error { return finish(.failure("network: \(error.localizedDescription)")) }
    guard let status, (200...299).contains(status) else {
      return finish(.failure("http \(status ?? -1)"))
    }
    if body.isEmpty { return finish(.failure("empty body")) }
    finish(.success(body, type))
  }
}
