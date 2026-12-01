// swiftc -parse-as-library Sources/ModelDownload.swift Sources/NetworkRecovery.swift Verification/ModelDownloadChecks.swift -o /tmp/YujiDownloadChecks
import CryptoKit
import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

final class FixtureConnection: URLProtocol {
  static var payload = Data()
  static var cutoff: Int?
  static var acceptsRanges = true
  static var statusCode: Int?
  static var chunked = false
  static var chunkSize = 512
  static var onData: ((Int) -> Void)?
  static var requests: [URLRequest] = []

  private var stopped = false

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.requests.append(request)
    let url = request.url!
    let size = Self.payload.count
    if let code = Self.statusCode {
      client?.urlProtocol(
        self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
        cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    if let cutoff = Self.cutoff, cutoff < size {
      let code = Self.acceptsRanges ? 206 : 200
      let headers = Self.acceptsRanges
        ? [
          "Accept-Ranges": "bytes", "Content-Range": "bytes 0-\(cutoff - 1)/\(size)",
          "Content-Length": "\(cutoff)",
        ]
        : ["Content-Length": "\(size)"]
      client?.urlProtocol(
        self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!,
        cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(Self.payload.prefix(cutoff)))
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
        self.client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
      }
      return
    }
    if let range = request.value(forHTTPHeaderField: "Range"), Self.acceptsRanges {
      let start = Int(range.dropFirst("bytes=".count).split(separator: "-").first!)!
      let headers = [
        "Accept-Ranges": "bytes", "Content-Range": "bytes \(start)-\(size - 1)/\(size)",
        "Content-Length": "\(size - start)",
      ]
      stream(
        HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)!,
        Data(Self.payload.suffix(size - start)))
    } else {
      let headers = ["Accept-Ranges": "bytes", "Content-Length": "\(size)"]
      stream(
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!,
        Self.payload)
    }
  }

  private func stream(_ response: HTTPURLResponse, _ data: Data) {
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    guard Self.chunked else {
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    var sent = 0
    func push() {
      if stopped { return }
      if sent >= data.count {
        client?.urlProtocolDidFinishLoading(self)
        return
      }
      let end = min(sent + Self.chunkSize, data.count)
      client?.urlProtocol(self, didLoad: data.subdata(in: sent..<end))
      sent = end
      Self.onData?(sent)
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { push() }
    }
    push()
  }

  override func stopLoading() { stopped = true }
}

@main struct ModelDownloadChecks {
  @MainActor static var updates: [DownloadUpdate] = []

  static func pass(_ description: String) {
    FileHandle.standardError.write(Data("PASS \(description)\n".utf8))
  }

  static func require(_ pass: Bool, _ description: String) throws {
    if !pass { throw VoiceError(description) }
    Self.pass(description)
  }

  @MainActor static func main() async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let partial = temp.appendingPathComponent("fixture.part")
    let payload = Data((0..<4096).map { UInt8($0 % 251) })
    let digest = SHA256.hash(data: payload)
    let url = URL(string: "https://fixture.invalid/model.safetensors")!
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FixtureConnection.self]

    func download(verify: @escaping (URL) throws -> Bool = { url in
      (try? Data(contentsOf: url)).map { SHA256.hash(data: $0) == digest } ?? false
    }) -> ResumableDownload {
      ResumableDownload(
        name: "model.safetensors", label: "模型 · model.safetensors（4 KB）", url: url,
        expected: Int64(payload.count), partial: partial, verify: verify,
        report: { updates.append($0) }, configuration: config)
    }

    FixtureConnection.payload = payload
    FixtureConnection.requests = []
    FixtureConnection.cutoff = 1500
    do {
      try await download().start()
      throw VoiceError("interrupted transfer succeeded")
    } catch is URLError {
      Self.pass("interrupted transfer reports the network error")
    }
    try require(fm.fileExists(atPath: partial.path), "partial file survives interruption")
    try require(try Data(contentsOf: partial).count == 1500, "received bytes are persisted")

    FixtureConnection.cutoff = nil
    updates = []
    try await download().start()
    try require(
      FixtureConnection.requests.last?.value(forHTTPHeaderField: "Range") == "bytes=1500-",
      "next launch requests only the remaining bytes")
    try require(try Data(contentsOf: partial) == payload, "resumed transfer reassembles the file")
    let fractions = updates.compactMap(\.fraction)
    try require(
      fractions.contains(where: { $0 > 0.35 && $0 < 0.4 }), "resume reports the persisted starting progress")
    try require(fractions.last == 1, "progress reports completion")

    FixtureConnection.requests = []
    FixtureConnection.cutoff = 900
    try? fm.removeItem(at: partial)
    do { try await download().start() } catch is URLError {}
    FixtureConnection.cutoff = nil
    FixtureConnection.acceptsRanges = false
    try await download().start()
    try require(try Data(contentsOf: partial) == payload, "server without Range restarts cleanly")
    FixtureConnection.acceptsRanges = true

    FixtureConnection.requests = []
    try await download().start()
    try require(FixtureConnection.requests.isEmpty, "complete partial is reused without another request")

    let bad = download { _ in false }
    do {
      try await bad.start()
      throw VoiceError("invalid content accepted")
    } catch let error as VoiceError where error.message.contains("校验") {
      Self.pass("invalid content rejected")
    }
    try require(!fm.fileExists(atPath: partial.path), "corrupt partial is discarded")

    let recoverable: [Error] = [
      URLError(.networkConnectionLost), URLError(.notConnectedToInternet),
      URLError(.timedOut), URLError(.resourceUnavailable),
    ]
    let permanent: [Error] = [
      URLError(.cancelled), URLError(.badServerResponse), VoiceError("not a network error"),
    ]
    try require(recoverable.allSatisfy(NetworkInterruption.matches), "network errors are recoverable")
    try require(
      !permanent.contains(where: NetworkInterruption.matches), "permanent errors are not retried")

    FixtureConnection.statusCode = 503
    do {
      try await download().start()
      throw VoiceError("server error accepted")
    } catch let error as URLError {
      try require(NetworkInterruption.matches(error), "server error is retriable")
    }
    FixtureConnection.statusCode = nil
    try await download().start()
    try require(try Data(contentsOf: partial) == payload, "download recovers after server error")

    let recovery = NetworkRecovery()
    let waiting = Task { try await recovery.waitForConnection() }
    waiting.cancel()
    do {
      try await waiting.value
      throw VoiceError("network wait ignored cancellation")
    } catch is CancellationError {
      Self.pass("waiting for network can be cancelled")
    }
    recovery.close()

    // Explicit cancellation mid-download keeps the received bytes and can resume.
    FixtureConnection.requests = []
    FixtureConnection.cutoff = nil
    FixtureConnection.acceptsRanges = true
    FixtureConnection.chunked = true
    FixtureConnection.chunkSize = 256
    try? fm.removeItem(at: partial)
    var inFlight: Task<Void, Error>?
    FixtureConnection.onData = { delivered in
      if delivered >= 1024 { inFlight?.cancel() }
    }
    let first = download()
    inFlight = Task { try await first.start() }
    do {
      try await inFlight!.value
      throw VoiceError("cancellation was ignored")
    } catch is CancellationError {
      Self.pass("cancellation mid-download is propagated")
    }
    FixtureConnection.chunked = false
    FixtureConnection.onData = nil
    let kept = (try? Data(contentsOf: partial))?.count ?? -1
    try require(kept > 0 && kept < payload.count, "cancelled download keeps partial bytes")
    try await download().start()
    try require(try Data(contentsOf: partial) == payload, "download resumes after cancellation")
  }
}
