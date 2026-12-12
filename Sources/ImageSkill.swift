import Foundation
import ImageIO
import UniformTypeIdentifiers

// Legacy image skills saved before Python support keep their original, non-Python interpreter.
struct ImageScript: Sendable {
  let maxEdge: Int?
  let kilobytes: Int?

  var code: String {
    (maxEdge.map { "resize(\($0))\n" } ?? "") + "jpeg(" + (kilobytes.map(String.init) ?? "") + ")"
  }

  var summary: String {
    let edge = maxEdge.map { "长边最多 \($0) 像素，" } ?? ""
    return edge + (kilobytes.map { "另存为小于 \($0) KB 的 JPG" } ?? "另存为 JPG")
  }

  init(_ source: String, instruction: String) throws {
    let invalid = VoiceError("仅支持转 JPG、限制大小和长边，请修改指令后重试")
    guard source.utf8.count < 80 else { throw invalid }
    let lines = source.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
    guard (1...2).contains(lines.count), let last = lines.last else { throw invalid }
    func parameter(_ line: String, _ name: String, range: ClosedRange<Int>) throws -> Int {
      guard let value = Int(line.dropFirst(name.count + 1).dropLast()),
        range.contains(value), line == "\(name)(\(value))" else { throw invalid }
      return value
    }
    maxEdge = lines.count == 2 ? try parameter(lines[0], "resize", range: 1...16384) : nil
    kilobytes = last == "jpeg()" ? nil : try parameter(last, "jpeg", range: 1...100000)

    // Check the model's number against explicit sizes, including mixed Chinese/English instructions.
    let sizes = try NSRegularExpression(pattern: #"(?i)([0-9]+(?:\.[0-9]+)?)\s*(kb?|mb?|千字节|兆|px|像素)(?![a-z])"#)
    let text = instruction as NSString
    for match in sizes.matches(in: instruction, range: NSRange(location: 0, length: text.length)) {
      let unit = text.substring(with: match.range(at: 2)).lowercased()
      if unit == "px" || unit == "像素" {
        guard let maxEdge, Int(text.substring(with: match.range(at: 1))) == maxEdge
        else { throw VoiceError("脚本与要求的长边尺寸不符，请修改指令后重试") }
        continue
      }
      let factor = ["mb", "m", "兆"].contains(unit) ? 1000.0 : 1.0
      guard let amount = Double(text.substring(with: match.range(at: 1))),
        let kilobytes, amount * factor == Double(kilobytes)
      else { throw VoiceError("脚本与要求的大小不符，请写明目标 KB 数") }
    }
  }
}

// Capture only file identity during voice routing. Never re-resolve the selection after recognition.
struct SkillFile: Sendable {
  private struct Stamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: Int
    let nanos: Int
    let changed: Int
    let changedNanos: Int

    init?(_ info: stat) {
      guard info.st_mode & S_IFMT == S_IFREG else { return nil }
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      modified = info.st_mtimespec.tv_sec
      nanos = info.st_mtimespec.tv_nsec
      changed = info.st_ctimespec.tv_sec
      changedNanos = info.st_ctimespec.tv_nsec
    }
  }

  let url: URL
  private let stamp: Stamp?

  init(path: String) {
    url = URL(fileURLWithPath: path, isDirectory: false)
    var info = stat()
    stamp = lstat(path, &info) == 0 ? Stamp(info) : nil
  }

  struct Result: Sendable {
    let url: URL
    let bytes: Int
  }

  enum Stage: Equatable, Sendable {
    case copying, processing, reported(Double), auditing, saving
  }
  typealias Progress = @MainActor @Sendable (Stage) -> Void

  // A nonisolated async function keeps the copy and image codecs off the UI actor.
  func process(_ script: ImageScript, progress: Progress = { _ in }) async throws -> Result {
    try await export(suffix: "jpg", progress: progress) { try script.execute(on: $0) }
  }

  func export(suffix: String, progress: Progress, transform: (Data) async throws -> Data) async throws -> Result {
    try await exportCopy(progress: progress) { copy in (suffix, try await transform(copy)) }
  }

  func exportCopy(progress: Progress, transform: (Data) async throws -> (String, Data)) async throws -> Result {
    try Task.checkCancellation()
    await progress(.copying)
    let (directory, stamp) = try openSource()
    defer { close(directory) }
    let copy = try readCopy(in: directory, expected: stamp)
    try Task.checkCancellation()
    await progress(.processing)
    let (suffix, result) = try await transform(copy)
    try Task.checkCancellation()
    await progress(.saving)
    try Task.checkCancellation()
    let output = try saveNewFile(result, suffix: suffix, in: directory, expected: stamp)
    return Result(url: output, bytes: result.count)
  }

  func additionalCopy(remaining: Int) throws -> Data {
    let (directory, stamp) = try openSource()
    defer { close(directory) }
    guard stamp.size <= remaining else { throw VoiceError("合并的文件合计不能超过 100 MB") }
    return try readCopy(in: directory, expected: stamp)
  }

  func verifyUnchanged() throws {
    var info = stat()
    guard let stamp, lstat(url.path, &info) == 0, Stamp(info) == stamp else {
      throw VoiceError("原文件已变化，已停止导出")
    }
  }

