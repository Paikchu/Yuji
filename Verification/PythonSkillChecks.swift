import Foundation
import ImageIO
import UniformTypeIdentifiers

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

@main struct PythonSkillChecks {
  static func main() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("Yuji-Python-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let input = dir.appendingPathComponent("姓名 #1.txt")
    let bytes = Data("alice\nBob\nalice".utf8)
    try bytes.write(to: input)
    let file = SkillFile(path: input.path)
    let code = """
      # output: txt
      def process(data):
          return "\\n".join(dict.fromkeys(data.decode().splitlines())).upper()
      """
    let script = try PythonScript(code, instruction: "转大写并去重")
    try await script.checkSyntax()
    var stages: [SkillFile.Stage] = []
    let result = try await file.process(script) { stage in stages.append(stage) }
    precondition(stages == [.copying, .processing, .saving])
    print("PASS file task progress tracks copy, processing and save")
    let text = try String(contentsOf: result.url, encoding: .utf8)
    precondition(text == "ALICE\nBOB" && result.url.lastPathComponent == "姓名 #1 - 处理后.txt")
    let again = try await file.process(script)
    precondition(again.url != result.url)
    print("PASS ordinary Python, file copy and duplicate output")
    // Deliberately provide the path of a disposable fixture. Actual skills never receive it.
    let marker = dir.appendingPathComponent("escape")
    let isolation = try PythonScript("""
      # output: txt
      def process(data):
          import os, socket, subprocess, errno
          assert not os.environ
          for test in [lambda: open(\(String(reflecting: input.path)), 'rb'),
                       lambda: open(\(String(reflecting: marker.path)), 'wb'),
                       lambda: os.listdir('/Users'),
                       lambda: subprocess.run(['/usr/bin/true'])]:
              try:
                  test()
              except PermissionError:
                  continue
              raise ValueError('unexpected access')
          with socket.socket() as sock:
              assert sock.connect_ex(('127.0.0.1', 1)) in (errno.EPERM, errno.EACCES)
          return 'isolated'
      """, instruction: "")
    let reply = try await isolation.execute(on: bytes)
    precondition(reply == Data("isolated".utf8) && !fm.fileExists(atPath: marker.path))
    print("PASS blocked original read, unrelated directory read, creation, subprocess, loopback connection")
    let before = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    for ext in ["../file", "command", "py", "app", "sh"] {
      precondition((try? PythonScript(code.replacingOccurrences(of: "txt", with: ext), instruction: "")) == nil)
    }
    for (kind, body, instruction) in [
      ("jpg", "return b'not a jpeg'", ""), ("json", "return 'not json'", ""),
      ("txt", "return b'x' * 1000", "小于1KB"), ("txt", "return b'x' * 32000001", ""),
      ("txt", "return open('/etc/hosts').read()", ""), ("txt", "return (", "")] {
      let invalid = try PythonScript("# output: \(kind)\ndef process(data):\n    " + body, instruction: instruction)
      do { _ = try await file.process(invalid); fatalError("Invalid result exported: \(body)") }
      catch is VoiceError {}
    }
    let long = try PythonScript("# output: txt\ndef process(data):\n    while True: pass", instruction: "")
    let task = Task { try await file.process(long) }
    try await Task.sleep(for: .milliseconds(250))
    task.cancel()
    do { _ = try await task.value; fatalError("Cancelled export") } catch is CancellationError {}
    let sleeping = try PythonScript("# output: txt\nimport time\ndef process(data):\n    time.sleep(60)\n    return data", instruction: "")
    let start = ContinuousClock.now
    do { _ = try await file.process(sleeping); fatalError("Timed out script exported a file") }
    catch let error as VoiceError {
      precondition(error.message.contains("超时") && start.duration(to: .now) < .seconds(20))
    }
    let after = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    let unchanged = try Data(contentsOf: input)
    precondition(before == after && bytes == unchanged)
    print("PASS invalid code, unsafe extensions, output validation, size limits, cancellation and original integrity")
  }
}
