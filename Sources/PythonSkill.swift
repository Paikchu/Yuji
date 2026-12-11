import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PythonScript: Sendable {
  enum Format: String, Sendable {
    case jpg, png, webp, txt, md, csv, json

    var imageType: UTType? {
      switch self {
      case .jpg: .jpeg
      case .png: .png
      case .webp: .webP
      default: nil
      }
    }
  }

  let code: String
  let format: Format
  let byteLimit: Int?

  init(_ source: String, instruction: String) throws {
    var lines = source.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    if lines.count > 2, ["```python", "```py", "```"].contains(lines.first?.lowercased()),
      lines.last == "```" {
      lines.removeFirst()
      lines.removeLast()
    }
    let header = "# output: "
    guard let first = lines.first?.lowercased(), first.hasPrefix(header),
      let format = Format(rawValue: String(first.dropFirst(header.count))),
      source.utf8.count <= 24_000, !source.contains("\0"),
      lines.contains(where: { $0.hasPrefix("def process(") })
    else { throw VoiceError("未能生成功能，请说明需要的输出格式") }
    self.format = format
    code = lines.joined(separator: "\n")
    byteLimit = Self.requestedBytes(in: instruction)
  }

  static func requestedBytes(in instruction: String) -> Int? {
    let size = try! NSRegularExpression(pattern: #"(?i)(\d+(?:\.\d+)?)\s*(kb|mb|千字节|兆)(?![a-z])"#)
    let text = instruction as NSString
    guard let match = size.matches(in: instruction, range: NSRange(location: 0, length: text.length)).last,
      let value = Double(text.substring(with: match.range(at: 1))) else { return nil }
    let unit = text.substring(with: match.range(at: 2)).lowercased()
    return Int(min(100_000_000.0, value * (["mb", "兆"].contains(unit) ? 1_000_000.0 : 1000.0)))
  }

  func preflight() async throws {
    try await checkSyntax()
    guard format.imageType != nil, byteLimit != nil else { return }
    for width in [48, 1800] {
      _ = try await execute(on: Self.testPNG(width: width))
    }
  }

  // Test both branches of size-sensitive generated code without exposing any personal image.
  static func testPNG(width: Int) throws -> Data {
    let height = width * 2 / 3
    let data = NSMutableData()
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let pixels = context.data?.bindMemory(to: UInt32.self, capacity: width * height),
      let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw VoiceError("无法准备脚本测试图片") }
    var seed: UInt32 = 42
    for index in 0..<(width * height) {
      seed = seed &* 1664525 &+ 1013904223
      pixels[index] = seed | 0xff000000
    }
    guard let image = context.makeImage() else { throw VoiceError("无法创建脚本测试图片") }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { throw VoiceError("无法编码脚本测试图片") }
    return data as Data
  }

  func checkSyntax() async throws {
    _ = try await PythonSandbox.run(code, input: nil)
  }

  func execute(on copy: Data) async throws -> Data {
    let data = try await PythonSandbox.run(code, input: copy)
    try Task.checkCancellation()
    guard !data.isEmpty else { throw VoiceError("没有生成内容，未保存文件") }
    if let byteLimit, data.count >= byteLimit {
      throw VoiceError("结果未达到大小要求，未保存文件")
    }
    if let type = format.imageType {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        CGImageSourceGetType(source) as String? == type.identifier,
        CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
        (1...16384).contains(w), (1...16384).contains(h), w * h <= 64_000_000
      else { throw VoiceError("图片格式或尺寸有误，未保存文件") }
    } else {
      guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
        throw VoiceError("未能生成有效的 UTF-8 文字")
      }
      if format == .json, (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) == nil {
        throw VoiceError("生成的 JSON 无效，未保存文件")
      }
    }
    return data
  }
}

enum PythonSandbox {
  private static let launcher = "/usr/bin/sandbox-exec"
  private static let runtime = Bundle.main.bundleURL
    .appendingPathComponent("Contents/Helpers/YujiPython.app/Contents", isDirectory: true)
    .resolvingSymlinksInPath()
  private static let interpreter = runtime.appendingPathComponent("MacOS/YujiPython").path
  private static let resources = runtime.appendingPathComponent("Resources", isDirectory: true).path
  private static let outputLimit = 32_000_000
  static var available: Bool {
    FileManager.default.isExecutableFile(atPath: launcher)
      && FileManager.default.isExecutableFile(atPath: interpreter)
      && FileManager.default.isReadableFile(atPath: resources + "/lib/python313.zip")
  }

  // Fixed profile, no interpolation of instructions, model code, or Finder paths. The child
  // receives two anonymous descriptors and cannot create a file or fork another process.
  private static let profile = """
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow process-exec (literal (param "PY")))
    (allow file-read* file-map-executable (subpath (param "ROOT"))
      (subpath "/usr/lib") (subpath "/System/Library"))
    (allow file-read-metadata (literal "/dev/null") (literal "/dev/urandom"))
    (allow file-read-data (literal "/dev/urandom"))
    """

