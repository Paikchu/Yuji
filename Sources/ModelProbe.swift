import Foundation
import Hub
import Tokenizers
import MLX
import MLXLLM
import MLXLMCommon

enum SpeechTokenizer {
  private static func merges(in folder: URL) throws -> [String] {
    try String(contentsOf: folder.appendingPathComponent("merges.txt"), encoding: .utf8)
      .components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("#version: ") }
  }

  // Repair only the exact legacy filtering result, in memory. Signed and imported files stay untouched.
  static func load(from folder: URL) async throws -> Tokenizers.Tokenizer {
    let files = LanguageModelConfigurationFromHub(modelFolder: folder, hubApi: .shared)
    guard let config = try await files.tokenizerConfig else { throw VoiceError("语音分词器配置缺失。") }
    var data = try await files.tokenizerData
    if let rules = try? merges(in: folder), let existing = data["model"]["merges"].array(),
      existing.count < rules.count,
      existing.lazy.map({ $0.string() }).elementsEqual(rules.lazy.filter { !$0.hasPrefix("#") }.map { Optional($0) }),
      var root = data.dictionary(), var model = data["model"].dictionary() {
      model["merges"] = Config(rules.map { Config($0) })
      root["model"] = Config(model)
      data = Config(root)
    }
    return try PreTrainedTokenizer(tokenizerConfig: config, tokenizerData: data)
  }

  static func prepare(in folder: URL) throws {
    let target = folder.appendingPathComponent("tokenizer.json")
    if FileManager.default.fileExists(atPath: target.path) { return }
    func json(_ path: URL) throws -> [String: Any] {
      guard
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: path))
          as? [String: Any]
      else { throw VoiceError("分词器配置无效：" + path.lastPathComponent) }
      return object
    }
    let config = try json(folder.appendingPathComponent("tokenizer_config.json"))
    guard let tokens = config["added_tokens_decoder"] as? [String: [String: Any]]
    else { throw VoiceError("语音模型缺少 Qwen 分词器配置。") }
    var template = try json(ModelLibrary.resource("SpeechBPETemplate"))
    let added = try tokens.map { key, token -> (Int, [String: Any]) in
      guard let id = Int(key) else { throw VoiceError("分词器编号无效。") }
      return (id, token.merging(["id": id]) { _, value in value })
    }
    template["added_tokens"] = added.sorted { $0.0 < $1.0 }.map(\.1)
    var bpe = template["model"] as? [String: Any] ?? [:]
    bpe["vocab"] = try json(folder.appendingPathComponent("vocab.json"))
    bpe["merges"] = try merges(in: folder)
    template["model"] = bpe
    try JSONSerialization.data(withJSONObject: template).write(to: target, options: .atomic)
  }
}

enum ModelProbe {
  static func validateWriterTokenizer(in folder: URL) throws {
    guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("tokenizer.json").path),
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("tokenizer_config.json").path)
    else { throw VoiceError("文字模型缺少 tokenizer.json 或 tokenizer_config.json。") }
    let config =
      try JSONSerialization.jsonObject(
        with: Data(contentsOf: folder.appendingPathComponent("tokenizer_config.json")))
      as? [String: Any]
    guard
      config?["chat_template"] is String || config?["chat_template"] is [[String: Any]]
        || FileManager.default.fileExists(
          atPath: folder.appendingPathComponent("chat_template.jinja").path)
        || FileManager.default.fileExists(
          atPath: folder.appendingPathComponent("chat_template.json").path)
    else { throw VoiceError("文字模型缺少指令对话模板。") }
  }

  // Keep native MLX failures in a child process until the candidate passes inference.
  static func run(_ role: ModelRole, folder: URL) async throws {
    let process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--probe-model", role.rawValue, folder.path]
    let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let handle = try FileHandle(forWritingTo: log)
    defer {
      try? handle.close()
      try? FileManager.default.removeItem(at: log)
    }
    process.standardError = handle
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    while process.isRunning { try await Task.sleep(for: .milliseconds(150)) }
    guard process.terminationStatus == 0 else {
      let detail = (try? String(contentsOf: log, encoding: .utf8))?.prefix(300) ?? ""
      throw VoiceError("模型未通过\(role.title)试运行。请核对架构、权重、分词器和可用内存。\n\(detail)")
    }
  }

  static func infer(_ role: ModelRole, folder: URL) async throws {
    try await role.checkConfig(in: folder)
    switch role {
    case .speech:
      let model = try await Qwen3ASRModel.fromModelDirectory(folder)
      let tokens = [
        "<|audio_pad|>": model.config.audioTokenId,
        "<|audio_start|>": model.config.audioStartTokenId,
        "<|audio_end|>": model.config.audioEndTokenId, "<|im_end|>": 151645,
        "<|endoftext|>": 151643,
      ]
      guard tokens.allSatisfy({ model.tokenizer?.convertTokenToId($0.key) == $0.value })
      else { throw VoiceError("语音分词器与模型的音频或结束标记不匹配。") }
      _ = try model.generateSingleChunk(
        audio: MLXArray(Array(repeating: Float(0), count: 16000)), maxTokens: 2, context: "")
    case .writer:
      try validateWriterTokenizer(in: folder)
      let model = try await LLMModelFactory.shared.loadContainer(
        from: folder, using: LocalTokenizerLoader())
      let chat = ChatSession(
        model, instructions: "Answer briefly.",
        generateParameters: .init(maxTokens: 12, temperature: 0),
        additionalContext: Writer.chatContext)
      let text = Writer.cleanOutput(try await chat.respond(to: "Say OK."))
      guard !text.isEmpty else {
        throw VoiceError("模型没有生成文字。")
      }
    }
  }
}
