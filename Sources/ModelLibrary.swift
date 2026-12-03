import CryptoKit
import Foundation

enum ModelRole: String, Codable, CaseIterable {
  case speech = "Speech"
  case writer = "Writer"
  var title: String { self == .speech ? "语音识别" : "文字整理与翻译" }

  func checkConfig(in folder: URL) throws {
    let data = try Data(contentsOf: folder.appendingPathComponent("config.json"))
    let config = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let type = config?["model_type"] as? String ?? ""
    switch self {
    case .speech:
      guard type == "qwen3_asr",
        !(try JSONDecoder().decode(Qwen3ASRConfig.self, from: data)).isForcedAligner
      else { throw VoiceError("语音识别需要 MLX Qwen3-ASR 模型。") }
    case .writer:
      guard type == "qwen3" else { throw VoiceError("文字整理与翻译需要 MLX Qwen3 指令模型。") }
    }
  }
}

struct LibraryModel: Codable, Hashable, Identifiable {
  var name: String
  let role: ModelRole
  var repository: String?
  var revision: String?
  var folder: String?

  // Labels are editable without invalidating the downloaded files.
  var id: String {
    let source = [role.rawValue, repository ?? "", revision ?? "", folder ?? ""].joined(
      separator: "\n")
    return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
  }
  var location: URL { ModelLibrary.root.appendingPathComponent(id) }
  func validate() throws {
    guard !name.isEmpty else { throw VoiceError("请为模型填写名称。") }
    if let folder, folder.hasPrefix("/"), repository == nil, revision == nil { return }
    guard folder == nil,
      repository?.range(
        of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*$"#,
        options: .regularExpression) != nil,
      revision?.range(of: #"^[a-f0-9]{40}$"#, options: .regularExpression) != nil
    else { throw VoiceError("模型「\(name)」需要本地绝对目录，或 Hugging Face 仓库名和 40 位提交编号。") }
  }
}

enum ModelLibrary {
  static let root = ModelLocation.root.deletingLastPathComponent().appendingPathComponent("Models")
  static let catalog = root.deletingLastPathComponent().appendingPathComponent("models.json")
  static let selection = root.deletingLastPathComponent().appendingPathComponent(
    "selected-models.json")
  private static let mergedCatalogKey = "mergedCatalogModelIDs"

  static func defaults() throws -> [LibraryModel] {
    try JSONDecoder().decode([LibraryModel].self, from: Data(contentsOf: resource("ModelCatalog")))
  }
  static func resource(_ name: String) throws -> URL {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json")
    else { throw VoiceError("安装包缺少 \(name).json。") }
    return url
  }

  static func recommendedDefault(
    for role: ModelRole, in list: [LibraryModel],
    physicalBytes: Int = MemoryProfile.shared.physicalBytes
  ) -> LibraryModel? {
    let group = list.filter { $0.role == role }
    guard role == .speech else { return group.first }
    let preferLarge = physicalBytes <= 0 || physicalBytes > 16 * 1024 * 1024 * 1024
    let keyword = preferLarge ? "Qwen3-ASR-1.7B" : "Qwen3-ASR-0.6B"
    return group.first { $0.repository?.contains(keyword) == true || $0.name.contains(keyword) }
      ?? group.first
  }

  static func legacyDefaultID(for role: ModelRole, in defaults: [LibraryModel]) -> String? {
    if let url = try? resource("YujiModels"), let data = try? Data(contentsOf: url),
      let inventory = try? ModelInventory.read(data),
      let urlString = inventory.files.first(where: {
        $0.path.hasPrefix(role.rawValue + "/") && $0.url != nil
      })?.url?.absoluteString,
      let matched = defaults.first(where: {
        guard $0.role == role, let repo = $0.repository, let rev = $0.revision else {
          return false
        }
        return urlString.hasPrefix("https://huggingface.co/\(repo)/resolve/\(rev)/")
      })
    {
      return matched.id
    }
    if role == .speech {
      return defaults.first {
        $0.role == .speech && $0.repository?.contains("Qwen3-ASR-0.6B") == true
      }?.id ?? defaults.first { $0.role == .speech }?.id
    }
    return defaults.first { $0.role == role }?.id
  }

  static func mergeCatalog(
    existing: [LibraryModel], builtIn: [LibraryModel], mergedIDs: inout Set<String>
  ) -> (entries: [LibraryModel], changed: Bool) {
    if mergedIDs.isEmpty {
      mergedIDs.formUnion(existing.map(\.id))
    }
    var result = existing
    var changed = false
    for model in builtIn {
      if !result.contains(where: { $0.id == model.id }) && !mergedIDs.contains(model.id) {
        result.append(model)
        changed = true
      }
      mergedIDs.insert(model.id)
    }
    return (result, changed)
  }

  private static func writeCatalog(_ entries: [LibraryModel]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(entries).write(to: catalog, options: .atomic)
  }

