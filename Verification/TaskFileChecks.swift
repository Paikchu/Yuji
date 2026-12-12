import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

@main struct TaskFileChecks {
  static func main() async throws {
    let manager = FileManager.default
    let dir = manager.temporaryDirectory.appendingPathComponent("Yuji-File-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: dir) }
    let input = dir.appendingPathComponent("测试 # 1.txt")
    let data = Data("test content".utf8)
    try data.write(to: input)
    try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: input.path)
    let before = try manager.attributesOfItem(atPath: input.path)
    let source = TaskFile(path: input.path)
    let collision = dir.appendingPathComponent("测试 # 1 - 处理后.txt")
    let link = dir.appendingPathComponent("测试 # 1 - 处理后 2.txt")
    try Data("kept".utf8).write(to: collision)
    try manager.createSymbolicLink(at: link, withDestinationURL: input)
    func run(_ file: TaskFile) async throws -> TaskFile.Result {
      try await file.export(suffix: "txt", progress: { _ in }) { copy in
        guard copy == data else { throw VoiceError("Unexpected file") }
        return copy
      }
    }
    let result = try await run(source)
    let bytes = try Data(contentsOf: result.url)
    precondition(bytes == data && result.bytes == data.count)
    precondition(result.url.lastPathComponent == "测试 # 1 - 处理后 3.txt")
    let second = try await run(source)
    precondition(second.url != result.url)
    let after = try manager.attributesOfItem(atPath: input.path)
    let original = try Data(contentsOf: input)
    let prior = try Data(contentsOf: collision)
    let destination = try manager.destinationOfSymbolicLink(atPath: link.path)
    precondition(data == original && prior == Data("kept".utf8) && destination == input.path)
    for key: FileAttributeKey in [.modificationDate, .systemFileNumber, .posixPermissions] {
      precondition((after[key] as! NSObject).isEqual(before[key]))
    }
    print("PASS original bytes, metadata, collisions and symbolic link destinations preserved")

    let bad = dir.appendingPathComponent("corrupted.txt")
    try Data("not an image".utf8).write(to: bad)
    let replaced = dir.appendingPathComponent("changed.txt")
    try data.write(to: replaced)
    let old = TaskFile(path: replaced.path)
    try data.write(to: replaced, options: .atomic)
    let originalNames = try manager.contentsOfDirectory(atPath: dir.path).sorted()
    for invalid in [TaskFile(path: dir.path), TaskFile(path: link.path), TaskFile(path: bad.path), old] {
      do { _ = try await run(invalid); fatalError("Unexpected export for \(invalid.url)") }
      catch is VoiceError {}
    }
    let cancelled = Task { try await run(source) }
    cancelled.cancel()
    do { _ = try await cancelled.value; fatalError("Cancelled export succeeded") }
    catch is CancellationError {}
    let finalNames = try manager.contentsOfDirectory(atPath: dir.path).sorted()
    precondition(finalNames == originalNames && finalNames.allSatisfy { !$0.hasPrefix(".yuji-") })
    print("PASS links, folders, unexpected data, replacement and cancellation rejected")
  }
}
