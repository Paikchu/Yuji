import CryptoKit
import Foundation

// A script can name a module, never a URL, version, filename, or expected digest.
enum ScriptPackage: String, Identifiable, CaseIterable, Sendable {
  case pypdf, qrcode, charsetNormalizer = "charset_normalizer"

  var id: String { rawValue }
  var name: String { rawValue.replacingOccurrences(of: "_", with: "-") }

  private var wheel: (version: String, size: Int, directory: String, digest: String) {
    switch self {
    case .pypdf:
      ("7.3.1", 437077,
       "0c/27/855f823c6d03844599493065fe6128070150f623bd009eb1cb6c5aa9f7b3",
       "2068a8b29c28e498eb1c1fe531c53ef8f9be323252cb42fb9b3d1d3190ea91c3")
    case .qrcode:
      ("8.2", 45986,
       "dd/b8/d2d6d731733f51684bbf76bf34dab3b70a9148e8f2cef2bb544fccec681a",
       "16e64e0716c14960108e85d853062c9e8bba5ca8252c0b4d0231b9df4060ff4f")
    case .charsetNormalizer:
      ("3.5.3", 68878,
       "d2/0d/07ab8eb9b7015274353eac2add4067bde1ab1b51912bbae505392905eedd",
       "96e268b0cbda016ac519513294fcd17032264085b600abaac58b93049477e132")
    }
  }

  var version: String { wheel.version }
  var byteCount: Int { wheel.size }
  var sha256: String { wheel.digest }
  private var filename: String { "\(rawValue)-\(version)-py3-none-any.whl" }
  var sourceURL: URL {
    URL(string: "https://files.pythonhosted.org/packages/\(wheel.directory)/\(filename)")!
  }

  fileprivate func verify(_ bytes: Data) throws {
    guard bytes.count == byteCount else { throw PackageError.size }
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    guard hash == sha256 else { throw PackageError.checksum }
  }
}

private enum PackageError: LocalizedError {
  case response, size, checksum, download, install, remove

  var errorDescription: String? {
    switch self {
    case .response: "下载来源或服务器响应不符合要求，已停止下载。"
    case .size: "扩展包大小不符，未安装。请重新下载。"
    case .checksum: "扩展包校验失败，未安装。请重新下载。"
    case .download: "无法下载扩展包，请检查网络后重试。"
    case .install: "无法保存扩展包，请检查磁盘空间和写入权限。"
    case .remove: "无法移除扩展包，请检查文件权限。"
    }
  }
}

private final class PackageDownloadDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

struct ScriptPackageStorage: Sendable {
  private let directory: URL

  init(directory: URL? = nil) {
    self.directory = directory ?? FileManager.default
      .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Yuji/ScriptPackages", isDirectory: true)
  }

  private func location(_ package: ScriptPackage) -> URL {
    directory.appendingPathComponent(package.sourceURL.lastPathComponent, isDirectory: false)
  }

  private func type(at url: URL) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
  }

  // Hand the sandbox the verified bytes, so a subsequent disk change cannot replace the module.
  func verifiedData(_ package: ScriptPackage) -> Data? {
    let url = location(package)
    guard type(at: directory) == .typeDirectory, type(at: url) == .typeRegular,
      let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let bytes = try? file.read(upToCount: package.byteCount + 1),
      (try? package.verify(bytes)) != nil else { return nil }
    return bytes
  }

  func install(_ data: Data, for package: ScriptPackage) throws {
    try package.verify(data)
    try Task.checkCancellation()
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
      guard type(at: directory) == .typeDirectory else { throw PackageError.install }
      let url = location(package)
      if let kind = type(at: url), kind != .typeRegular { throw PackageError.install }
      try data.write(to: url, options: .atomic)
    } catch { throw PackageError.install }
  }

  func remove(_ package: ScriptPackage) throws {
    let url = location(package)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    guard type(at: directory) == .typeDirectory, type(at: url) == .typeRegular else { throw PackageError.remove }
    do { try FileManager.default.removeItem(at: url) }
    catch { throw PackageError.remove }
  }

  func download(_ package: ScriptPackage, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
    try Task.checkCancellation()
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpCookieStorage = nil
    config.httpCookieAcceptPolicy = .never
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 60
    let session = URLSession(configuration: config, delegate: PackageDownloadDelegate(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: package.sourceURL)
    request.httpMethod = "GET"
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    do {
      return try await withTaskCancellationHandler {
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
          http.url == package.sourceURL else { throw PackageError.response }
        let expected = package.byteCount
        guard response.expectedContentLength < 0 || response.expectedContentLength == expected else {
          throw PackageError.size
        }
        var data = Data()
        data.reserveCapacity(expected)
        for try await byte in stream {
          guard data.count < expected else { throw PackageError.size }
          data.append(byte)
          if data.count.isMultiple(of: 8192) {
            try Task.checkCancellation()
            progress(Double(data.count) / Double(expected))
          }
        }
        try Task.checkCancellation()
        try package.verify(data)
        progress(1)
        return data
      } onCancel: {
        session.invalidateAndCancel()
      }
    } catch {
      try Task.checkCancellation()
      if let failure = error as? PackageError { throw failure }
      throw PackageError.download
    }
  }
}
