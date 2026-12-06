import XCTest

@testable import PushNotificationsCore

final class ImageDownloaderTests: XCTestCase {
  private var dir: URL!
  private var downloader: ImageDownloader!

  override func setUp() {
    super.setUp()
    StubURLProtocol.reset()
    dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("pn-tests-\(UUID().uuidString)", isDirectory: true)
    downloader = ImageDownloader(directory: dir, configuration: StubURLProtocol.configuration())
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: dir)
    StubURLProtocol.reset()
    super.tearDown()
  }

  private func get(
    _ url: String, timeout: TimeInterval = 5, maxBytes: Int64 = 1024, httpsOnly: Bool = true
  ) async -> URL? {
    await downloader.download(url: url, timeout: timeout, maxBytes: maxBytes, httpsOnly: httpsOnly)
  }

  func testHttpRejectedWhenHttpsOnly() async {
    StubURLProtocol.set("http://img.test/a.png", .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: [tinyPNG]))
    let r = await get("http://img.test/a.png")
    XCTAssertNil(r)
    XCTAssertTrue(StubURLProtocol.requested.isEmpty, "must not even request a non-https url")
  }

  func testHttpAllowedWhenNotHttpsOnly() async {
    StubURLProtocol.set("http://img.test/a.png", .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: [tinyPNG]))
    let r = await get("http://img.test/a.png", httpsOnly: false)
    XCTAssertNotNil(r)
  }

  func testNonHttpSchemeRejectedEvenWhenNotHttpsOnly() async {
    let r = await get("ftp://img.test/a.png", httpsOnly: false)
    XCTAssertNil(r)
  }

  func testMalformedUrlReturnsNil() async {
    let a = await get("not a url")
    let b = await get("")
    let c = await get("https://")
    XCTAssertNil(a)
    XCTAssertNil(b)
    XCTAssertNil(c)
  }

  func testNotFoundReturnsNil() async {
    StubURLProtocol.set("https://img.test/missing.png", .respond(status: 404, headers: ["Content-Type": "image/png"], chunks: [tinyPNG]))
    let r = await get("https://img.test/missing.png")
    XCTAssertNil(r)
  }

  func testDeclaredOversizeReturnsNil() async {
    StubURLProtocol.set(
      "https://img.test/big.png",
      .respond(status: 200, headers: ["Content-Type": "image/png", "Content-Length": "5000"], chunks: [Data(count: 5000)]))
    let r = await get("https://img.test/big.png", maxBytes: 1000)
    XCTAssertNil(r)
  }

  func testUndeclaredOversizeReturnsNil() async {
    let chunk = Data(count: 600)
    StubURLProtocol.set(
      "https://img.test/stream.png",
      .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: [chunk, chunk]))
    let r = await get("https://img.test/stream.png", maxBytes: 1000)
    XCTAssertNil(r)
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    XCTAssertTrue(leftovers.isEmpty, "no partial file kept: \(leftovers)")
  }

  func testTimeoutReturnsNil() async {
    StubURLProtocol.set("https://img.test/slow.png", .hang)
    let start = Date()
    let r = await get("https://img.test/slow.png", timeout: 0.5)
    XCTAssertNil(r)
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
  }

  func testRedirectToHttpRejectedWhenHttpsOnly() async {
    StubURLProtocol.set("https://img.test/r.png", .redirect(to: "http://img.test/a.png"))
    StubURLProtocol.set("http://img.test/a.png", .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: [tinyPNG]))
    let r = await get("https://img.test/r.png")
    XCTAssertNil(r)
    XCTAssertFalse(StubURLProtocol.requested.contains("http://img.test/a.png"))
  }

  func testRedirectToHttpsFollowed() async {
    StubURLProtocol.set("https://img.test/r.png", .redirect(to: "https://cdn.test/a.png"))
    StubURLProtocol.set("https://cdn.test/a.png", .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: [tinyPNG]))
    let r = await get("https://img.test/r.png")
    XCTAssertNotNil(r)
  }

  func testSuccessWritesFileWithExtensionFromSignature() async throws {
    StubURLProtocol.set("https://img.test/pic", .respond(status: 200, headers: ["Content-Type": "image/jpeg; charset=binary"], chunks: [tinyPNG]))
    let rOpt = await get("https://img.test/pic")
    let r = try XCTUnwrap(rOpt)
    // The extension comes from the content signature, not the declared MIME.
    XCTAssertEqual(r.pathExtension, "png")
    XCTAssertEqual(r.deletingLastPathComponent().standardizedFileURL.path, dir.standardizedFileURL.path)
    XCTAssertEqual(try Data(contentsOf: r), tinyPNG)

    // No cache: the same url is fetched again into a file of its own, so
    // deleting one result never breaks another.
    let before = StubURLProtocol.requested.count
    let againOpt = await get("https://img.test/pic")
    let again = try XCTUnwrap(againOpt)
    XCTAssertNotEqual(again, r)
    XCTAssertEqual(StubURLProtocol.requested.count, before + 1)
    try FileManager.default.removeItem(at: r)
    XCTAssertEqual(try Data(contentsOf: again), tinyPNG)
  }

  func testExtensionFromUrlWhenMimeUnknown() async throws {
    StubURLProtocol.set("https://img.test/a.gif?x=1", .respond(status: 200, headers: ["Content-Type": "application/octet-stream"], chunks: [Data("GIF89a....".utf8)]))
    let rOpt = await get("https://img.test/a.gif?x=1")
    let r = try XCTUnwrap(rOpt)
    XCTAssertEqual(r.pathExtension, "gif")
  }

  func testExtensionSniffedWhenMimeAndUrlUnknown() async throws {
    StubURLProtocol.set("https://img.test/blob", .respond(status: 200, headers: [:], chunks: [tinyPNG]))
    let rOpt = await get("https://img.test/blob")
    let r = try XCTUnwrap(rOpt)
    XCTAssertEqual(r.pathExtension, "png")
  }

  func testUnidentifiableTypeReturnsNil() async {
    StubURLProtocol.set("https://img.test/blob", .respond(status: 200, headers: ["Content-Type": "text/html"], chunks: [Data("<html>".utf8)]))
    let r = await get("https://img.test/blob")
    XCTAssertNil(r)
  }

  func testEmptyBodyReturnsNil() async {
    StubURLProtocol.set("https://img.test/empty.png", .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: []))
    let r = await get("https://img.test/empty.png")
    XCTAssertNil(r)
  }

  // MARK: - Content sniffing

  private func files() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
  }

  func testHtmlBodyWithImageMimeAndUrlReturnsNilAndSavesNothing() async {
    StubURLProtocol.set(
      "https://img.test/photo.jpg",
      .respond(status: 200, headers: ["Content-Type": "image/jpeg"], chunks: [Data("<!doctype html><html></html>".utf8)]))
    let r = await get("https://img.test/photo.jpg")
    XCTAssertNil(r)
    XCTAssertTrue(files().isEmpty, "nothing saved: \(files())")
  }

  func testUnsupportedImageTypeIsRejected() async {
    // HEIC is not in the accepted set (JPEG, PNG, GIF).
    var heic = Data([0, 0, 0, 0x18])
    heic.append(Data("ftypheic".utf8))
    heic.append(Data(count: 16))
    StubURLProtocol.set("https://img.test/a.heic", .respond(status: 200, headers: ["Content-Type": "image/heic"], chunks: [heic]))
    let r = await get("https://img.test/a.heic")
    XCTAssertNil(r)
    XCTAssertTrue(files().isEmpty)
  }

  func testSignatureDetection() {
    XCTAssertEqual(ImageDownloader.imageType(of: Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10])), "jpg")
    XCTAssertEqual(ImageDownloader.imageType(of: tinyPNG), "png")
    XCTAssertEqual(ImageDownloader.imageType(of: Data("GIF87a..".utf8)), "gif")
    XCTAssertEqual(ImageDownloader.imageType(of: Data("GIF89a..".utf8)), "gif")
    XCTAssertNil(ImageDownloader.imageType(of: Data("<html>".utf8)))
    XCTAssertNil(ImageDownloader.imageType(of: Data([0xFF, 0xD8])))
    XCTAssertNil(ImageDownloader.imageType(of: Data()))
  }

  // MARK: - Stale sweep

  private func makeFile(_ name: String, age: TimeInterval, now: Date) throws -> URL {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let u = dir.appendingPathComponent(name)
    try tinyPNG.write(to: u)
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: u.path)
    return u
  }

  func testSweepDeletesOnlyStaleFilesOfThisDownloader() throws {
    let now = Date()
    let stale = try makeFile("push_notifications_img_old.png", age: 2 * 3600, now: now)
    let fresh = try makeFile("push_notifications_img_fresh.png", age: 60, now: now)
    let other = try makeFile("unrelated.png", age: 30 * 24 * 3600, now: now)
    ImageDownloader.sweepStale(directory: dir, now: now)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
  }

  func testSweepOnMissingDirectoryDoesNotThrow() {
    ImageDownloader.sweepStale(directory: dir.appendingPathComponent("nope"), now: Date())
  }

  func testDownloadSweepsStaleFiles() async throws {
    let old = try makeFile("push_notifications_img_expired.png", age: 2 * 3600, now: Date())
    StubURLProtocol.set("https://img.test/new.png", .respond(status: 200, headers: ["Content-Type": "image/png"], chunks: [tinyPNG]))
    let rOpt = await get("https://img.test/new.png")
    let r = try XCTUnwrap(rOpt)
    XCTAssertTrue(FileManager.default.fileExists(atPath: r.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
  }
}
