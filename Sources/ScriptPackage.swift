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
    let source = package.sourceURL
    guard source.scheme == "https", source.host == "files.pythonhosted.org" else {
      throw PackageError.response
    }
    let addresses = await Self.addresses()
    try Task.checkCancellation()
    guard !addresses.isEmpty else { throw PackageError.download }

    // This disposable process only sees fixed catalog arguments, empty stdin and an anonymous
    // output file. No generated code or user document ever runs in the network sandbox.
    let fetch = Process()
    fetch.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    fetch.arguments = [
      "-p", Self.networkSandbox, "/usr/bin/curl", "-q", "--cacert", "/private/etc/ssl/cert.pem",
      "--proto", "=https", "--noproxy", "*", "--resolve", "files.pythonhosted.org:443:" + addresses,
      "--silent", "--fail", "--connect-timeout", "15", "--max-time", "60",
      "--max-filesize", String(package.byteCount), "--write-out", "%{http_code}", "--url", source.absoluteString,
    ]
    fetch.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
    fetch.environment = [:]
    fetch.standardInput = FileHandle.nullDevice
    fetch.standardError = FileHandle.nullDevice
    guard let tmp = tmpfile() else { throw PackageError.download }
    defer { fclose(tmp) }
    let output = FileHandle(fileDescriptor: fileno(tmp), closeOnDealloc: false)
    fetch.standardOutput = output
    do { try fetch.run() } catch { throw PackageError.download }
    defer { if fetch.isRunning { kill(fetch.processIdentifier, SIGKILL) } }
    let deadline = ContinuousClock.now + .seconds(65)
    var last: Int64 = 0
    while fetch.isRunning {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw PackageError.download }
      var info = stat()
      guard fstat(output.fileDescriptor, &info) == 0 else { throw PackageError.download }
      guard info.st_size <= package.byteCount + 3 else { throw PackageError.size }
      if info.st_size > last, info.st_size < package.byteCount {
        last = info.st_size
        progress(Double(last) / Double(package.byteCount))
      }
      try await Task.sleep(for: .milliseconds(35))
    }
    try Task.checkCancellation()
    guard fetch.terminationReason == .exit, fetch.terminationStatus == 0 else { throw PackageError.download }
    // curl does not follow redirects. Accept only the 200 response and the exact pinned wheel.
    try output.seek(toOffset: 0)
    guard let body = try output.read(upToCount: package.byteCount + 4),
      body.suffix(3) == Data("200".utf8) else { throw PackageError.response }
    let data = Data(body.dropLast(3))
    try package.verify(data)
    progress(1)
    try Task.checkCancellation()
    return data
  }

  private static let networkSandbox = """
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow process-exec (literal "/usr/bin/curl"))
    (allow file-read* file-map-executable (subpath "/usr/lib") (subpath "/System/Library"))
    (allow file-read* (literal "/dev/null") (literal "/dev/urandom")
      (literal "/private/etc/ssl/cert.pem") (literal "/private/etc/ssl/openssl.cnf"))
    (allow network-outbound (remote tcp "*:443"))
    """

  // Resolve the sole permitted host without exposing system DNS services to the child.
  // curl still checks the server certificate against the original host name.
  private static func addresses() async -> String {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        var addresses: UnsafeMutablePointer<addrinfo>?
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG
        guard getaddrinfo("files.pythonhosted.org", nil, &hints, &addresses) == 0,
          let first = addresses else { continuation.resume(returning: ""); return }
        defer { freeaddrinfo(first) }
        var values: [String] = []
        while let address = addresses?.pointee {
          addresses = address.ai_next
          var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
          if getnameinfo(address.ai_addr, address.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            values.append(address.ai_family == AF_INET6 ? "[" + ip + "]" : ip)
          }
        }
        continuation.resume(returning: values.joined(separator: ","))
      }
    }
  }
}