  private static let bootstrap = """
    import os, sys
    root = os.path.dirname(os.path.dirname(sys.executable))
    home = os.environ.pop("PYTHONHOME")
    if home != root + "/Resources" or sys.prefix != home:
        sys.exit(70)
    native = root + "/Frameworks"
    sys.path[:] = [home + "/lib/python313.zip", native]
    import ast, contextlib, resource, PIL
    PIL.__path__.append(native)
    for key, value in [(resource.RLIMIT_CORE, 0), (resource.RLIMIT_CPU, 10),
                       (resource.RLIMIT_FSIZE, \(outputLimit)), (resource.RLIMIT_NOFILE, 32)]:
        resource.setrlimit(key, (value, value))
    try:
        os.stat('/etc/hosts')
    except PermissionError:
        pass
    else:
        sys.exit(70)
    stream = sys.stdin.buffer
    size = int(stream.readline())
    source = stream.read(size).decode('utf-8')
    try:
        tree = ast.parse(source)
        if not any(isinstance(node, ast.FunctionDef) and node.name == 'process' for node in tree.body):
            sys.exit(71)
        compiled = compile(tree, '<skill>', 'exec')
    except (SyntaxError, ValueError):
        sys.exit(71)
    if sys.argv[1] == 'check':
        sys.stdout.buffer.write(b'OK')
        sys.exit(0)
    payload = stream.read()
    namespace = {'__name__': 'yuji_skill'}
    with contextlib.redirect_stdout(sys.stderr):
        exec(compiled, namespace)
        result = namespace['process'](payload)
    if type(result) is str:
        result = result.encode('utf-8')
    if type(result) is not bytes or len(result) > \(outputLimit):
        sys.exit(72)
    sys.stdout.buffer.write(result)
    """

  private static func anonymousFile() throws -> FileHandle {
    guard let file = tmpfile() else { throw VoiceError("无法准备文件副本") }
    defer { fclose(file) }
    let fd = fcntl(fileno(file), F_DUPFD_CLOEXEC, 3)
    guard fd >= 0 else { throw VoiceError("无法准备文件副本") }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  static func run(_ code: String, input: Data?) async throws -> Data {
    try Task.checkCancellation()
    guard FileManager.default.isExecutableFile(atPath: launcher) else {
      throw VoiceError("系统沙盒不可用，已停止运行")
    }
    guard available else {
      throw VoiceError("内置文件处理组件不完整，请重新安装语记")
    }
    let request = try anonymousFile()
    let response = try anonymousFile()
    defer { try? request.close(); try? response.close() }
    try request.write(contentsOf: Data("\(code.utf8.count)\n\(code)".utf8))
    if let input { try request.write(contentsOf: input) }
    try request.seek(toOffset: 0)

    let child = Process()
    child.executableURL = URL(fileURLWithPath: launcher)
    child.arguments = ["-D", "ROOT=" + runtime.path, "-D", "PY=" + interpreter, "-p", profile,
      interpreter, "-BsSP", "-c", bootstrap, input == nil ? "check" : "run"]
    // Set only the sealed helper's library root. Disable site, user packages, cwd and bytecode writes.
    child.environment = ["PYTHONHOME": resources]
    child.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
    child.standardInput = request
    child.standardOutput = response
    child.standardError = FileHandle.nullDevice
    try child.run()
    defer {
      if child.isRunning {
        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()
      }
    }
    let deadline = ContinuousClock.now + .seconds(15)
    while child.isRunning {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw VoiceError("处理超时，已停止") }
      var usage = proc_taskinfo()
      let count = Int32(MemoryLayout<proc_taskinfo>.size)
      if proc_pidinfo(child.processIdentifier, PROC_PIDTASKINFO, 0, &usage, count) == count,
        usage.pti_resident_size > 768_000_000 {
        throw VoiceError("处理时内存占用过高，已停止")
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    try Task.checkCancellation()
    guard child.terminationReason == .exit, child.terminationStatus == 0 else {
      switch child.terminationStatus {
      case 70: throw VoiceError("沙盒检查失败，已停止运行")
      case 71: throw VoiceError("功能有误，请重新生成")
      case 72: throw VoiceError("请将输出文件控制在 32 MB 以内")
      default: throw VoiceError("文件处理失败，未保存文件")
      }
    }
    try response.seek(toOffset: 0)
    let result = try response.read(upToCount: outputLimit + 1) ?? Data()
    guard result.count <= outputLimit, input != nil || result == Data("OK".utf8) else {
      throw VoiceError("功能验证未通过")
    }
    return result
  }
}

extension SkillFile {
  func process(_ script: PythonScript, progress: Progress = { _ in }) async throws -> Result {
    try await export(suffix: script.format.rawValue, progress: progress) { try await script.execute(on: $0) }
  }
}