  private func openSource() throws -> (Int32, Stamp) {
    try Task.checkCancellation()
    guard let stamp else { throw VoiceError("请选择普通文件，不支持链接或文件夹") }
    guard stamp.size > 0, stamp.size <= 100_000_000 else { throw VoiceError("请选择 100 MB 以内的非空文件") }
    if let cloud = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
      cloud.ubiquitousItemDownloadingStatus == .notDownloaded {
      throw VoiceError("请先在 Finder 下载这份 iCloud 文件，再重新运行")
    }
    let folder = url.deletingLastPathComponent()
    let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard directory >= 0 else { throw VoiceError("无法打开原文件夹，请检查访问权限") }
    return (directory, stamp)
  }

  // read(upToCount:) creates independent bytes, never a mapping of the source file.
  // Close the read-only descriptor before giving the interpreter its in-memory copy.
  private func readCopy(in directory: Int32, expected: Stamp) throws -> Data {
    let fd = openat(directory, url.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw VoiceError("无法读取所选文件，请重新选择") }
    defer { close(fd) }
    var info = stat()
    let changed = VoiceError("原文件已变化，请重新选择")
    guard fstat(fd, &info) == 0, Stamp(info) == expected else { throw changed }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    var data = Data()
    data.reserveCapacity(Int(expected.size))
    while data.count < expected.size {
      try Task.checkCancellation()
      let count = min(1_048_576, Int(expected.size) - data.count)
      guard let part = try handle.read(upToCount: count), !part.isEmpty else { throw changed }
      data.append(part)
    }
    guard fstat(fd, &info) == 0, Stamp(info) == expected else { throw changed }
    return data
  }

  private func saveNewFile(_ data: Data, suffix: String, in directory: Int32, expected: Stamp) throws -> URL {
    let temporary = ".yuji-\(UUID().uuidString).tmp"
    let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
      if errno == ENOSPC || errno == EDQUOT { throw VoiceError("磁盘空间不足，请清理后重试") }
      throw VoiceError("无法在原文件夹另存文件，请检查写入权限")
    }
    var published = false
    defer { if !published { unlinkat(directory, temporary, 0) } }
    defer { close(fd) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    try handle.write(contentsOf: data)
    try handle.synchronize()

    var info = stat()
    guard fstatat(directory, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
      Stamp(info) == expected else { throw VoiceError("原文件已变化，已停止导出") }
    var stem = url.deletingPathExtension().lastPathComponent
    while stem.utf8.count > 220 { stem.removeLast() }
    if stem.isEmpty || stem.hasPrefix(".") { stem = "图片" }
    // Publish the complete file in one operation. Never replace an existing name, even a symlink.
    for index in 1...999 {
      try Task.checkCancellation()
      let name = stem + " - 处理后" + (index == 1 ? "" : " \(index)") + "." + suffix
      if renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL)) == 0 {
        published = true
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if fcntl(fd, F_GETPATH, &path) == 0 {
          return URL(fileURLWithPath: String(cString: path), isDirectory: false)
        }
        return url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
      }
      if errno != EEXIST { throw VoiceError("无法另存结果，请检查磁盘空间和文件夹权限") }
    }
    throw VoiceError("同名文件过多，请更换文件夹")
  }
}

extension ImageScript {
  // No file URL, directory or system command is available to the script.
  func execute(on copy: Data) throws -> Data {
    let invalid = VoiceError("请选择完整的单张 JPG、PNG、HEIC 或 WebP 图片")
    guard let source = CGImageSourceCreateWithData(copy as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      [UTType.jpeg, .png, .heic, .webP].contains(where: { $0.identifier == type }),
      CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0 else { throw invalid }
    guard max(width, height) <= 16384, width * height <= 64_000_000
    else { throw VoiceError("图片尺寸过大，请选择 6400 万像素以内的图片") }
    let edge = min(maxEdge ?? Int.max, max(width, height))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: edge,
    ]
    guard let original = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw invalid }
    let limit = kilobytes.map { $0 * 1000 } ?? Int.max
    var pixels = edge
    for _ in 0..<12 {
      try Task.checkCancellation()
      let image = try Self.opaqueImage(original, edge: pixels)
      let best = try Self.encode(image, quality: 0.94)
      if best.count < limit { return best }
      let smaller = try Self.encode(image, quality: 0.53)
      if smaller.count < limit {
        var result = smaller
        var low = 0.53, high = 0.94
        for _ in 0..<6 {
          let quality = (low + high) / 2
          let candidate = try Self.encode(image, quality: quality)
          if candidate.count < limit { result = candidate; low = quality }
          else { high = quality }
        }
        return result
      }
      if pixels <= 1 { break }
      let ratio = sqrt(Double(limit) / Double(smaller.count)) * 0.94
      pixels = max(1, Int(Double(pixels) * min(0.85, ratio)))
    }
    throw VoiceError("无法压到目标大小，请调高 KB 数")
  }

  static func opaqueImage(_ image: CGImage, edge: Int) throws -> CGImage {
    let scale = min(1, Double(edge) / Double(max(image.width, image.height)))
    let width = max(1, Int((Double(image.width) * scale).rounded()))
    let height = max(1, Int((Double(image.height) * scale).rounded()))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw VoiceError("无法创建图片副本") }
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(bounds)
    context.interpolationQuality = .high
    context.draw(image, in: bounds)
    guard let result = context.makeImage() else { throw VoiceError("无法转换图片") }
    return result
  }

  private static func encode(_ image: CGImage, quality: Double) throws -> Data {
    try Task.checkCancellation()
    let data = NSMutableData()
    guard let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw VoiceError("无法创建 JPG") }
    CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(output), data.length > 0 else { throw VoiceError("无法写入 JPG") }
    return data as Data
  }
}
