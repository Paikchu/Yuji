import Foundation

struct DownloadUpdate {
  let message: String
  let fraction: Double?
}

struct DownloadRateLimit: Error {
  let retryAt: Date?

  init(_ response: HTTPURLResponse, now: Date = Date()) {
    guard let value = response.value(forHTTPHeaderField: "Retry-After")?
      .trimmingCharacters(in: .whitespaces)
    else {
      retryAt = nil
      return
    }
    if let seconds = Int(value), seconds >= 0 {
      retryAt = now.addingTimeInterval(TimeInterval(seconds))
    } else {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
      retryAt = formatter.date(from: value)
    }
  }
}

/// Downloads into a stable `.part` file. Bytes received before an interruption
/// (including a force quit or a crash) stay on disk, and the next attempt asks
/// the server only for the remainder using an HTTP Range request.
final class ResumableDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let name: String
  private let label: String
  private let url: URL
  private let expected: Int64
  private let partial: URL
  private let verify: (URL) throws -> Bool
  private let report: @MainActor (DownloadUpdate) -> Void
  private let configuration: URLSessionConfiguration
  private let fm: FileManager
  private let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    return queue
  }()

  private var session: URLSession?
  private var task: URLSessionTask?
  private var handle: FileHandle?
  private var continuation: CheckedContinuation<Void, Error>?
  private var written: Int64 = 0
  private var lastSync: Int64 = 0
  private var percent = -1
  private var cancelled = false
  private var responded = false

  init(
    name: String, label: String, url: URL, expected: Int64, partial: URL,
    verify: @escaping (URL) throws -> Bool,
    report: @escaping @MainActor (DownloadUpdate) -> Void,
    configuration: URLSessionConfiguration? = nil, fm: FileManager = .default
  ) {
    self.name = name
    self.label = label
    self.url = url
    self.expected = expected
    self.partial = partial
    self.verify = verify
    self.report = report
    self.fm = fm
    if let configuration {
      self.configuration = configuration
    } else {
      let config = URLSessionConfiguration.ephemeral
      config.requestCachePolicy = .reloadIgnoringLocalCacheData
      config.httpShouldSetCookies = false
      config.timeoutIntervalForRequest = 30
      self.configuration = config
    }
  }

  func start() async throws {
    guard expected >= 0 else { throw VoiceError("模型文件信息不完整，请重试。") }
    try Task.checkCancellation()
    // Read the size from the file handle: URL resource values can be cached and
    // would otherwise resume from a stale offset after an interruption.
    if !fm.fileExists(atPath: partial.path) { fm.createFile(atPath: partial.path, contents: nil) }
    let file = try FileHandle(forUpdating: partial)
    let size = Int64(try file.seekToEnd())
    if expected == 0 {
      defer { try? file.close() }
      try file.truncate(atOffset: 0)
      guard try verify(partial) else { throw VoiceError("空文件校验失败。") }
      return
    }
    if size == expected {
      let complete: Bool
      do { complete = try verify(partial) } catch { try? file.close(); throw error }
      if complete {
        try? file.close()
        return
      }
    }
    if size >= expected {
      try file.truncate(atOffset: 0)
      try file.seek(toOffset: 0)
    }
    written = size >= expected ? 0 : size
    handle = file
    session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    let progress = min(1, Double(written) / Double(expected))
    Task { @MainActor in
      report(DownloadUpdate(message: "\(label) · \(Int(progress * 100))%", fraction: progress))
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.addOperation { [self] in
          self.continuation = continuation
          if cancelled { finish(.failure(CancellationError())) }
          else { launch(rangeFrom: written) }
        }
      }
    } onCancel: {
      queue.addOperation { [self] in
        cancelled = true
        finish(.failure(CancellationError()))
      }
    }
  }

  private func launch(rangeFrom offset: Int64) {
    var request = URLRequest(url: url)
    if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
    guard let session else { return }
    let task = session.dataTask(with: request)
    self.task = task
    task.resume()
  }

  // All terminal paths run on the same serial queue as delegate writes.
  private func finish(_ result: Result<Void, Error>) {
    guard let continuation else { return }
    self.continuation = nil
    task = nil
    session?.invalidateAndCancel()
    session = nil
    try? handle?.close()
    handle = nil
    switch result {
    case .success: continuation.resume()
    case .failure(let error): continuation.resume(throwing: error)
    }
  }

  private func restart() throws {
    try handle?.truncate(atOffset: 0)
    try handle?.seek(toOffset: 0)
    written = 0
    lastSync = 0
    percent = -1
    responded = false
  }

  private func fail(_ error: Error, clearPartial: Bool = false) {
    if clearPartial { try? fm.removeItem(at: partial) }
    finish(.failure(error))
  }

  private static func contentRange(_ value: String?) -> (start: Int64, total: Int64)? {
    guard let value, value.hasPrefix("bytes ") else { return nil }
    let parts = value.dropFirst(6).split(separator: "/")
    guard parts.count == 2, let total = Int64(parts[1]),
      let first = parts[0].split(separator: "-").first, let start = Int64(first)
    else { return nil }
    return (start, total)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard dataTask === task else { completionHandler(.cancel); return }
    guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
      completionHandler(.cancel)
      fail(VoiceError("模型下载失败，请检查网络后重试。"), clearPartial: true)
      return
    }
    if [401, 403, 404, 410].contains(http.statusCode) {
      completionHandler(.cancel)
      fail(
        VoiceError("Hugging Face 无法提供这个文件。请检查仓库是否公开、提交编号是否正确，或导入本地模型文件夹。"),
        clearPartial: true)
      return
    }
    if (500..<600).contains(http.statusCode) {
      completionHandler(.cancel)
      fail(URLError(.resourceUnavailable))
      return
    }
    if http.statusCode == 429 {
      completionHandler(.cancel)
      fail(DownloadRateLimit(http))
      return
    }
    if http.statusCode == 416 {
      completionHandler(.cancel)
      if dataTask.originalRequest?.value(forHTTPHeaderField: "Range") != nil {
        launch(rangeFrom: 0)
      } else {
        fail(VoiceError("服务器拒绝下载文件：\(name)。请稍后重试。"))
      }
      return
    }
    if http.statusCode == 206 {
      guard let range = Self.contentRange(http.value(forHTTPHeaderField: "Content-Range")),
        range.total == expected
      else {
        completionHandler(.cancel)
        fail(VoiceError("模型下载失败，服务器返回的文件大小不一致。"), clearPartial: true)
        return
      }
      guard range.start == written || range.start == 0 else {
        completionHandler(.cancel)
        fail(VoiceError("服务器返回的续传位置不正确，请重试。"))
        return
      }
      if range.start == written {
        responded = true
        completionHandler(.allow)
        return
      }
    } else if http.statusCode != 200 {
      completionHandler(.cancel)
      fail(VoiceError("模型下载失败，请检查网络后重试。"), clearPartial: true)
      return
    }
    do { try restart() } catch {
      completionHandler(.cancel)
      fail(error)
      return
    }
    responded = true
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard dataTask === task, responded, let handle else { return }
    guard Int64(data.count) <= expected - written else {
      fail(VoiceError("模型下载超过预期大小，请重试。"), clearPartial: true)
      return
    }
    do {
      try handle.write(contentsOf: data)
      written += Int64(data.count)
      if written - lastSync >= 8 << 20 {
        try handle.synchronize()
        lastSync = written
      }
      let next = min(100, Int(100 * Double(written) / Double(expected)))
      guard next != percent else { return }
      percent = next
      let fraction = min(1, Double(written) / Double(expected))
      Task { @MainActor in
        report(DownloadUpdate(message: "\(label) · \(next)%", fraction: fraction))
      }
    } catch {
      fail(error)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard task === self.task else { return }
    do {
      try handle?.synchronize()
      try handle?.close()
      handle = nil
    } catch { fail(error); return }
    if let error {
      fail(
        (error as? URLError)?.code == .cancelled
          ? CancellationError() : error)
      return
    }
    guard written == expected else {
      fail(VoiceError("模型下载不完整：\(name)。请重试。"))
      return
    }
    do {
      guard try verify(partial) else { throw VoiceError("文件校验失败：\(name)。请重试。") }
      finish(.success(()))
    } catch {
      fail(error, clearPartial: true)
    }
  }
}
