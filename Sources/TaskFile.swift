import Foundation

// Capture only file identity during voice routing. Never re-resolve the selection after recognition.
struct TaskFile: Sendable {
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
      if errno == ENOTSUP || errno == EINVAL {
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        if linkat(directory, temporary, directory, name, 0) == 0 { return destination }
        if errno == EEXIST { continue }
        // FAT does not support hard links. Reserve a fresh name before writing.
        let output = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if output < 0 && errno == EEXIST { continue }
        guard output >= 0 else { throw VoiceError("无法创建结果文件，请检查写入权限") }
        defer { close(output) }
        do {
          let file = FileHandle(fileDescriptor: output, closeOnDealloc: false)
          try file.write(contentsOf: data)
          try file.synchronize()
          return destination
        } catch {
          var created = stat(), current = stat()
          if fstat(output, &created) == 0, fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
            current.st_dev == created.st_dev, current.st_ino == created.st_ino {
            unlinkat(directory, name, 0)
          }
          throw error
        }
      }
      if errno != EEXIST { throw VoiceError("无法另存结果，请检查磁盘空间和文件夹权限") }
    }
    throw VoiceError("同名文件过多，请更换文件夹")
  }
}
