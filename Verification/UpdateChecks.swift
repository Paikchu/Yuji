// swiftc -parse-as-library Sources/UpdateModels.swift Verification/UpdateChecks.swift -o /tmp/YujiUpdateChecks
import CryptoKit
import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
final class BrokenConnection: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
  }
  override func stopLoading() {}
}
@main struct UpdateChecks {
  static func require(_ pass: Bool, _ description: String) throws {
    if !pass { throw VoiceError(description) }
    print("PASS", description)
  }
  static func main() async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let source = temp.appendingPathComponent("bundled")
    let folder = temp.appendingPathComponent("store")
    let names = [
      "Speech/model.safetensors", "Speech/tokenizer.json", "Writer/model.safetensors",
      "Writer/tokenizer.json",
    ]
    var files: [[String: Any]] = []
    for name in names {
      let bytes = Data(("fixture:" + name).utf8)
      let dest = source.appendingPathComponent(name)
      try fm.createDirectory(
        at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try bytes.write(to: dest)
      files.append([
        "path": name, "bytes": bytes.count,
        "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
        "url": "https://huggingface.co/fixture",
      ])
    }
    func manifest(_ list: [[String: Any]]) throws -> Data {
      try JSONSerialization.data(
        withJSONObject: ["schema": 1, "files": list], options: .sortedKeys)
    }
    let data = try manifest(files)
    let priv = Curve25519.Signing.PrivateKey()
    let payload = try JSONSerialization.data(withJSONObject: [
      "schema": 1, "version": "1.10.0", "minimumSystemVersion": "15.0", "downloadBytes": 1024,
      "models": data.base64EncodedString(),
    ])
    let signature = try priv.signature(for: payload)
    func envelope(_ bytes: Data) throws -> Data {
      try JSONSerialization.data(withJSONObject: [
        "payload": bytes.base64EncodedString(), "signature": signature.base64EncodedString(),
      ])
    }
    let valid = try UpdateCatalog.verified(envelope(payload), key: priv.publicKey.rawRepresentation)
    try require(
      valid.version.compare("1.9.9", options: .numeric) == .orderedDescending,
      "numerical version order")
    do {
      _ = try UpdateCatalog.verified(
        envelope(payload + Data([32])), key: priv.publicKey.rawRepresentation)
      throw VoiceError("tampered catalog accepted")
    } catch let e as VoiceError where e.message.contains("签名") {
      print("PASS tampered signature rejected")
    }
    let store = UpdateModels(directory: folder)
    let installed = try await store.prepare(
      data, source: source, release: valid.release, approve: { _ in false }, status: { _ in })
    try require(
      try Data(contentsOf: installed.appendingPathComponent(names[0]))
        == Data(("fixture:" + names[0]).utf8), "reuse bundled model offline")
    try fm.removeItem(at: source)
    let again = try await store.prepare(
      data, source: source, release: valid.release, approve: { _ in false }, status: { _ in })
    try require(again == installed, "reuse persistent store after full app removal")
    var changed = files
    changed[0]["sha256"] = String(repeating: "0", count: 64)
    do {
      _ = try await store.prepare(
        manifest(changed), source: installed, release: valid.release, approve: { _ in false },
        status: { _ in })
      throw VoiceError("cancelled model installed")
    } catch is CancellationError { print("PASS cancelled model upgrade") }
    try require(
      fm.fileExists(atPath: installed.appendingPathComponent(names[0]).path),
      "previous model survives cancellation")
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.protocolClasses = [BrokenConnection.self]
    let broken = UpdateModels(directory: folder, network: URLSession(configuration: sessionConfig))
    let changedData = try manifest(changed)
    do {
      _ = try await broken.prepare(
        changedData, source: installed, release: valid.release, approve: { _ in true },
        status: { _ in })
      throw VoiceError("interrupted transfer installed")
    } catch let error as URLError where error.code == .networkConnectionLost {
      print("PASS interrupted download")
    }
    try require(
      !fm.fileExists(atPath: ModelLocation.store(changedData, under: folder).path),
      "unverified model set was never committed")
    try require(
      try Data(contentsOf: installed.appendingPathComponent(names[0]))
        == Data(("fixture:" + names[0]).utf8),
      "trusted model remains intact after network interruption")
    changed[0]["path"] = "Speech/../../bad"
    do {
      _ = try ModelInventory.read(manifest(changed))
      throw VoiceError("invalid path accepted")
    } catch let e as VoiceError where e.message.contains("清单") {
      print("PASS invalid model path rejected")
    }
  }
}
