import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only fixed diagnostic messages may be sent back to the generator. Never include file content.
struct FileAuditFailure: LocalizedError {
  let reason: String
  init(_ reason: String) { self.reason = reason }
  var errorDescription: String? { "结果审计未通过，" + reason }
}

struct AuditedFile: Sendable {
  let data: Data
  let checks: [String]
}

/// The app owns these checks. A script only returns bytes and cannot mark its own work correct.
enum FileResultAudit {
  static func image(_ data: Data, type: UTType, instruction: String?, requirements: FileRequirements,
    source: ImageInfo?, inputBytes: Int, stack: ImageResultAudit.VerticalStack? = nil
  ) throws -> [String] {
    guard let image = try ImageInfo(data), image.type == type.identifier,
      let decoded = CGImageSourceCreateImageAtIndex(image.source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
      CGImageSourceGetStatusAtIndex(image.source, 0) == .statusComplete
    else { throw VoiceError("图片无法完整解码或格式不符，未保存文件") }
    try requirements.verifyImage(image, input: source)
    if let stack { return try stack.verify(decoded) }
    var checks = requirements.requiresImage ? ["图片尺寸"] : []
    if let instruction {
      checks += try ImageResultAudit.verify(instruction: instruction, requirements: requirements,
        input: source, inputBytes: inputBytes, output: image, outputBytes: data.count)
    }
    return checks
  }

  static func legacyImage(_ script: ImageScript, instruction: String, copy: Data,
    progress: SkillFile.Progress
  ) async throws -> AuditedFile {
    let data = try script.execute(on: copy)
    await progress(.auditing)
    try Task.checkCancellation()
    let requirements = try FileRequirements(instruction)
    try requirements.verifyFormat(.jpg)
    var checks = try image(data, type: .jpeg, instruction: instruction, requirements: requirements,
      source: ImageInfo(copy), inputBytes: copy.count)
    if let limit = requirements.byteLimit {
      guard data.count < limit else { throw FileAuditFailure("图片超过大小限制") }
      checks.append("文件大小上限")
    }
    return AuditedFile(data: data, checks: checks)
  }

  static func text(_ data: Data, format: PythonScript.Format, instruction: String?,
    inputs: [Data.SubSequence]
  ) async throws -> [String] {
    guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
      throw VoiceError("未能生成有效的 UTF-8 文字")
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed == "UNSUPPORTED" {
      throw VoiceError("当前功能不支持这个文件，请检查格式和指令")
    }
    if format == .json {
      guard (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
        throw VoiceError("生成的 JSON 无效，未保存文件")
      }
      return []
    }
    guard let instruction else { return [] }
    guard !trimmed.isEmpty else { throw FileAuditFailure("结果只有空白字符，未保存") }
    if format == .csv {
      // Reparse in a fresh process. The generator can change Python modules in its own interpreter.
      _ = try await PythonSandbox.run("def process(data): return data", input: data, csv: true)
      return ["CSV 引号和列数"]
    }
    return try TextResultAudit.verify(instruction: instruction, format: format, inputs: inputs, output: text)
  }
}
