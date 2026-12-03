import CryptoKit
import Foundation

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

func hexDigest(_ digest: SHA256.Digest) -> String {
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
