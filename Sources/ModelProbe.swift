import Foundation
import MLX
import MLXLLM
import MLXLMCommon

enum SpeechTokenizer {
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
    bpe["merges"] = try String(
      contentsOf: folder.appendingPathComponent("merges.txt"), encoding: .utf8
    )
    .components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("#") }
    template["model"] = bpe
    try JSONSerialization.data(withJSONObject: template).write(to: target, options: .atomic)
  }
}

enum ModelProbe {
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
    try role.checkConfig(in: folder)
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
      let model = try await LLMModelFactory.shared.loadContainer(
        configuration: ModelConfiguration(directory: folder))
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