  static func entries() throws -> [LibraryModel] {
    if !FileManager.default.fileExists(atPath: catalog.path) {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: resource("ModelCatalog"), to: catalog)
      if let builtIn = try? defaults() {
        UserDefaults.standard.set(builtIn.map(\.id), forKey: mergedCatalogKey)
      }
    }
    var entries = try JSONDecoder().decode([LibraryModel].self, from: Data(contentsOf: catalog))
    if let builtIn = try? defaults() {
      var mergedIDs = Set(UserDefaults.standard.stringArray(forKey: mergedCatalogKey) ?? [])
      let beforeCount = mergedIDs.count
      let merged = mergeCatalog(existing: entries, builtIn: builtIn, mergedIDs: &mergedIDs)
      if merged.changed {
        entries = merged.entries
        try writeCatalog(entries)
      }
      if merged.changed || mergedIDs.count != beforeCount {
        UserDefaults.standard.set(Array(mergedIDs).sorted(), forKey: mergedCatalogKey)
      }
    }
    for entry in entries { try entry.validate() }
    guard Set(entries.map(\.id)).count == entries.count else { throw VoiceError("清单里有重复的模型来源。") }
    return entries
  }
  static func add(_ entry: LibraryModel) throws {
    var all = try entries()
    if all.contains(where: { $0.id == entry.id }) { return }
    all.append(entry)
    try writeCatalog(all)
  }

  static func selectedID(_ role: ModelRole) -> String? {
    guard let data = try? Data(contentsOf: selection),
      let ids = try? JSONDecoder().decode([String: String].self, from: data)
    else { return nil }
    return ids[role.rawValue]
  }
  static func select(_ models: [LibraryModel]) throws {
    let ids = Dictionary(uniqueKeysWithValues: models.map { ($0.role.rawValue, $0.id) })
    try JSONEncoder().encode(ids).write(to: selection, options: .atomic)
  }
  static func remove(_ model: LibraryModel) throws {
    let folder = model.location
    if FileManager.default.fileExists(atPath: folder.path) {
      try FileManager.default.removeItem(at: folder)
    }
    guard let data = try? Data(contentsOf: selection),
      var ids = try? JSONDecoder().decode([String: String].self, from: data),
      ids[model.role.rawValue] == model.id
    else { return }
    ids.removeValue(forKey: model.role.rawValue)
    try JSONEncoder().encode(ids).write(to: selection, options: .atomic)
  }
  static func directory(_ role: ModelRole) -> URL {
    if let key = selectedID(role) { return root.appendingPathComponent(key) }
    return ModelLocation.active().appendingPathComponent(role.rawValue)
  }
  static func installed(_ folder: URL) -> Bool {
    FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path)
      && FileManager.default.fileExists(
        atPath: folder.appendingPathComponent("tokenizer.json").path)
      && ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains {
        $0.hasSuffix(".safetensors")
      }
  }
  static var ready: Bool { ModelRole.allCases.allSatisfy { installed(directory($0)) } }
}

private struct HubSnapshot: Decodable {
  struct File: Decodable {
    struct LFS: Decodable { let sha256: String }
    let rfilename: String
    let size: Int64?
    let blobId: String?
    let lfs: LFS?
  }
  let sha: String
  let siblings: [File]
}

struct ModelAsset {
  let name: String
  let bytes: Int64
  let digest: String
  let url: URL

  func matches(_ file: URL) throws -> Bool {
    guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      Int64(size) == bytes
    else { return false }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var sha = SHA256()
    var git = Insecure.SHA1()
    if digest.count == 40 { git.update(data: Data("blob \(bytes)\0".utf8)) }
    while let data = try handle.read(upToCount: 2 << 20), !data.isEmpty {
      try Task.checkCancellation()
      if digest.count == 40 { git.update(data: data) } else { sha.update(data: data) }
    }
    let actual = digest.count == 40 ? Array(git.finalize()) : Array(sha.finalize())
    return actual.map { String(format: "%02x", $0) }.joined() == digest
  }
}

