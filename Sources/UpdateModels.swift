import CryptoKit
import Darwin
import Foundation

struct UpdateCatalog: Decodable {
  let schema: Int
  let version: String
  let minimumSystemVersion: String
  let downloadBytes: Int64
  let models: Data

  private struct Envelope: Decodable {
    let payload: Data
    let signature: Data
  }
  static func verified(_ bytes: Data, key: Data) throws -> Self {
    let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
    let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    guard verifier.isValidSignature(envelope.signature, for: envelope.payload) else {
      throw VoiceError("更新签名验证失败，已停止更新。")
    }
    let record = try JSONDecoder().decode(Self.self, from: envelope.payload)
    guard record.schema == 1, record.downloadBytes > 0,
      record.version.range(
        of: #"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"#, options: .regularExpression)
        != nil
    else { throw VoiceError("此更新目录的格式不受支持。") }
    return record
  }

  var release: URL {
    URL(string: "https://github.com/Paikchu/Yuji/releases/download/v\(version)/")!
  }
}

enum UpdateNetwork {
  static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 30
    return URLSession(configuration: config)
  }()
  static func check(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.url?.scheme == "https"
    else { throw VoiceError("未能获取更新文件，请稍后重试。") }
  }
}

struct ModelInventory: Decodable {
  struct File: Decodable {
    let path: String
    let sha256: String
    let bytes: Int64
    let url: URL?
  }
  let schema: Int
  let files: [File]
  static func read(_ data: Data) throws -> Self {
    let manifest = try JSONDecoder().decode(Self.self, from: data)
    let paths = Set(manifest.files.map(\.path))
    guard manifest.schema == 1, paths.count == manifest.files.count,
      paths.isSuperset(of: [
        "Speech/model.safetensors", "Writer/model.safetensors", "Speech/tokenizer.json",
        "Writer/tokenizer.json",
      ]),
      manifest.files.allSatisfy({ file in
        file.bytes >= 0
          && file.path.range(
            of: #"^(Speech|Writer)/[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression)
            != nil
          && file.sha256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil
          && (file.url.map { $0.scheme == "https" && $0.host == "huggingface.co" }
            ?? (file.path == "Speech/tokenizer.json"))
      })
    else { throw VoiceError("模型清单不完整。") }
    return manifest
  }
}

private func hexDigest(_ digest: SHA256.Digest) -> String {
  digest.map { String(format: "%02x", $0) }.joined()
}
enum ModelLocation {
  static var root: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Yuji/ModelSets", isDirectory: true)
  }
  static func store(_ manifest: Data, under directory: URL = root) -> URL {
    directory.appendingPathComponent(hexDigest(SHA256.hash(data: manifest)), isDirectory: true)
  }
  static func active(in bundle: Bundle = .main) -> URL {
    let res = bundle.resourceURL!
    let included = res.appendingPathComponent("Models", isDirectory: true)
    if FileManager.default.fileExists(
      atPath: included.appendingPathComponent("Speech/model.safetensors").path)
    {
      return included
    }
    guard let data = try? Data(contentsOf: res.appendingPathComponent("YujiModels.json")) else {
      return included
    }
    return store(data)
  }
}

/// A complete model set is published atomically. The currently running engine
/// keeps its old set even when a download fails or a newer set is prepared.
actor UpdateModels {
  static let shared = UpdateModels()
  private let fm = FileManager.default
  private let directory: URL
  private let network: URLSession
  init(directory: URL = ModelLocation.root, network: URLSession = UpdateNetwork.session) {
    self.directory = directory
    self.network = network
  }

  private func matches(_ url: URL, _ file: ModelInventory.File) throws -> Bool {
    guard let stat = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      stat.isRegularFile == true, Int64(stat.fileSize ?? -1) == file.bytes,
      let handle = try? FileHandle(forReadingFrom: url)
    else { return false }
    defer { try? handle.close() }
    var hash = SHA256()
    while let chunk = try handle.read(upToCount: 2 << 20), !chunk.isEmpty {
      try Task.checkCancellation()
      hash.update(data: chunk)
    }
    return hexDigest(hash.finalize()) == file.sha256
  }

  func prepare(
    _ data: Data, source: URL, release: URL,
    approve: @MainActor (Int64) async -> Bool,
    status: @MainActor (String) -> Void
  ) async throws -> URL {
    let inventory = try ModelInventory.read(data)
    let final = ModelLocation.store(data, under: directory)
    let parent = final.deletingLastPathComponent()
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    var local: [String: URL] = [:]
    var allAtDestination = true
    for file in inventory.files {
      try Task.checkCancellation()
      let cached = final.appendingPathComponent(file.path)
      if try matches(cached, file) {
        local[file.path] = cached
        continue
      }
      allAtDestination = false
      let bundled = source.appendingPathComponent(file.path)
      if bundled != cached, try matches(bundled, file) { local[file.path] = bundled }
    }
    if allAtDestination { return final }
    let bytes = inventory.files.filter { local[$0.path] == nil }.reduce(Int64(0)) { $0 + $1.bytes }
    if bytes > 0, !(await approve(bytes)) { throw CancellationError() }
    let staging = parent.appendingPathComponent(
      ".preparing-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: staging) }
    for file in inventory.files {
      try Task.checkCancellation()
      let dest = staging.appendingPathComponent(file.path)
      try fm.createDirectory(
        at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let existing = local[file.path] {
        if clonefile(existing.path, dest.path, 0) != 0 { try fm.copyItem(at: existing, to: dest) }
      } else {
        await status("正在下载模型文件 \(file.path)…")
        let remote = file.url ?? release.appendingPathComponent("Yuji-speech-tokenizer.json")
        let (download, response) = try await network.download(from: remote)
        defer { try? fm.removeItem(at: download) }
        try UpdateNetwork.check(response)
        guard try matches(download, file) else { throw VoiceError("下载的模型校验失败，原版本仍可使用。") }
        try fm.moveItem(at: download, to: dest)
      }
    }
    try Task.checkCancellation()
    do { try fm.moveItem(at: staging, to: final) } catch {
      guard fm.fileExists(atPath: final.path),
        renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, final.path, UInt32(RENAME_SWAP)) == 0
      else { throw error }
    }
    return final
  }
}