actor ModelInstaller {
  private static let network: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 30
    return URLSession(configuration: config)
  }()

  private let fm = FileManager.default

  private func checkDownload(_ response: URLResponse) throws {
    let http = response as? HTTPURLResponse
    if let http, http.statusCode == 429 { throw DownloadRateLimit(http) }
    let code = http?.statusCode
    if let code, (500..<600).contains(code) { throw URLError(.resourceUnavailable) }
    if [401, 403, 404, 410].contains(code) {
      throw VoiceError("Hugging Face 无法提供这个文件。请检查仓库是否公开、提交编号是否正确，或导入本地模型文件夹。")
    }
    guard code == 200, response.url?.scheme == "https"
    else { throw VoiceError("模型下载失败，请检查网络后重试。") }
  }

  private func copy(_ source: URL, to destination: URL) throws {
    if clonefile(source.path, destination.path, 0) != 0 {
      try fm.copyItem(at: source, to: destination)
    }
  }

  private func supported(_ name: String) -> Bool {
    guard !name.contains("/") else { return false }
    return [
      "config.json", "generation_config.json", "preprocessor_config.json", "tokenizer.json",
      "tokenizer_config.json", "special_tokens_map.json", "added_tokens.json", "vocab.json",
      "merges.txt", "chat_template.json", "chat_template.jinja", "model.safetensors.index.json",
    ].contains(name)
      || name.range(of: #"^[A-Za-z0-9_-]+\.safetensors$"#, options: .regularExpression) != nil
  }

  private func assets(_ model: LibraryModel) async throws -> [ModelAsset] {
    guard let repo = model.repository, let version = model.revision else {
      throw VoiceError("缺少仓库信息。")
    }
    let base = URL(string: "https://huggingface.co/\(repo)/resolve/\(version)/")!
    let inventory = try ModelInventory.read(Data(contentsOf: ModelLibrary.resource("YujiModels")))
    let pinned = inventory.files.filter {
      $0.path.hasPrefix(model.role.rawValue + "/") && $0.url != nil
    }
    if !pinned.isEmpty,
      pinned.allSatisfy({ $0.url?.absoluteString.hasPrefix(base.absoluteString) == true })
    {
      return pinned.compactMap { file in
        guard let url = file.url else { return nil }
        return ModelAsset(
          name: url.lastPathComponent, bytes: file.bytes, digest: file.sha256, url: url)
      }
    }
    let api = URL(
      string: "https://huggingface.co/api/models/\(repo)/revision/\(version)?blobs=true")!
    let (data, response) = try await Self.network.data(from: api)
    try checkDownload(response)
    let snapshot = try JSONDecoder().decode(HubSnapshot.self, from: data)
    guard snapshot.sha == version else { throw VoiceError("仓库返回的版本与清单不一致。") }

    return try snapshot.siblings.filter { supported($0.rfilename) }.map { file in
      guard let bytes = file.size, let hash = file.lfs?.sha256 ?? file.blobId,
        hash.range(of: #"^([a-f0-9]{40}|[a-f0-9]{64})$"#, options: .regularExpression) != nil
      else { throw VoiceError("仓库缺少文件大小或校验信息。") }
      return ModelAsset(
        name: file.rfilename, bytes: bytes, digest: hash,
        url: base.appendingPathComponent(file.rfilename))
    }
  }

  func install(
    _ model: LibraryModel, status: @escaping @MainActor (String, Double?) -> Void
  ) async throws {
    try model.validate()
    if ModelLibrary.installed(model.location) { return }
    let root = ModelLibrary.root
    let stage = root.appendingPathComponent(".install-" + UUID().uuidString)
    try fm.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: stage) }
    if let path = model.folder {
      let folder = URL(fileURLWithPath: path)
      try model.role.checkConfig(in: folder)
      let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      for file in files where supported(file.lastPathComponent) {
        try Task.checkCancellation()
        try copy(
          file.resolvingSymlinksInPath(), to: stage.appendingPathComponent(file.lastPathComponent))
      }
    } else {
      let files = try await assets(model)
      guard files.contains(where: { $0.name == "config.json" }),
        files.contains(where: { $0.name.hasSuffix(".safetensors") })
      else { throw VoiceError("仓库根目录需要 config.json 和 MLX safetensors 权重。") }
      let parts = root.appendingPathComponent(".downloads")
      try fm.createDirectory(at: parts, withIntermediateDirectories: true)
      let legacy = ModelLocation.active().appendingPathComponent(model.role.rawValue)
      for file in files.sorted(by: {
        ($0.name == "config.json" ? 0 : 1, $0.name) < ($1.name == "config.json" ? 0 : 1, $1.name)
      }) {
        try Task.checkCancellation()
        let destination = stage.appendingPathComponent(file.name)
        let saved = parts.appendingPathComponent(file.digest)
        let old = legacy.appendingPathComponent(file.name)
        if try file.matches(old) {
          try copy(old, to: destination)
        } else {
          if try !file.matches(saved) {
            let label =
              "\(model.name) · \(file.name)（\(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))）"
            let partial = parts.appendingPathComponent(file.digest + ".part")
            let download = ResumableDownload(
              name: file.name, label: label, url: file.url, expected: file.bytes,
              partial: partial, verify: { try file.matches($0) },
              report: { status($0.message, $0.fraction) })
            try await download.start()
            // Publish complete files only. Other app instances may finish the same file first.
            if rename(partial.path, saved.path) != 0 {
              throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
          }
          try fm.linkItem(at: saved, to: destination)
        }
        if file.name == "config.json" { try model.role.checkConfig(in: stage) }
      }
    }
    try model.role.checkConfig(in: stage)
    if model.role == .speech { try SpeechTokenizer.prepare(in: stage) }
    guard ModelLibrary.installed(stage) else { throw VoiceError("模型缺少分词器或权重文件。") }
    await status("正在试运行 " + model.name, nil)
    try await ModelProbe.run(model.role, folder: stage)
    try Task.checkCancellation()
    do { try fm.moveItem(at: stage, to: model.location) } catch {
      if ModelLibrary.installed(model.location) { return }
      // Repair an incomplete installation only after the replacement has passed the probe.
      guard fm.fileExists(atPath: model.location.path),
        renameatx_np(AT_FDCWD, stage.path, AT_FDCWD, model.location.path, UInt32(RENAME_SWAP)) == 0
      else { throw error }
    }
  }
}
